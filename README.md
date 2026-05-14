# Grok Desktop MCP

Give Grok eyes and hands on your Mac. This MCP server exposes screenshot,
mouse, keyboard, and AppleScript tools — Grok (or any MCP-aware client)
takes a screenshot, reasons about what's on the screen, and clicks /
types like a human would.

**Built on [FastMCP](https://github.com/jlowin/fastmcp). Speaks MCP over SSE.
Designed to sit behind a public HTTPS tunnel so Grok's remote MCP Connector
can reach it.**

## Requirements

- macOS 13 (Ventura) or newer
- Python 3.10+
- A Grok subscription with Connectors enabled
- A way to expose `localhost` publicly — `cloudflared` (recommended) or Tailscale Funnel

## One-paste setup (recommended)

Open **Terminal** (Cmd+Space, type "Terminal", press Enter) and paste:

```bash
curl -sSL https://raw.githubusercontent.com/Printerpilot/grok-desktop-mcp/main/setup.sh | bash
```

The setup agent walks you through everything with native macOS dialogs:
installs Homebrew + Python + cloudflared if missing, clones this repo, opens
System Settings to the right permissions panels, starts the server + tunnel,
and copies your tunnel URL to the clipboard ready to paste into Grok.

Roughly 3-5 minutes start to finish on a clean Mac.

## Manual install (if you prefer)

```bash
git clone https://github.com/Printerpilot/grok-desktop-mcp.git
cd grok-desktop-mcp
./install.sh
```

The install script creates a Python virtual environment and installs the
five dependencies. Takes about a minute.

## Grant macOS permissions

The server needs two macOS permissions, granted to the **Terminal app you're
running it from**:

1. **System Settings → Privacy & Security → Accessibility** — for mouse and keyboard control
2. **System Settings → Privacy & Security → Screen & System Audio Recording** — for screenshots

If you run from `Terminal.app`, grant them to Terminal. If you run from
iTerm2 or another terminal, grant them to that app instead.

## Run

```bash
./run.sh
```

You'll see:

```
Starting Grok Desktop MCP on http://127.0.0.1:3002 ...
  SSE endpoint:     http://127.0.0.1:3002/sse
```

Leave that running.

## Expose it with Tailscale Funnel (recommended)

The MCP protocol speaks over Server-Sent Events (SSE), which **Tailscale Funnel
handles cleanly but Cloudflare Quick Tunnel does NOT** — Cloudflare buffers the
SSE stream and Grok times out before it can discover any tools. If you don't
already have Tailscale, install it from [tailscale.com/download](https://tailscale.com/download)
(macOS app, free for personal use), sign in, and enable Funnel on your account.

Then expose the server with a stable subpath:

```bash
# Start the server with the funnel subpath prefix
MCP_FUNNEL_PREFIX=/desktop ./run.sh
```

In another terminal:

```bash
tailscale funnel --bg --set-path /desktop http://localhost:3002
```

Your URL becomes `https://<your-mac>.<tailnet>.ts.net/desktop/sse`. Stable
across restarts, scoped to your Tailscale identity.

**This URL is your access control.** Anyone who learns it can control your Mac.
Treat it like an SSH key.

## Cloudflare Quick Tunnel (NOT recommended for Grok)

The setup agent originally tried `cloudflared tunnel --url http://localhost:3002`
because it's a one-line public tunnel with no signup. It works fine for
regular HTTP, but Cloudflare's edge buffers SSE streams long enough that
Grok's MCP client gives up before tools are discovered. If you must use it,
expect intermittent "no tools found" errors. Tailscale Funnel is the
reliable path.

## Add to Grok

1. Open Grok → click your avatar → **Settings**
2. Find **Connectors** (or **Custom Connectors**)
3. **Add Connector** → paste your tunnel URL + `/sse`, e.g.
   `https://random-words-here.trycloudflare.com/sse`
4. Give it a name like "Mac Desktop Control"
5. Enable it

Test in a fresh Grok chat:

> Take a screenshot and tell me what app is in front.

Grok should call `screenshot`, look at the result, and answer.

## Available tools

| Tool | What it does |
|---|---|
| `screenshot` | Capture primary display as PNG at logical resolution |
| `screen_size` | Get screen dimensions |
| `cursor_position` | Get current cursor x, y |
| `mouse_move(x, y)` | Move cursor without clicking |
| `left_click(x, y)` | Left-click |
| `right_click(x, y)` | Right-click |
| `double_click(x, y)` | Double-click |
| `left_click_drag(start_x, start_y, end_x, end_y)` | Click and drag |
| `scroll(x, y, direction, amount)` | Scroll up/down/left/right |
| `type_text(text)` | Type at current focus |
| `press_key(key)` | Press key or combo (`cmd+a`, `shift+tab`, etc.) |
| `open_application(app)` | Bring app to front, launching if needed |
| `list_running_applications()` | List running apps |
| `osascript(script)` | Run arbitrary AppleScript / `do shell script` |
| `wait(seconds)` | Pause |

## Configuration

Environment variables:

- `MCP_HOST` — bind address (default `127.0.0.1`). Set to `0.0.0.0` if you
  need LAN access without a tunnel.
- `MCP_PORT` — port (default `3002`).
- `MCP_FUNNEL_PREFIX` — subpath prefix for tunnels that mount at a subpath
  (Tailscale Funnel with `--set-path`). Leave unset for Cloudflare Quick Tunnel.

## Security

- **The tunnel URL is the only access control.** If it leaks, anyone on the
  internet can drive your Mac.
- Rotate the URL when you stop using it: kill `cloudflared`, restart for a
  fresh URL.
- For long-term use, prefer Tailscale Funnel — the URL is stable but it's
  scoped to your tailnet's identity.
- `osascript` exposes arbitrary `do shell script "..."`. That's intentional
  — it lets Grok do things outside pyautogui's reach — but means anyone who
  can call the MCP can run any command as your user.

## Troubleshooting

**"This app doesn't have permission to capture the screen"** — grant Screen
& System Audio Recording to your terminal app in System Settings.

**Mouse moves but clicks don't register** — grant Accessibility to your
terminal app in System Settings.

**Grok says "no tools found" after adding the connector** — toggle the
connector off and on again to force a tool-list refresh.

**Connection drops every minute on Cloudflare** — that's normal SSE
behavior, MCP clients reconnect automatically.

## License

MIT. See [LICENSE](./LICENSE).
