#!/bin/bash
# Grok Desktop MCP — one-paste setup agent for non-technical Mac users.
#
# Usage (paste this into Terminal):
#   curl -sSL https://raw.githubusercontent.com/Printerpilot/grok-desktop-mcp/main/setup.sh | bash
#
# What it does, in order:
#   1. Checks for Homebrew, installs if missing.
#   2. Installs Python 3 + cloudflared via Homebrew.
#   3. Clones this repo to ~/grok-desktop-mcp (or updates an existing clone).
#   4. Creates a Python venv and installs dependencies.
#   5. Opens System Settings to Accessibility + Screen Recording panels and
#      waits for the user to grant permissions to Terminal.
#   6. Starts the MCP server in the background.
#   7. Starts a Cloudflare Quick Tunnel and captures the public URL.
#   8. Copies the URL to the clipboard and shows a dialog with instructions
#      to paste it into Grok's Connectors panel.

set -e

REPO_URL="${GROK_MCP_REPO:-https://github.com/Printerpilot/grok-desktop-mcp.git}"
INSTALL_DIR="${GROK_MCP_DIR:-$HOME/grok-desktop-mcp}"
SERVER_PORT=3002
LOG_DIR="$HOME/Library/Logs/grok-desktop-mcp"
mkdir -p "$LOG_DIR"

# ---------- helpers ----------

# Show a macOS dialog with text. Optional second arg for icon: note (default), caution, stop.
dialog() {
  local text="$1"; local icon="${2:-note}"
  osascript -e "display dialog \"$text\" with title \"Grok Desktop MCP setup\" buttons {\"Continue\"} default button \"Continue\" with icon $icon" >/dev/null
}

dialog_yesno() {
  local text="$1"
  osascript -e "display dialog \"$text\" with title \"Grok Desktop MCP setup\" buttons {\"Cancel\", \"OK\"} default button \"OK\""
}

dialog_done() {
  local text="$1"
  osascript -e "display dialog \"$text\" with title \"Grok Desktop MCP setup\" buttons {\"Done\"} default button \"Done\" with icon note" >/dev/null
}

step() {
  echo ""
  echo "===================================================================="
  echo "  $1"
  echo "===================================================================="
}

# ---------- 0. consent ----------

dialog_yesno "This setup will:

• Install Homebrew, Python, and cloudflared (if not already installed)
• Clone the Grok Desktop MCP into ~/grok-desktop-mcp
• Open macOS Privacy & Security settings so you can grant required permissions
• Start the MCP server + a public tunnel
• Copy the tunnel URL to your clipboard for you to paste into Grok

It will NOT change anything that's already installed, and it will NOT send any data anywhere except through the Cloudflare tunnel you'll explicitly approve.

Continue?"

# ---------- 1. Homebrew ----------

step "Step 1 / 7  Homebrew"
if ! command -v brew >/dev/null 2>&1; then
  dialog "Homebrew (the macOS package manager) is required. The next step will ask for your Mac password — that's so it can install itself into /opt/homebrew. This is normal."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  # Add brew to PATH for this session
  if [ -x /opt/homebrew/bin/brew ]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  fi
else
  echo "  ✓ Homebrew already installed"
fi

# ---------- 2. Python + cloudflared ----------

step "Step 2 / 7  Python 3 and cloudflared"
brew list python@3.12 >/dev/null 2>&1 || brew install python@3.12
brew list cloudflared >/dev/null 2>&1 || brew install cloudflared
echo "  ✓ Python: $(python3 --version 2>&1)"
echo "  ✓ cloudflared: $(cloudflared --version 2>&1 | head -1)"

# ---------- 3. Clone repo ----------

step "Step 3 / 7  Clone Grok Desktop MCP"
if [ -d "$INSTALL_DIR/.git" ]; then
  echo "  ✓ Existing clone at $INSTALL_DIR — pulling latest"
  git -C "$INSTALL_DIR" pull --ff-only
else
  git clone "$REPO_URL" "$INSTALL_DIR"
fi
cd "$INSTALL_DIR"

# ---------- 4. Python venv + deps ----------

step "Step 4 / 7  Python virtual environment"
if [ ! -d .venv ]; then
  python3 -m venv .venv
fi
source .venv/bin/activate
pip install --upgrade pip --quiet
pip install -r requirements.txt --quiet
echo "  ✓ Dependencies installed in .venv"

# ---------- 5. macOS permissions ----------

step "Step 5 / 7  macOS permissions"
dialog "The next two dialogs will open System Settings to the panels where you need to grant permissions to your terminal app.

Look for 'Terminal' (or iTerm2, etc.) in each panel's list and toggle it ON. If it's not in the list, click the '+' and add it manually from /Applications/Utilities/Terminal.app.

Click Continue to open the first panel: Accessibility."

osascript -e 'tell application "System Settings" to activate' \
  -e 'tell application "System Settings" to reveal anchor "Privacy_Accessibility" of pane id "com.apple.settings.PrivacySecurity.extension"' >/dev/null 2>&1 || \
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"

dialog "Did you toggle ON your terminal in the Accessibility list?"

