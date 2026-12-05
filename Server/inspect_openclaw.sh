#!/usr/bin/env sh
set -u

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ENV_FILE="$SCRIPT_DIR/.env"
OPENCLAW_COMMAND=openclaw
if [ -f "$ENV_FILE" ]; then
  CONFIGURED_COMMAND=$(awk -F= '$1 == "OPENCLAW_COMMAND" {print substr($0, index($0, "=") + 1)}' "$ENV_FILE" | tail -n 1)
  if [ -n "$CONFIGURED_COMMAND" ]; then
    OPENCLAW_COMMAND=$CONFIGURED_COMMAND
  fi
fi

echo "[1/4] OpenClaw command"
case "$OPENCLAW_COMMAND" in
  */*) OPENCLAW_PATH=$OPENCLAW_COMMAND ;;
  *) OPENCLAW_PATH=$(command -v "$OPENCLAW_COMMAND" 2>/dev/null || true) ;;
esac
if [ -z "${OPENCLAW_PATH:-}" ] || [ ! -x "$OPENCLAW_PATH" ]; then
  echo "NOT FOUND: configured OpenClaw command is not executable."
  exit 1
fi
printf '%s\n' "$OPENCLAW_PATH"

run_openclaw() {
  if command -v timeout >/dev/null 2>&1; then
    timeout 30s "$@"
  else
    "$@"
  fi
}

echo "[2/4] Version"
run_openclaw "$OPENCLAW_PATH" --version || true

echo "[3/4] Gateway status"
echo "Expected local endpoint: ws://127.0.0.1:18789"
run_openclaw "$OPENCLAW_PATH" gateway status || run_openclaw "$OPENCLAW_PATH" status || true

echo "[4/4] Configured agents"
run_openclaw "$OPENCLAW_PATH" agents list || true

echo "Inspection finished. No OpenClaw settings were changed."
