#!/usr/bin/env python3
"""Small authenticated HTTP bridge from Apple Watch to OpenClaw."""

import hmac
import json
import logging
import os
import re
import subprocess
import threading
import time
import urllib.error
import urllib.request
from dataclasses import dataclass
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, Optional


BASE_DIR = Path(__file__).resolve().parent
LOG = logging.getLogger("ryougi-bridge")
SESSION_PATTERN = re.compile(r"^[A-Za-z0-9._:-]{1,100}$")
AGENT_PATTERN = re.compile(r"^[A-Za-z0-9._-]{1,64}$")
MAX_BODY_BYTES = 16 * 1024
MAX_MESSAGE_CHARS = 8_000


def load_dotenv(path: Path) -> None:
    if not path.exists():
        return
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        key = key.strip()
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        os.environ[key] = value


def env_bool(name: str, default: bool = False) -> bool:
    raw = os.getenv(name)
    if raw is None:
        return default
    return raw.strip().lower() in {"1", "true", "yes", "on"}


@dataclass(frozen=True)
class Config:
    host: str
    port: int
    bridge_token: str
    mode: str
    openclaw_command: str
    openclaw_agent: str
    openclaw_timeout_seconds: int
    upstream_url: str
    upstream_token: str

    @classmethod
    def from_environment(cls) -> "Config":
        load_dotenv(BASE_DIR / ".env")
        mode = "mock" if env_bool("MOCK_MODE", True) else os.getenv("OPENCLAW_MODE", "cli").strip().lower()
        config = cls(
            host=os.getenv("BRIDGE_HOST", "127.0.0.1"),
            port=int(os.getenv("BRIDGE_PORT", "8787")),
            bridge_token=os.getenv("BRIDGE_TOKEN", ""),
            mode=mode,
            openclaw_command=os.getenv("OPENCLAW_COMMAND", "openclaw"),
            openclaw_agent=os.getenv("OPENCLAW_AGENT", "main"),
            openclaw_timeout_seconds=int(os.getenv("OPENCLAW_TIMEOUT_SECONDS", "90")),
            upstream_url=os.getenv("OPENCLAW_HTTP_URL", ""),
            upstream_token=os.getenv("OPENCLAW_HTTP_TOKEN", ""),
        )
        config.validate()
        return config

    def validate(self) -> None:
        if len(self.bridge_token) < 32:
            raise ValueError("BRIDGE_TOKEN must contain at least 32 characters")
        if self.mode not in {"mock", "cli", "http"}:
            raise ValueError("OPENCLAW_MODE must be cli or http (or enable MOCK_MODE)")
        if not 1 <= self.port <= 65535:
            raise ValueError("BRIDGE_PORT is invalid")
        if not AGENT_PATTERN.fullmatch(self.openclaw_agent):
            raise ValueError("OPENCLAW_AGENT contains unsupported characters")
        if not 5 <= self.openclaw_timeout_seconds <= 600:
            raise ValueError("OPENCLAW_TIMEOUT_SECONDS must be between 5 and 600")
        if self.mode == "http" and not self.upstream_url.startswith(("http://", "https://")):
            raise ValueError("OPENCLAW_HTTP_URL is required in http mode")


class OpenClawAdapter:
    def __init__(self, config: Config) -> None:
        self.config = config
        self._locks: Dict[str, threading.Lock] = {}
        self._locks_guard = threading.Lock()

    def chat(self, message: str, session_id: str) -> str:
        lock = self._lock_for(session_id)
        with lock:
            if self.config.mode == "mock":
                return self._mock_reply(message)
            if self.config.mode == "cli":
                return self._cli_reply(message, session_id)
            return self._http_reply(message, session_id)

    def _lock_for(self, session_id: str) -> threading.Lock:
        with self._locks_guard:
            if session_id not in self._locks:
                self._locks[session_id] = threading.Lock()
            return self._locks[session_id]

    @staticmethod
    def _mock_reply(message: str) -> str:
        if message.strip() == "你好":
            return "这里是测试回复。如果你能完整看到这句话，说明 Apple Watch 聊天界面工作正常。"
        return "Mock 已收到：%s\n\n这是一段用于检查长文本换行和上下滚动的测试回复。正式连接 OpenClaw 后，请在服务器 .env 中关闭 MOCK_MODE。" % message

    def _cli_reply(self, message: str, session_id: str) -> str:
        session_key = "agent:%s:%s" % (self.config.openclaw_agent, session_id)
        args = [
            self.config.openclaw_command,
            "agent",
            "--agent",
            self.config.openclaw_agent,
            "--session-key",
            session_key,
            "--message",
            message,
            "--timeout",
            str(self.config.openclaw_timeout_seconds),
            "--json",
        ]
        try:
            result = subprocess.run(
                args,
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                timeout=self.config.openclaw_timeout_seconds + 10,
                check=False,
                shell=False,
            )
        except FileNotFoundError as exc:
            raise RuntimeError("找不到 OpenClaw 命令，请检查 OPENCLAW_COMMAND。") from exc
        except subprocess.TimeoutExpired as exc:
            raise TimeoutError("OpenClaw 回复超时。") from exc

        if result.returncode != 0:
            LOG.warning("OpenClaw CLI failed with exit code %s", result.returncode)
            raise RuntimeError("OpenClaw 暂时不可用。")

        try:
            payload = json.loads(result.stdout)
        except json.JSONDecodeError as exc:
            LOG.warning("OpenClaw returned invalid JSON")
            raise RuntimeError("OpenClaw 返回了无法识别的数据。") from exc

        reply = extract_reply(payload)
        if not reply:
            raise RuntimeError("OpenClaw 没有返回文字内容。")
        return reply

    def _http_reply(self, message: str, session_id: str) -> str:
        body = json.dumps({"message": message, "session_id": session_id}).encode("utf-8")
        headers = {"Content-Type": "application/json"}
        if self.config.upstream_token:
            headers["Authorization"] = "Bearer " + self.config.upstream_token
        request = urllib.request.Request(self.config.upstream_url, data=body, headers=headers, method="POST")
        try:
            with urllib.request.urlopen(request, timeout=self.config.openclaw_timeout_seconds) as response:
                raw = response.read(MAX_BODY_BYTES)
        except urllib.error.HTTPError as exc:
            LOG.warning("OpenClaw HTTP upstream returned %s", exc.code)
            raise RuntimeError("OpenClaw 上游返回错误（%s）。" % exc.code) from exc
        except (urllib.error.URLError, TimeoutError) as exc:
            raise RuntimeError("无法连接 OpenClaw 上游。") from exc
        try:
            payload = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise RuntimeError("OpenClaw 上游返回了非法 JSON。") from exc
        reply = extract_reply(payload)
        if not reply:
            raise RuntimeError("OpenClaw 上游没有返回文字内容。")
        return reply


