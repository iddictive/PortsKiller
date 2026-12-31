#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

if [[ ! -d ".venv" ]]; then
  echo "Error: .venv not found. Run ./setup.sh first." >&2
  exit 1
fi

if [[ ! -f ".env" ]]; then
  echo "Error: .env not found. Run ./setup.sh first." >&2
  exit 1
fi

source .venv/bin/activate
export GEMINI_STATE_DIR="$HOME/Library/Application Support/PortsKiller/MacMCPState"
exec python server.py
