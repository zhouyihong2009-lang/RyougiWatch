#!/usr/bin/env sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SERVICE_SOURCE="$SCRIPT_DIR/ryougi-watch-bridge.service"
ENV_FILE="$SCRIPT_DIR/.env"
REQUIREMENTS="$SCRIPT_DIR/requirements.txt"
VENV_DIR="$SCRIPT_DIR/.venv"
SERVICE_TEMP=$(mktemp)
HEALTH_TEMP=$(mktemp)
CHAT_TEMP=$(mktemp)
trap 'rm -f "$SERVICE_TEMP" "$HEALTH_TEMP" "$CHAT_TEMP"' EXIT

case "$SCRIPT_DIR" in
  *[[:space:]]*)
    echo "The Server deployment path must not contain spaces: $SCRIPT_DIR" >&2
    exit 1
    ;;
esac

for REQUIRED_COMMAND in python3 awk curl sed sudo systemctl ss; do
  if ! command -v "$REQUIRED_COMMAND" >/dev/null 2>&1; then
    echo "$REQUIRED_COMMAND is required." >&2
    exit 1
  fi
done

if ! python3 -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 9) else 1)'; then
  echo "Python 3.9 or newer is required." >&2
  exit 1
fi

if [ ! -f "$ENV_FILE" ]; then
  cp "$SCRIPT_DIR/config.example.env" "$ENV_FILE"
  chmod 600 "$ENV_FILE"
  echo "Created $ENV_FILE. Set a private BRIDGE_TOKEN, set MOCK_MODE=false, confirm OPENCLAW_AGENT, then rerun this installer." >&2
  exit 1
fi

BRIDGE_HOST=$(awk -F= '$1 == "BRIDGE_HOST" {print substr($0, index($0, "=") + 1)}' "$ENV_FILE" | tail -n 1)
BRIDGE_PORT=$(awk -F= '$1 == "BRIDGE_PORT" {print substr($0, index($0, "=") + 1)}' "$ENV_FILE" | tail -n 1)
BRIDGE_TOKEN=$(awk -F= '$1 == "BRIDGE_TOKEN" {print substr($0, index($0, "=") + 1)}' "$ENV_FILE" | tail -n 1)
OPENCLAW_COMMAND=$(awk -F= '$1 == "OPENCLAW_COMMAND" {print substr($0, index($0, "=") + 1)}' "$ENV_FILE" | tail -n 1)
MOCK_MODE=$(awk -F= '$1 == "MOCK_MODE" {print substr($0, index($0, "=") + 1)}' "$ENV_FILE" | tail -n 1)

: "${BRIDGE_HOST:=127.0.0.1}"
: "${BRIDGE_PORT:=8787}"
: "${OPENCLAW_COMMAND:=openclaw}"
: "${MOCK_MODE:=true}"

if [ "$BRIDGE_HOST" != "127.0.0.1" ]; then
  echo "BRIDGE_HOST must be 127.0.0.1 for the Sakura FRP deployment." >&2
  exit 1
fi
case "$BRIDGE_PORT" in
  ''|*[!0-9]*)
    echo "BRIDGE_PORT must be numeric." >&2
    exit 1
    ;;
esac
if [ ${#BRIDGE_TOKEN} -lt 32 ]; then
  echo "BRIDGE_TOKEN must contain at least 32 characters." >&2
  exit 1
fi
case "$MOCK_MODE" in
  false|FALSE|False|0|no|NO|off|OFF) ;;
  *)
    echo "Set MOCK_MODE=false before production installation; Gateway verification cannot run in Mock mode." >&2
    exit 1
    ;;
esac

if awk 'NF && $1 !~ /^#/ {found=1} END {exit(found ? 0 : 1)}' "$REQUIREMENTS"; then
  if [ ! -x "$VENV_DIR/bin/python" ] || [ ! -x "$VENV_DIR/bin/pip" ]; then
    if ! python3 -m venv --clear "$VENV_DIR"; then
      echo "Could not create a pip-enabled venv. On Ubuntu install python3-venv, then retry." >&2
      exit 1
    fi
  fi
  "$VENV_DIR/bin/python" -m pip install --disable-pip-version-check -r "$REQUIREMENTS"