def extract_reply(payload: Any) -> Optional[str]:
    """Tolerate current and older OpenClaw JSON output envelopes."""
    if isinstance(payload, str):
        value = payload.strip()
        return value or None
    if isinstance(payload, list):
        for item in reversed(payload):
            found = extract_reply(item)
            if found:
                return found
        return None
    if not isinstance(payload, dict):
        return None

    for key in ("reply", "final", "text", "content", "message"):
        value = payload.get(key)
        if isinstance(value, str) and value.strip():
            return value.strip()
    for key in ("result", "response", "output", "payload", "payloads", "data", "messages"):
        if key in payload:
            found = extract_reply(payload[key])
            if found:
                return found
    return None


class BridgeServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address: Any, handler: Any, config: Config) -> None:
        super().__init__(address, handler)
        self.config = config
        self.adapter = OpenClawAdapter(config)
        self.started_at = time.monotonic()


class RequestHandler(BaseHTTPRequestHandler):
    server_version = "RyougiBridge/1.0"

    def do_GET(self) -> None:
        if self.path == "/health":
            self._json(HTTPStatus.OK, {"success": True, "status": "ok", "mode": self.server.config.mode})
            return
        self._json(HTTPStatus.NOT_FOUND, {"success": False, "error": "not found"})

    def do_POST(self) -> None:
        if self.path != "/chat":
            self._json(HTTPStatus.NOT_FOUND, {"success": False, "error": "not found"})
            return
        if not self._is_authorized():
            self._json(HTTPStatus.UNAUTHORIZED, {"success": False, "error": "Token 无效。"})
            return

        length_header = self.headers.get("Content-Length")
        try:
            length = int(length_header or "0")
        except ValueError:
            self._json(HTTPStatus.BAD_REQUEST, {"success": False, "error": "Content-Length 无效。"})
            return
        if length <= 0 or length > MAX_BODY_BYTES:
            self._json(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, {"success": False, "error": "请求内容过大或为空。"})
            return

        try:
            payload = json.loads(self.rfile.read(length).decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            self._json(HTTPStatus.BAD_REQUEST, {"success": False, "error": "请求不是有效 JSON。"})
            return

        message = payload.get("message") if isinstance(payload, dict) else None
        session_id = payload.get("session_id", "watch-main") if isinstance(payload, dict) else None
        if not isinstance(message, str) or not message.strip():
            self._json(HTTPStatus.BAD_REQUEST, {"success": False, "error": "message 不能为空。"})
            return
        if len(message) > MAX_MESSAGE_CHARS:
            self._json(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, {"success": False, "error": "message 太长。"})
            return
        if not isinstance(session_id, str) or not SESSION_PATTERN.fullmatch(session_id):
            self._json(HTTPStatus.BAD_REQUEST, {"success": False, "error": "session_id 无效。"})
            return

        try:
            reply = self.server.adapter.chat(message.strip(), session_id)
        except TimeoutError:
            LOG.warning("OpenClaw request timed out")
            self._json(HTTPStatus.GATEWAY_TIMEOUT, {"success": False, "error": "OpenClaw 回复超时。"})
            return
        except Exception:
            LOG.warning("Chat request failed")
            self._json(HTTPStatus.BAD_GATEWAY, {"success": False, "error": "OpenClaw 暂时不可用。"})
            return

        self._json(HTTPStatus.OK, {"success": True, "reply": reply})

    def _is_authorized(self) -> bool:
        expected = "Bearer " + self.server.config.bridge_token
        supplied = self.headers.get("Authorization", "")
        return hmac.compare_digest(supplied.encode("utf-8"), expected.encode("utf-8"))

    def _json(self, status: HTTPStatus, payload: Dict[str, Any]) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status.value)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format: str, *args: Any) -> None:
        # BaseHTTPRequestHandler's default includes client addresses and the
        # complete request target. Keep logs free of hosts and query strings.
        return


def make_server(config: Config) -> BridgeServer:
    return BridgeServer((config.host, config.port), RequestHandler, config)


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    try:
        config = Config.from_environment()
        server = make_server(config)
    except (ValueError, OSError) as exc:
        raise SystemExit("Configuration error: %s" % exc)
    LOG.info("Ryougi Bridge started (mode=%s)", config.mode)
    try:
        server.serve_forever(poll_interval=0.5)
    except KeyboardInterrupt:
        LOG.info("Stopping")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
