# RyougiWatch Bridge

This directory implements the Bridge used by the watch client. It exposes `GET /health` and authenticated `POST /chat`, enforces request-size limits, and serializes messages within a session.

## Safe local test

```sh
cp config.example.env .env
```

Replace `BRIDGE_TOKEN` with a random value of at least 32 characters. Leave `MOCK_MODE=true`; mock mode does not start or contact OpenClaw and ignores the HTTP upstream settings.

```sh
./start.sh
python3 -m unittest -v test_server.py
```

The tests create an ephemeral loopback-only server and mock every CLI/HTTP upstream call.

## Configuration

- `BRIDGE_HOST`: bind address; default `127.0.0.1`.
- `BRIDGE_PORT`: bind port; default `8787`.
- `BRIDGE_TOKEN`: required, at least 32 characters.
- `MOCK_MODE`: safe test mode when `true`.
- `OPENCLAW_MODE`: `cli` or `http` when mock mode is off.
- `OPENCLAW_COMMAND`, `OPENCLAW_AGENT`, `OPENCLAW_TIMEOUT_SECONDS`: CLI adapter settings.
- `OPENCLAW_HTTP_URL`, `OPENCLAW_HTTP_TOKEN`: HTTP adapter settings.

The Bridge does not implement TLS. Place it behind a reverse proxy or tunnel that you control, and keep the default loopback bind unless your deployment requires otherwise. This repository provides no real DNS name, public IP, tunnel configuration, or online service.

Logs intentionally omit client addresses, request targets, session IDs, message bodies, tokens, authorization headers, upstream URLs, and raw subprocess errors.

## Protocol

Send UTF-8 JSON to `POST /chat` with a `Bearer` token. The body fields are `message`, `session_id`, and an optional `request_id`. The client expects a JSON object with Boolean `success` and a string `reply` on success. Body size is limited to 16 KiB; message length is limited to 8,000 characters.

`GET /health` reports only that the Bridge process is running and which adapter mode is selected. It does not prove upstream health.