osascript -e 'tell application "System Settings" to reveal anchor "Privacy_ScreenCapture" of pane id "com.apple.settings.PrivacySecurity.extension"' >/dev/null 2>&1 || \
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"

dialog "Did you toggle ON your terminal in the Screen & System Audio Recording list?

macOS may ask you to quit and reopen Terminal after granting Screen Recording — if it does, do that, then come back and paste the curl command again to resume."

# ---------- 6. Start server ----------

step "Step 6 / 7  Start MCP server"
pkill -f "python.*$INSTALL_DIR/server.py" 2>/dev/null || true
nohup python "$INSTALL_DIR/server.py" > "$LOG_DIR/server.log" 2>&1 &
SERVER_PID=$!
echo "  server pid: $SERVER_PID"

# Wait for the server to start listening
for i in 1 2 3 4 5 6 7 8 9 10; do
  if lsof -iTCP:$SERVER_PORT -sTCP:LISTEN >/dev/null 2>&1; then
    echo "  ✓ listening on :$SERVER_PORT after ${i}s"
    break
  fi
  sleep 1
done

# ---------- 7. Public tunnel ----------

step "Step 7 / 7  Public tunnel (Tailscale recommended)"

# Detect whether Tailscale Funnel is available. The MCP protocol speaks over
# Server-Sent Events (SSE), and Cloudflare Quick Tunnel buffers SSE streams
# in a way that breaks Grok's tool discovery. Tailscale Funnel handles SSE
# correctly. If the user has Tailscale installed AND funnel-capable, we use
# that. Otherwise we fall through to cloudflared with a warning.
TS_CLI=""
for candidate in /Applications/Tailscale.app/Contents/MacOS/Tailscale /opt/homebrew/bin/tailscale /usr/local/bin/tailscale; do
  if [ -x "$candidate" ]; then TS_CLI="$candidate"; break; fi
done

if [ -n "$TS_CLI" ] && "$TS_CLI" status >/dev/null 2>&1; then
  dialog "Tailscale detected — we'll use Tailscale Funnel for a stable URL that works correctly with MCP-over-SSE.

If this is your first time using Funnel, you may need to enable it for your account at https://login.tailscale.com/admin/acls (HTTPS + Funnel)."

  # Restart the server with the /desktop subpath prefix so emitted URLs match
  pkill -f "python.*$INSTALL_DIR/server.py" 2>/dev/null || true
  MCP_FUNNEL_PREFIX=/desktop nohup python "$INSTALL_DIR/server.py" > "$LOG_DIR/server.log" 2>&1 &
  sleep 3

  "$TS_CLI" funnel --bg --set-path /desktop "http://localhost:$SERVER_PORT" > "$LOG_DIR/tailscale-funnel.log" 2>&1 || true
  TAILNET_HOST=$("$TS_CLI" status --json 2>/dev/null | python -c "import sys,json; d=json.load(sys.stdin); print(d['Self']['DNSName'].rstrip('.'))" 2>/dev/null || echo "")
  if [ -n "$TAILNET_HOST" ]; then
    FULL_URL="https://${TAILNET_HOST}/desktop/sse"
  else
    FULL_URL=""
  fi
else
  dialog "Tailscale not detected. Falling back to Cloudflare Quick Tunnel.

NOTE: Cloudflare Quick Tunnel buffers SSE streams. Grok may report 'no tools found' or time out trying to discover tools. If that happens, install Tailscale from https://tailscale.com/download and re-run this setup — it will switch to Funnel automatically." caution

  pkill -f "cloudflared tunnel.*$SERVER_PORT" 2>/dev/null || true
  nohup cloudflared tunnel --url "http://localhost:$SERVER_PORT" --no-autoupdate > "$LOG_DIR/cloudflared.log" 2>&1 &
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    TUNNEL_URL=$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$LOG_DIR/cloudflared.log" 2>/dev/null | head -1)
    if [ -n "$TUNNEL_URL" ]; then break; fi
    sleep 1
  done
  FULL_URL="${TUNNEL_URL}/sse"
fi

if [ -z "$FULL_URL" ]; then
  dialog "The tunnel didn't come up. Check the logs in $LOG_DIR/ and re-run." stop
  exit 1
fi

echo "$FULL_URL" | pbcopy

# ---------- Done ----------

dialog_done "Setup complete! 🚀

Your MCP URL has been copied to your clipboard:
$FULL_URL

Final steps in Grok:
1. Open Grok → your avatar → Settings → Connectors
2. Add Connector
3. Paste the URL (already in your clipboard) into the URL field
4. Name it 'Mac Desktop Control'
5. Enable it
6. In a new chat, ask: 'Take a screenshot and tell me what's on screen.'

The server and tunnel keep running in the background. To stop them:
   pkill -f server.py ; pkill -f cloudflared

Logs:
   $LOG_DIR/

This Quick Tunnel URL is temporary and rotates if you restart cloudflared. For a stable URL, see the README section on Tailscale Funnel."

echo ""
echo "URL: $FULL_URL"
echo "(copied to clipboard)"