else
  # The Bridge currently has no third-party dependencies, so ensurepip is not
  # required. This still provides an isolated interpreter on minimal Ubuntu.
  if [ ! -x "$VENV_DIR/bin/python" ]; then
    python3 -m venv --clear --without-pip "$VENV_DIR"
  fi
fi

case "$OPENCLAW_COMMAND" in
  */*)
    if [ ! -x "$OPENCLAW_COMMAND" ]; then
      echo "OPENCLAW_COMMAND is not executable: $OPENCLAW_COMMAND" >&2
      exit 1
    fi
    OPENCLAW_PATH=$OPENCLAW_COMMAND
    ;;
  *)
    OPENCLAW_PATH=$(command -v "$OPENCLAW_COMMAND" || true)
    if [ -z "$OPENCLAW_PATH" ]; then
      echo "OpenClaw command not found: $OPENCLAW_COMMAND" >&2
      exit 1
    fi
    ;;
esac
OPENCLAW_BIN_DIR=$(dirname -- "$OPENCLAW_PATH")

escape_sed_replacement() {
  printf '%s' "$1" | sed 's/[&|\\]/\\&/g'
}

SERVICE_USER_ESCAPED=$(escape_sed_replacement "$(id -un)")
SCRIPT_DIR_ESCAPED=$(escape_sed_replacement "$SCRIPT_DIR")
OPENCLAW_BIN_DIR_ESCAPED=$(escape_sed_replacement "$OPENCLAW_BIN_DIR")

sed \
  -e "s|REPLACE_WITH_YOUR_LINUX_USERNAME|$SERVICE_USER_ESCAPED|g" \
  -e "s|REPLACE_WITH_FULL_SERVER_DIRECTORY|$SCRIPT_DIR_ESCAPED|g" \
  -e "s|REPLACE_WITH_OPENCLAW_BIN_DIRECTORY|$OPENCLAW_BIN_DIR_ESCAPED|g" \
  "$SERVICE_SOURCE" > "$SERVICE_TEMP"

sudo install -m 0644 "$SERVICE_TEMP" /etc/systemd/system/ryougi-watch-bridge.service
sudo systemctl daemon-reload
sudo systemctl enable ryougi-watch-bridge.service
sudo systemctl restart ryougi-watch-bridge.service
sudo systemctl --no-pager --full status ryougi-watch-bridge.service

HEALTH_URL="http://$BRIDGE_HOST:$BRIDGE_PORT/health"
attempt=1
while [ "$attempt" -le 10 ]; do
  if curl --silent --show-error --fail --max-time 5 "$HEALTH_URL" > "$HEALTH_TEMP"; then
    break
  fi
  attempt=$((attempt + 1))
  sleep 1
done

if ! "$VENV_DIR/bin/python" -c 'import json, sys; data=json.load(open(sys.argv[1], encoding="utf-8")); raise SystemExit(0 if data.get("success") is True else 1)' "$HEALTH_TEMP"; then
  echo "Bridge health check failed: $HEALTH_URL" >&2
  exit 1
fi
echo "Bridge health check passed: $HEALTH_URL"

CHAT_URL="http://$BRIDGE_HOST:$BRIDGE_PORT/chat"
CHAT_BODY='{"message":"Bridge deployment connectivity check. Reply with OK.","session_id":"deployment-check"}'
CHAT_STATUS=$(curl --silent --show-error --max-time 120 \
  --output "$CHAT_TEMP" --write-out '%{http_code}' \
  --header 'Content-Type: application/json' \
  --header "Authorization: Bearer $BRIDGE_TOKEN" \
  --data "$CHAT_BODY" "$CHAT_URL")
if [ "$CHAT_STATUS" != "200" ] || ! "$VENV_DIR/bin/python" -c 'import json, sys; data=json.load(open(sys.argv[1], encoding="utf-8")); raise SystemExit(0 if data.get("success") is True and isinstance(data.get("reply"), str) else 1)' "$CHAT_TEMP"; then
  echo "Bridge to OpenClaw verification failed (HTTP $CHAT_STATUS). Check the service journal; the response and tokens were not printed." >&2
  exit 1
fi
echo "Bridge to OpenClaw verification passed."

echo "Relevant listening sockets:"
sudo ss -ltnp | grep -E "(:18789|:$BRIDGE_PORT)[[:space:]]" || true
echo "Bridge Port = $BRIDGE_PORT"
echo "Sakura FRP local target = $BRIDGE_HOST:$BRIDGE_PORT"
