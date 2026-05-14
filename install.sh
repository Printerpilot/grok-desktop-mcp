#!/bin/bash
# One-time install script for Grok Desktop MCP.
# Creates a Python virtual environment and installs dependencies.
set -e

cd "$(dirname "$0")"

if ! command -v python3 >/dev/null 2>&1; then
  echo "ERROR: python3 not found. Install Python 3.10+ from https://www.python.org/downloads/macos/"
  exit 1
fi

PY_VER=$(python3 -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')
echo "Found python $PY_VER"

if [ ! -d .venv ]; then
  echo "Creating virtual environment in .venv ..."
  python3 -m venv .venv
fi

source .venv/bin/activate
pip install --upgrade pip
pip install -r requirements.txt

echo ""
echo "Install complete."
echo ""
echo "Next steps:"
echo "  1. Grant macOS Accessibility + Screen Recording permissions to your Terminal"
echo "     (System Settings > Privacy & Security)"
echo "  2. Start the server:    ./run.sh"
echo "  3. In another terminal, expose it with cloudflared:"
echo "        cloudflared tunnel --url http://localhost:3002"
echo "  4. Add <public-url>/sse to Grok as a remote MCP connector."
