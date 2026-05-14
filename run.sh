#!/bin/bash
# Start the Grok Desktop MCP server.
# Run install.sh first if you haven't already.
set -e

cd "$(dirname "$0")"

if [ ! -d .venv ]; then
  echo "ERROR: .venv not found. Run ./install.sh first."
  exit 1
fi

source .venv/bin/activate
exec python server.py
