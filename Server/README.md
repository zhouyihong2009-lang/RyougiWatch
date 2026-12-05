# RyougiWatch Bridge

The Bridge connects the Watch app to a self-hosted AI backend. It uses Python 3.9+ and the standard library. The OpenClaw Gateway adapter also runs a Node.js process to receive streamed replies.

## Local Mock quickstart

Run this from the repository root in a fresh checkout. The first Python command creates `Server/.env` with a random token and enables Mock mode. The second starts the Bridge on `127.0.0.1:8787`. If `.env` already exists, use a fresh checkout for this walkthrough. On macOS or Linux, use `python3` if `python` is unavailable.

```sh
cd Server
python -X utf8 -c 'from pathlib import Path; import secrets; Path(".env").open("x", encoding="utf-8").write("BRIDGE_TOKEN=" + secrets.token_urlsafe(32) + "\nMOCK_MODE=true\n")'
python server.py
```

In another terminal, check the service and send one message. The commands work in PowerShell and common macOS/Linux shells.

```sh
cd Server
python -X utf8 -c 'from urllib.request import urlopen; print(urlopen("http://127.0.0.1:8787/health", timeout=5).read().decode())'
python -X utf8 -c 'import json; from pathlib import Path; from urllib.request import Request, urlopen; token = Path(".env").read_text(encoding="utf-8").splitlines()[0].split("=", 1)[1]; request = Request("http://127.0.0.1:8787/chat", json.dumps({"message": "Hello from Mock", "session_id": "readme-demo"}).encode(), {"Authorization": "Bearer " + token, "Content-Type": "application/json"}); print(urlopen(request, timeout=5).read().decode())'
```

The health response shows Mock mode and the chat response contains a successful mock reply. Press `Ctrl+C` in the server terminal to stop it. The Bridge stores job data under the ignored `Server/data/` directory by default.

## Choose a backend

For an ongoing deployment, use [config.example.env](config.example.env) as a template. Copy it to `Server/.env` if you do not already have one. Generate a fresh `BRIDGE_TOKEN` of at least 32 characters. Choose a writable `BRIDGE_DATA_DIR` for persistent jobs. The template's `/var/lib/ryougi-watch-bridge` path is intended for a Linux service.

| Mode | Settings | Behavior |
| --- | --- | --- |
| Mock | `MOCK_MODE=true` | Local test replies with no upstream calls. |
| OpenClaw Gateway | `MOCK_MODE=false`, `OPENCLAW_MODE=openclaw-gateway` | Receives text updates from the Gateway and streams job snapshots to the Watch. |
| OpenClaw CLI | `MOCK_MODE=false`, `OPENCLAW_MODE=cli` | Calls a local `openclaw agent` process and returns its completed text to the Watch. |
| HTTP backend | `MOCK_MODE=false`, `OPENCLAW_MODE=http` | Sends `message` and `session_id` to `OPENCLAW_HTTP_URL`. Set `OPENCLAW_HTTP_TOKEN` if your backend requires Bearer authentication. |

### Streamed OpenClaw replies

Install Node.js and an OpenClaw version that provides the Gateway runtime used by `gateway_stream.mjs`. Configure `.env` for your local Gateway.

```dotenv
MOCK_MODE=false
OPENCLAW_MODE=openclaw-gateway
OPENCLAW_AGENT=main
OPENCLAW_GATEWAY_HOST=127.0.0.1
OPENCLAW_GATEWAY_PORT=18789
OPENCLAW_GATEWAY_TOKEN=<your private Gateway token>
OPENCLAW_THINKING_LEVELS=off,high,max
```

Set `OPENCLAW_THINKING_LEVELS` to the levels your selected model supports. `GET /health` advertises the configured levels so the Watch can offer them for new jobs. Use separate values for Bridge and Gateway authentication.

### Run the service

For foreground use, run `python server.py` from `Server/`. On a Linux host running systemd, review [the service unit](ryougi-watch-bridge.service) and use `./install_service.sh` to install it after configuring a real OpenClaw backend. The installer requires `MOCK_MODE=false` and a deployment path without spaces. `./start.sh` expects the installer's `.venv` and is used by the installed service.

Keep `BRIDGE_HOST=127.0.0.1`. Provide a reachable HTTPS endpoint for the Bridge when connecting a Watch, and keep the Gateway port on loopback. Keep `.env`, logs, and databases out of source control. See the [security policy](../SECURITY.md#deployment-guidance).

## Bridge API

| Endpoint | Purpose |
| --- | --- |
| `GET /health` | Bridge status, mode, capabilities and configured thinking levels. |
| `POST /chat` | Legacy synchronous chat, including the local mock check above. |
| `POST /v1/chat/jobs` | Create or recover an asynchronous job by request ID. |
| `GET /v1/chat/jobs/<job-id>` | Poll the latest snapshot for a job. |
| `GET /v1/chat/jobs/<job-id>/events` | Read Server-Sent Events in Gateway mode. Each `data:` line contains a job snapshot. |
| `GET /v1/capabilities` and `GET /v1/diagnostics` | Check Bridge capabilities and component diagnostics. |

Send `Authorization: Bearer <BRIDGE_TOKEN>` on all requests except `GET /health`. A job creation request includes `message`, `session_id`, `conversation_id` and `request_id`. Both IDs are UUIDs. In Gateway mode, a request may also specify a supported `thinking_level`. If the SSE connection drops, poll the same job ID for the final reply.

## Tests

Run the Bridge suite with `python -m unittest -v test_server.py` from `Server/`. For full coverage use a POSIX host with Node.js. The Gateway tests use a local stub runtime, and the database permission test checks POSIX mode bits. See the [v2.5.0 verification record](../VERIFICATION.md) for the original release test results.

From the repository root, run `python scripts/audit_release.py` and `python -m unittest -v scripts/test_release_structure.py` before publishing a source snapshot.
