#!/usr/bin/env sh
set -eu
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$SCRIPT_DIR"

PYTHON="$SCRIPT_DIR/.venv/bin/python"
if [ ! -x "$PYTHON" ]; then
  echo "Missing $SCRIPT_DIR/.venv. Run ./install_service.sh first." >&2
  exit 1
fi

exec "$PYTHON" "$SCRIPT_DIR/server.py"
