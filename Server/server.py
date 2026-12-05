#!/usr/bin/env python3
"""Authenticated Ryougi Watch bridge with persistent asynchronous chat jobs."""

from __future__ import annotations

import argparse
import asyncio
import base64
import binascii
import hmac
import json
import logging
import os
import re
import shutil
import socket
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from dataclasses import dataclass, field
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Callable, Dict, Optional, Tuple

from direct_relay import DirectRelay, MAX_PREVIEW_CHARS, MODEL_ID_PATTERN, RelayError, read_prompt
from job_store import JobStore, QueueFullError


BASE_DIR = Path(__file__).resolve().parent
LOG = logging.getLogger("ryougi-bridge")
SESSION_PATTERN = re.compile(r"^[A-Za-z0-9._:-]{1,100}$")
IDENTIFIER_PATTERN = re.compile(r"^[A-Za-z0-9._:-]{1,128}$")
JOB_PATH_PATTERN = re.compile(r"^/v1/chat/jobs/([0-9a-fA-F-]{36})(/events)?$")
MAX_BODY_BYTES = 32 * 1024
MAX_PHOTO_BYTES = 512 * 1024
MAX_JOB_BODY_BYTES = MAX_BODY_BYTES + ((MAX_PHOTO_BYTES + 2) // 3) * 4
MAX_MESSAGE_CHARS = 10_000
MAX_STREAM_REPLY_BYTES = 256 * 1024
MAX_GATEWAY_FRAME_BYTES = 2 * 1024 * 1024
GATEWAY_FRAME_PREFIX = b"RYOUGI_STREAM "
STREAM_PARTIAL_INTERVAL = 0.15
STREAM_SNAPSHOT_INTERVAL = 0.2
STREAM_HEARTBEAT_SECONDS = 10
STREAM_SUBSCRIPTION_SECONDS = 115
STREAM_MAX_SUBSCRIBERS = 16
GATEWAY_THINKING_LEVELS = {"off", "high", "max"}
CAPABILITIES = [
    "async_chat_jobs",
    "deep_diagnostics",
    "idempotent_requests",
    "persistent_job_results",
]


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
    bridge_token: str = field(repr=False)
    mode: str
    openclaw_agent: str
    openclaw_timeout_seconds: int
    upstream_url: str
    upstream_token: str = field(repr=False)
    data_dir: str = str(BASE_DIR / "data")
    worker_count: int = 2
    maximum_active_jobs: int = 100
    job_ttl_seconds: int = 48 * 60 * 60
    diagnostics_timeout_seconds: int = 4
    gateway_host: str = "127.0.0.1"
    gateway_port: int = 18789
    gateway_token: str = field(default="", repr=False)
    gateway_sdk_root: str = ""
    openclaw_chat_only: bool = False
    gateway_thinking_levels: Tuple[str, ...] = ("off",)
    direct_url: str = ""
    direct_api_key: str = field(default="", repr=False)
    direct_models: Tuple[str, ...] = ()
    direct_image_models: Tuple[str, ...] = ()
    direct_prompt_file: str = ""
    direct_timeout_seconds: int = 60
    deepseek_api_key: str = field(default="", repr=False)

    @classmethod
    def from_environment(cls) -> "Config":
        load_dotenv(BASE_DIR / ".env")
        mode = "mock" if env_bool("MOCK_MODE", True) else os.getenv("OPENCLAW_MODE", "http").strip().lower()
        config = cls(
            host=os.getenv("BRIDGE_HOST", "127.0.0.1"),
            port=int(os.getenv("BRIDGE_PORT", "8787")),
            bridge_token=os.getenv("BRIDGE_TOKEN", ""),
            mode=mode,
            openclaw_agent=os.getenv("OPENCLAW_AGENT", ""),
            openclaw_timeout_seconds=int(os.getenv("OPENCLAW_TIMEOUT_SECONDS", "90")),
            upstream_url=os.getenv("OPENCLAW_HTTP_URL", ""),
            upstream_token=os.getenv("OPENCLAW_HTTP_TOKEN", ""),
            data_dir=os.getenv("BRIDGE_DATA_DIR", str(BASE_DIR / "data")),
            worker_count=int(os.getenv("ASYNC_WORKER_COUNT", "2")),
            maximum_active_jobs=int(os.getenv("ASYNC_MAX_ACTIVE_JOBS", "100")),
            job_ttl_seconds=int(os.getenv("ASYNC_JOB_TTL_SECONDS", str(48 * 60 * 60))),
            diagnostics_timeout_seconds=int(os.getenv("DIAGNOSTICS_TIMEOUT_SECONDS", "4")),
            gateway_host=os.getenv("OPENCLAW_GATEWAY_HOST", "127.0.0.1"),
            gateway_port=int(os.getenv("OPENCLAW_GATEWAY_PORT", "18789")),
            gateway_token=os.getenv("OPENCLAW_GATEWAY_TOKEN", ""),
            gateway_sdk_root=os.getenv("OPENCLAW_SDK_ROOT", "").strip(),
            openclaw_chat_only=env_bool("OPENCLAW_CHAT_ONLY"),
            gateway_thinking_levels=tuple(
                level.strip() for level in os.getenv("OPENCLAW_THINKING_LEVELS", "off").split(",")
            ),
            direct_url=os.getenv("DIRECT_URL", "").strip(),
            direct_api_key=os.getenv("DIRECT_API_KEY", "").strip(),
            direct_models=tuple(model.strip() for model in os.getenv("DIRECT_MODELS", "").split(",")
                                if model.strip()),
            direct_image_models=tuple(model.strip() for model in os.getenv("DIRECT_IMAGE_MODELS", "").split(",")
                                      if model.strip()),
            direct_prompt_file=os.getenv("DIRECT_PROMPT_FILE", "direct-prompt.example.txt").strip(),
            direct_timeout_seconds=int(os.getenv("DIRECT_TIMEOUT_SECONDS", "60")),
            deepseek_api_key=os.getenv("DEEPSEEK_API_KEY", "").strip(),
        )
        config.validate()
        return config

    def validate(self) -> None:
        if len(self.bridge_token) < 32:
            raise ValueError("BRIDGE_TOKEN must contain at least 32 characters")
        if self.mode == "cli":
            raise ValueError("CLI mode has been removed. Use http or openclaw-gateway.")
        if self.mode not in {"mock", "http", "openclaw-gateway"}:
            raise ValueError("OPENCLAW_MODE must be http or openclaw-gateway (or enable MOCK_MODE)")
        if not 1 <= self.port <= 65535:
            raise ValueError("BRIDGE_PORT is invalid")
        if self.mode != "mock" and not self.openclaw_chat_only:
            raise ValueError("Set OPENCLAW_CHAT_ONLY=true after configuring a tool-disabled upstream")
        if not 5 <= self.openclaw_timeout_seconds <= 600:
            raise ValueError("OPENCLAW_TIMEOUT_SECONDS must be between 5 and 600")
        if self.mode == "http":
            validate_http_endpoint(self.upstream_url)
        if self.mode == "openclaw-gateway":
            if not IDENTIFIER_PATTERN.fullmatch(self.openclaw_agent) or self.openclaw_agent.lower() == "main":
                raise ValueError("OPENCLAW_AGENT must identify a dedicated chat-only agent")
            if not self.gateway_token.strip():
                raise ValueError("OPENCLAW_GATEWAY_TOKEN is required in openclaw-gateway mode")
            if self.gateway_host != "127.0.0.1":
                raise ValueError("OPENCLAW_GATEWAY_HOST must be 127.0.0.1")
            if not self.gateway_sdk_root or not (Path(self.gateway_sdk_root) / "package.json").is_file():
                raise ValueError("OPENCLAW_SDK_ROOT must point to an installed OpenClaw package directory")
        if not 1 <= self.worker_count <= 8:
            raise ValueError("ASYNC_WORKER_COUNT must be between 1 and 8")
        if not 1 <= self.maximum_active_jobs <= 10_000:
            raise ValueError("ASYNC_MAX_ACTIVE_JOBS is invalid")
        if not 3600 <= self.job_ttl_seconds <= 7 * 24 * 60 * 60:
            raise ValueError("ASYNC_JOB_TTL_SECONDS must be between 1 hour and 7 days")
        if not 1 <= self.diagnostics_timeout_seconds <= 10:
            raise ValueError("DIAGNOSTICS_TIMEOUT_SECONDS must be between 1 and 10")
        if not 1 <= self.gateway_port <= 65535:
            raise ValueError("OPENCLAW_GATEWAY_PORT is invalid")
        levels = self.gateway_thinking_levels
        if not levels or levels[0] != "off" or len(set(levels)) != len(levels) or not set(levels) <= GATEWAY_THINKING_LEVELS:
            raise ValueError("OPENCLAW_THINKING_LEVELS must start with off and may include high,max")
        if not 1 <= self.direct_timeout_seconds <= 600:
            raise ValueError("DIRECT_TIMEOUT_SECONDS must be between 1 and 600")
        if len(set(self.direct_image_models)) != len(self.direct_image_models) or not set(self.direct_image_models).issubset(self.direct_models):
            raise ValueError("DIRECT_IMAGE_MODELS must list unique models from DIRECT_MODELS")

    def make_direct_relay(self) -> Optional[DirectRelay]:
        settings = (self.direct_url, self.direct_api_key, self.direct_models, self.direct_image_models)
        if not any(settings):
            return None
        if not (self.direct_url and self.direct_api_key and self.direct_models and self.direct_prompt_file):
            raise ValueError("Direct relay requires DIRECT_URL, DIRECT_API_KEY, DIRECT_MODELS and DIRECT_PROMPT_FILE")
        if not all(33 <= ord(character) <= 126 for character in self.direct_api_key):
            raise ValueError("DIRECT_API_KEY must contain printable ASCII without whitespace")
        if len(set(self.direct_models)) != len(self.direct_models) or not all(
            MODEL_ID_PATTERN.fullmatch(model) for model in self.direct_models
        ):
            raise ValueError("DIRECT_MODELS must contain unique model IDs of at most 128 characters")
        prompt = read_prompt(BASE_DIR / self.direct_prompt_file)
        return DirectRelay(self.direct_url, self.direct_api_key, prompt, self.direct_timeout_seconds)


class OpenClawBadResponse(RuntimeError):
    pass


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def validate_http_endpoint(url: str) -> None:
    try:
        target = urllib.parse.urlsplit(url)
        port = target.port
        if (
            target.scheme in {"http", "https"} and target.hostname and
            target.username is None and target.password is None and
            "?" not in url and "#" not in url and "\\" not in url and
            (port is None or port > 0) and all(33 <= ord(character) <= 126 for character in url)
        ):
            return
    except ValueError:
        pass
    raise ValueError("OPENCLAW_HTTP_URL must be an HTTP(S) URL without credentials, query, or fragment")


class OpenClawAdapter:
    def __init__(self, config: Config) -> None:
        self.config = config
        self._locks: Dict[str, threading.Lock] = {}
        self._locks_guard = threading.Lock()
        self._http = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())

    def chat(
        self, message: str, session_id: str, *,
        on_partial: Optional[Callable[[str], None]] = None, thinking_level: str = "off",
        on_phase: Optional[Callable[[str, Optional[str]], None]] = None,
        show_thinking: bool = False,
        photo: Optional[str] = None,
    ) -> str:
        lock = self._lock_for(session_id)
        with lock:
            if on_phase is not None:
                on_phase("dispatching", None)
            if self.config.mode == "mock":
                return self._mock_reply(message)
            if self.config.mode == "openclaw-gateway":
                return self._stream_reply(message, session_id, on_partial, thinking_level, on_phase, show_thinking, photo)
            return self._http_reply(message, session_id)

    def _session_key(self, session_id: str) -> str:
        return f"agent:{self.config.openclaw_agent}:{session_id}"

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

    def _http_reply(self, message: str, session_id: str) -> str:
        body = json.dumps({"message": message, "session_id": session_id}).encode("utf-8")
        headers = {"Content-Type": "application/json"}
        if self.config.upstream_token:
            headers["Authorization"] = "Bearer " + self.config.upstream_token
        request = urllib.request.Request(self.config.upstream_url, data=body, headers=headers, method="POST")
        try:
            with self._http.open(request, timeout=self.config.openclaw_timeout_seconds) as response:
                raw = response.read(MAX_STREAM_REPLY_BYTES + 1)
                if len(raw) > MAX_STREAM_REPLY_BYTES:
                    raise OpenClawBadResponse("OpenClaw 上游回复过长。")
        except urllib.error.HTTPError as exc:
            exc.close()
            if exc.code in {408, 504}:
                raise TimeoutError("OpenClaw 回复超时。") from exc
            LOG.warning("OpenClaw HTTP upstream returned %s", exc.code)
            raise RuntimeError("OpenClaw 上游返回错误（%s）。" % exc.code) from exc
        except TimeoutError:
            raise
        except urllib.error.URLError as exc:
            if isinstance(exc.reason, TimeoutError):
                raise TimeoutError("OpenClaw 回复超时。") from exc
            raise RuntimeError("无法连接 OpenClaw 上游。") from exc
        try:
            payload = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise OpenClawBadResponse("OpenClaw 上游返回了非法 JSON。") from exc
        reply = extract_reply(payload)
        if not reply:
            raise OpenClawBadResponse("OpenClaw 上游没有返回文字内容。")
        return reply

    def _stream_reply(
        self, message: str, session_id: str, on_partial: Optional[Callable[[str], None]], thinking_level: str,
        on_phase: Optional[Callable[[str, Optional[str]], None]], show_thinking: bool,
        photo: Optional[str] = None,
    ) -> str:
        node = shutil.which("node")
        if not node:
            raise RuntimeError("流式模式需要 Node.js。")
        body = json.dumps({
            "message": message,
            "sessionKey": self._session_key(session_id),
            "thinking": thinking_level,
            "showThinking": show_thinking,
            "attachments": [{"type": "image", "mimeType": "image/jpeg",
                             "content": photo, "fileName": "photo.jpg"}] if photo else None,
            "port": self.config.gateway_port,
            "token": self.config.gateway_token,
            "timeoutMs": self.config.openclaw_timeout_seconds * 1000,
            "sdkRoot": str(Path(self.config.gateway_sdk_root).resolve()),
        }).encode("utf-8")
        return asyncio.run(self._read_gateway_reply(node, body, on_partial, on_phase, show_thinking))

    async def _read_gateway_reply(
        self, node: str, body: bytes, on_partial: Optional[Callable[[str], None]],
        on_phase: Optional[Callable[[str, Optional[str]], None]], show_thinking: bool,
    ) -> str:
        process = await asyncio.create_subprocess_exec(
            node, str(BASE_DIR / "gateway_stream.mjs"),
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL, limit=MAX_GATEWAY_FRAME_BYTES,
            env={key: os.environ[key] for key in ("PATH", "SystemRoot") if key in os.environ},
        )
        try:
            return await asyncio.wait_for(
                self._read_gateway_frames(process, body, on_partial, on_phase, show_thinking),
                timeout=self.config.openclaw_timeout_seconds,
            )
        except (asyncio.TimeoutError, TimeoutError) as exc:
            raise TimeoutError("OpenClaw 回复超时。") from exc
        except (KeyError, TypeError, ValueError) as exc:
            raise OpenClawBadResponse("OpenClaw 返回了无法识别的数据。") from exc
        except OSError as exc:
            raise RuntimeError("OpenClaw 流式回复中断。") from exc
        finally:
            if process.returncode is None:
                try:
                    process.kill()
                except ProcessLookupError:
                    pass
            await process.wait()

    @staticmethod
    async def _read_gateway_frames(
        process: asyncio.subprocess.Process, body: bytes, on_partial: Optional[Callable[[str], None]],
        on_phase: Optional[Callable[[str, Optional[str]], None]], show_thinking: bool,
    ) -> str:
        process.stdin.write(body)
        await process.stdin.drain()
        process.stdin.close()
        last_publish = float("-inf")
        reply = None
        while line := await process.stdout.readline():
            if not line.startswith(GATEWAY_FRAME_PREFIX):
                continue
            frame = json.loads(line[len(GATEWAY_FRAME_PREFIX):])
            kind = frame["type"]
            if kind in {"delivered", "thinking"}:
                preview = frame.get("text") if show_thinking and kind == "thinking" else None
                if on_phase is not None:
                    on_phase(kind, preview[:MAX_PREVIEW_CHARS] if isinstance(preview, str) else None)
                continue
            if kind == "invalid":
                raise OpenClawBadResponse("OpenClaw 没有返回完整的流式回复。")
            if kind == "timeout":
                raise TimeoutError("OpenClaw 回复超时。")
            text = frame["text"]
            if not isinstance(text, str) or len(text.encode("utf-8")) > MAX_STREAM_REPLY_BYTES:
                raise ValueError("Invalid Gateway reply text")
            if kind == "final":
                reply = text
            elif (
                kind == "partial" and on_partial is not None and text
                and time.monotonic() - last_publish >= STREAM_PARTIAL_INTERVAL
            ):
                on_partial(text)
                last_publish = time.monotonic()
        if await process.wait() != 0:
            raise RuntimeError("OpenClaw 流式回复中断。")
        if reply and reply.strip():
            return reply
        raise OpenClawBadResponse("OpenClaw 没有返回完整的流式回复。")

    def component_status(self) -> Dict[str, str]:
        if self.config.mode == "mock":
            return {"gateway": "ok", "openclaw": "ok"}
        if self.config.mode == "http":
            parsed = urllib.parse.urlsplit(self.config.upstream_url)
            configured = parsed.scheme in {"http", "https"} and bool(parsed.hostname)
            return {"gateway": "configured" if configured else "unavailable", "openclaw": "configured"}
        try:
            with socket.create_connection(
                (self.config.gateway_host, self.config.gateway_port),
                timeout=min(self.config.diagnostics_timeout_seconds, 3),
            ):
                pass
        except OSError:
            return {"gateway": "unavailable", "openclaw": "unavailable"}
        sdk_present = bool(self.config.gateway_sdk_root) and (Path(self.config.gateway_sdk_root) / "package.json").is_file()
        ready = sdk_present and shutil.which("node") is not None
        return {"gateway": "ok", "openclaw": "ok" if ready else "unavailable"}


def extract_reply(payload: Any) -> Optional[str]:
    """Tolerate current and older OpenClaw JSON output envelopes."""
    if isinstance(payload, str):
        return payload if payload.strip() else None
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
            return value
    for key in ("result", "response", "output", "payload", "payloads", "data", "messages"):
        if key in payload:
            found = extract_reply(payload[key])
            if found:
                return found
    return None


class AsyncJobWorker:
    def __init__(self, server: "BridgeServer") -> None:
        self.server = server
        self.stop_event = threading.Event()
        self.wake_event = threading.Event()
        self.threads: list[threading.Thread] = []
        self.cleanup_thread: Optional[threading.Thread] = None

    def start(self) -> None:
        for index in range(self.server.config.worker_count):
            thread = threading.Thread(target=self._run, name="job-worker-%d" % index, daemon=True)
            thread.start()
            self.threads.append(thread)
        self.cleanup_thread = threading.Thread(target=self._cleanup, name="job-cleanup", daemon=True)
        self.cleanup_thread.start()

    def wake(self) -> None:
        self.wake_event.set()

    def stop(self) -> None:
        self.stop_event.set()
        self.wake_event.set()
        for thread in self.threads:
            thread.join(timeout=3)
        if self.cleanup_thread:
            self.cleanup_thread.join(timeout=3)

    def _run(self) -> None:
        while not self.stop_event.is_set():
            job = self.server.store.claim_next_job()
            if job is None:
                self.wake_event.wait(0.5)
                self.wake_event.clear()
                continue
            job_id = job["job_id"]
            model = job["model"]

            def on_phase(phase: str, preview: Optional[str] = None) -> None:
                self.server.store.update_phase(job_id, phase, preview)

            def on_partial(text: str) -> None:
                self.server.store.update_partial_result(job_id, text)

            try:
                if model is not None:
                    relay = self.server.relay_for_model(model)
                    on_phase("dispatching")
                    reply = relay.chat(
                        model, job["request_text"], self.server.store.direct_history(job["conversation_id"]),
                        show_thinking=bool(job["show_thinking"]), on_phase=on_phase, on_partial=on_partial,
                        photo=job["photo"],
                    )
                elif self.server.gateway_streaming:
                    reply = self.server.adapter.chat(
                        job["request_text"], job["session_id"], thinking_level=job["thinking_level"],
                        show_thinking=bool(job["show_thinking"]), on_phase=on_phase, on_partial=on_partial,
                        photo=job["photo"],
                    )
                else:
                    reply = self.server.adapter.chat(job["request_text"], job["session_id"], on_phase=on_phase)
            except RelayError as exc:
                code = exc.code
            except OpenClawBadResponse:
                code = "OPENCLAW_BAD_RESPONSE"
            except TimeoutError:
                code = "DIRECT_TIMEOUT" if model is not None else "OPENCLAW_TIMEOUT"
            except Exception:
                code = "DIRECT_UPSTREAM_UNAVAILABLE" if model is not None else "OPENCLAW_UNAVAILABLE"
            else:
                self.server.store.complete_job(job_id, reply)
                continue
            LOG.warning("Async request failed (code=%s)", code)
            self.server.store.fail_job(job_id, code)

    def _cleanup(self) -> None:
        while not self.stop_event.wait(60 * 60):
            removed = self.server.store.cleanup_expired(self.server.config.job_ttl_seconds)
            if removed:
                LOG.info("Expired async jobs removed: %s", removed)


class BridgeServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, address: Any, handler: Any, config: Config) -> None:
        self.direct_relay = config.make_direct_relay()
        self.deepseek_relay = (
            DirectRelay("https://api.deepseek.com/chat/completions", config.deepseek_api_key,
                        read_prompt(BASE_DIR / config.direct_prompt_file), config.direct_timeout_seconds)
            if config.deepseek_api_key else None
        )
        self.deepseek_models = ("deepseek-flash", "deepseek-v4-pro") if self.deepseek_relay else ()
        default_image_models = ("deepseek-flash",) if self.deepseek_relay else ()
        direct_image_models = config.direct_image_models if self.direct_relay else ()
        self.image_models = tuple(dict.fromkeys(default_image_models + direct_image_models))
        super().__init__(address, handler)
        self.config = config
        self.gateway_streaming = config.mode == "openclaw-gateway"
        self.thinking_levels = config.gateway_thinking_levels if self.gateway_streaming else ()
        self.capabilities = CAPABILITIES + (
            ["chat_job_streaming"] if self.gateway_streaming or self.direct_relay or self.deepseek_relay else []
        ) + (["image_attachments"] if self.gateway_streaming or self.image_models else [])
        self.stream_slots = threading.BoundedSemaphore(STREAM_MAX_SUBSCRIBERS)
        self.adapter = OpenClawAdapter(config)
        self.store = JobStore(Path(config.data_dir), config.maximum_active_jobs)
        self.store.cleanup_expired(config.job_ttl_seconds)
        self.started_at = time.monotonic()
        self.worker = AsyncJobWorker(self)
        self.worker.start()

    def server_close(self) -> None:
        worker = getattr(self, "worker", None)
        if worker is not None:
            worker.stop()
        super().server_close()

    def job_streams(self, job: Dict[str, Any]) -> bool:
        return job["model"] is not None or self.gateway_streaming

    def relay_for_model(self, model: str) -> DirectRelay:
        if model in self.deepseek_models:
            return self.deepseek_relay
        if self.direct_relay is None:
            raise RelayError("DIRECT_NOT_CONFIGURED")
        if model not in self.config.direct_models:
            raise RelayError("DIRECT_MODEL_UNAVAILABLE")
        return self.direct_relay


class RequestHandler(BaseHTTPRequestHandler):
    server_version = "RyougiBridge/2.5.1"

    def do_GET(self) -> None:
        path = urllib.parse.urlsplit(self.path).path
        if path == "/health":
            health = {
                "success": True, "status": "ok", "mode": self.server.config.mode,
                "capabilities": self.server.capabilities,
                "thinking_levels": self.server.thinking_levels,
            }
            if self.server.direct_relay is not None or self.server.deepseek_relay is not None:
                health["direct_models"] = tuple(dict.fromkeys(self.server.config.direct_models + self.server.deepseek_models))
            health["image_models"] = self.server.image_models
            self._json(HTTPStatus.OK, health)
            return
        if not self._is_authorized():
            self._json(HTTPStatus.UNAUTHORIZED, {"success": False, "error": "Token 无效。"})
            return
        if path == "/v1/capabilities":
            self._json(HTTPStatus.OK, {"success": True, "capabilities": self.server.capabilities})
            return
        if path == "/v1/diagnostics":
            started = time.monotonic()
            components = self.server.adapter.component_status()
            components["bridge"] = "ok"
            self._json(HTTPStatus.OK, {
                "success": True, "components": components,
                "duration_ms": round((time.monotonic() - started) * 1000),
            })
            return
        match = JOB_PATH_PATTERN.fullmatch(path)
        if match:
            job = self.server.store.get_job(match.group(1).lower())
            wants_events = match.group(2) is not None
            if job is None or (wants_events and not self.server.job_streams(job)):
                self._json(HTTPStatus.NOT_FOUND, {"success": False, "error": "job not found"})
                return
            if wants_events:
                self._stream_job(job)
            else:
                self._json(HTTPStatus.OK, self._public_job(job))
            return
        self._json(HTTPStatus.NOT_FOUND, {"success": False, "error": "not found"})

    def _stream_job(self, job: Dict[str, Any]) -> None:
        if not self.server.stream_slots.acquire(blocking=False):
            self._json(HTTPStatus.SERVICE_UNAVAILABLE, {"success": False, "error": "too many subscriptions"})
            return
        try:
            self.protocol_version = "HTTP/1.1"
            self.close_connection = True
            self.connection.settimeout(5)
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.send_header("Cache-Control", "no-store, no-transform")
            self.send_header("Connection", "close")
            self.send_header("X-Accel-Buffering", "no")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()

            job_id = job["job_id"]
            deadline = time.monotonic() + STREAM_SUBSCRIPTION_SECONDS
            last_write = time.monotonic()
            previous = None
            while job is not None and time.monotonic() < deadline:
                snapshot = self._public_job(job)
                if snapshot != previous:
                    data = json.dumps(snapshot, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
                    self.wfile.write(b"data: " + data + b"\n\n")
                    self.wfile.flush()
                    if job["status"] in {"completed", "failed"}:
                        return
                    previous = snapshot
                    last_write = time.monotonic()
                elif time.monotonic() - last_write >= STREAM_HEARTBEAT_SECONDS:
                    self.wfile.write(b": heartbeat\n\n")
                    self.wfile.flush()
                    last_write = time.monotonic()
                if self.server.worker.stop_event.wait(STREAM_SNAPSHOT_INTERVAL):
                    return
                job = self.server.store.get_job(job_id)
        except (ConnectionError, TimeoutError, socket.timeout):
            # The subscription is independent of the worker and may be resumed.
            pass
        finally:
            self.server.stream_slots.release()

    def do_POST(self) -> None:
        path = urllib.parse.urlsplit(self.path).path
        if not self._is_authorized():
            self._json(HTTPStatus.UNAUTHORIZED, {"success": False, "error": "Token 无效。"})
            return
        payload = self._read_json(MAX_JOB_BODY_BYTES if path == "/v1/chat/jobs" else MAX_BODY_BYTES)
        if payload is None:
            return
        if path == "/chat":
            self._legacy_chat(payload)
        elif path == "/v1/chat/jobs":
            self._create_job(payload)
        else:
            self._json(HTTPStatus.NOT_FOUND, {"success": False, "error": "not found"})

    def _legacy_chat(self, payload: Dict[str, Any]) -> None:
        if payload.get("photo") is not None:
            self._bad_request("当前接口不支持照片。", "PHOTO_UNSUPPORTED")
            return
        validated = self._validated_chat(payload, require_ids=False)
        if validated is None:
            return
        message, session_id, _, _ = validated
        if not self._validated_gateway_message(message):
            return
        try:
            reply = self.server.adapter.chat(message, session_id)
        except TimeoutError:
            LOG.warning("OpenClaw request timed out")
            self._json(HTTPStatus.GATEWAY_TIMEOUT, {"success": False, "error": "OpenClaw 回复超时。"})
            return
        except Exception:
            LOG.warning("Chat request failed")
            self._json(
                HTTPStatus.BAD_GATEWAY,
                {"success": False, "error": "OpenClaw 暂时不可用。"},
            )
            return
        self._json(HTTPStatus.OK, {"success": True, "reply": reply})

    def _create_job(self, payload: Dict[str, Any]) -> None:
        validated = self._validated_chat(payload, require_ids=True)
        if validated is None:
            return
        message, session_id, request_id, conversation_id = validated
        model = payload.get("model")
        if model is not None and (not isinstance(model, str) or not MODEL_ID_PATTERN.fullmatch(model)):
            self._bad_request("model 无效。", "INVALID_MODEL")
            return
        photo = payload.get("photo")
        if photo is not None:
            if model is None and self.server.image_models:
                model = self.server.image_models[0]
            if model is not None and model not in self.server.image_models:
                self._bad_request("当前模型不支持图片，请切换到支持照片的模型。", "PHOTO_MODEL_UNSUPPORTED")
                return
            if model is None and not self.server.gateway_streaming:
                self._bad_request("当前 Bridge 不支持 OpenClaw 照片。", "PHOTO_UNSUPPORTED")
                return
            try:
                if not isinstance(photo, str) or len(photo) > ((MAX_PHOTO_BYTES + 2) // 3) * 4:
                    raise ValueError()
                image = base64.b64decode(photo, validate=True)
                if len(image) > MAX_PHOTO_BYTES or not image.startswith(b"\xff\xd8") or not image.endswith(b"\xff\xd9"):
                    raise ValueError()
            except (ValueError, binascii.Error):
                self._bad_request("照片必须是有效且不超过 512 KB 的 JPEG。", "INVALID_PHOTO")
                return
        if model is None and not self._validated_gateway_message(message):
            return
        show_thinking = payload.get("show_thinking", False)
        if not isinstance(show_thinking, bool):
            self._bad_request("show_thinking 必须是布尔值。", "INVALID_SHOW_THINKING")
            return
        thinking_level = "off" if photo is not None and model is not None else payload.get("thinking_level", "off")
        allowed_levels = self.server.thinking_levels if model is None else ("off",)
        if "thinking_level" in payload and (
            not isinstance(thinking_level, str) or thinking_level not in allowed_levels
        ):
            self._bad_request("thinking_level 不受当前 Bridge 支持。")
            return
        try:
            job, created = self.server.store.create_or_get_job(
                request_id=request_id, conversation_id=conversation_id,
                session_id=session_id, request_text=message,
                retry_failed=payload.get("retry_failed", True) is not False,
                thinking_level=thinking_level, model=model, show_thinking=show_thinking,
                photo=photo,
                validate_new=(lambda: self.server.relay_for_model(model)) if model is not None else None,
            )
        except RelayError as exc:
            if exc.code == "DIRECT_NOT_CONFIGURED":
                self._json(HTTPStatus.SERVICE_UNAVAILABLE, {
                    "success": False, "error": "Direct relay is disabled.", "error_code": exc.code,
                })
            else:
                self._bad_request("Direct model is unavailable.", exc.code)
            return
        except QueueFullError:
            self._json(HTTPStatus.SERVICE_UNAVAILABLE, {
                "success": False, "error": "job queue full", "error_code": "QUEUE_FULL",
            })
            return
        if job["status"] == "queued":
            self.server.worker.wake()
        status = HTTPStatus.ACCEPTED if created or job["status"] in {"queued", "running"} else HTTPStatus.OK
        self._json(status, self._public_job(job))

    def _validated_chat(self, payload: Dict[str, Any], *, require_ids: bool) -> Optional[Tuple[str, str, str, str]]:
        message = payload.get("message")
        session_id = payload.get("session_id", "watch-main")
        request_id = payload.get("request_id", "")
        conversation_id = payload.get("conversation_id", "")
        if not isinstance(message, str) or not message.strip():
            self._bad_request("message 不能为空。")
            return None
        if len(message) > MAX_MESSAGE_CHARS:
            self._json(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, {"success": False, "error": "message 太长。"})
            return None
        try:
            message.encode("utf-8")
        except UnicodeEncodeError:
            self._bad_request("message 包含无效字符。")
            return None
        if not isinstance(session_id, str) or not SESSION_PATTERN.fullmatch(session_id):
            self._bad_request("session_id 无效。")
            return None
        if require_ids:
            try:
                request_id = str(uuid.UUID(request_id)).lower()
                conversation_id = str(uuid.UUID(conversation_id)).lower()
            except (ValueError, AttributeError, TypeError):
                self._bad_request("request_id 或 conversation_id 无效。")
                return None
        return message, session_id, request_id, conversation_id

    def _validated_gateway_message(self, message: str) -> bool:
        if self.server.gateway_streaming and message.lstrip().startswith(("/", "!")):
            self._bad_request("Gateway 仅接受聊天消息。", "CHAT_COMMAND_UNSUPPORTED")
            return False
        return True

    def _read_json(self, maximum: int = MAX_BODY_BYTES) -> Optional[Dict[str, Any]]:
        try:
            length = int(self.headers.get("Content-Length") or "0")
        except ValueError:
            self._bad_request("Content-Length 无效。")
            return None
        if length <= 0:
            self._bad_request("请求内容为空。")
            return None
        if length > maximum:
            self._json(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, {"success": False, "error": "请求内容过大。"})
            return None
        try:
            payload = json.loads(self.rfile.read(length).decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            self._bad_request("请求不是有效 JSON。")
            return None
        if not isinstance(payload, dict):
            self._bad_request("请求必须是 JSON object。")
            return None
        return payload

    def _is_authorized(self) -> bool:
        expected = "Bearer " + self.server.config.bridge_token
        supplied = self.headers.get("Authorization", "")
        return hmac.compare_digest(supplied.encode("utf-8"), expected.encode("utf-8"))

    def _public_job(self, job: Dict[str, Any]) -> Dict[str, Any]:
        payload: Dict[str, Any] = {
            "success": True, "job_id": job["job_id"], "request_id": job["request_id"],
            "conversation_id": job["conversation_id"], "status": job["status"],
            "created_at": job["created_at"],
        }
        if job["phase"] is not None:
            payload["phase"] = job["phase"]
        if job["show_thinking"] and job["thinking_preview"]:
            payload["thinking_preview"] = job["thinking_preview"]
        if self.server.job_streams(job):
            payload["streaming"] = True
            if job["model"] is None:
                payload["thinking_level"] = job["thinking_level"]
            if job["status"] == "running" and job["result_text"] is not None:
                payload["partial_result"] = job["result_text"]
        if job["status"] == "completed":
            payload["result"] = job["result_text"]
            payload["completed_at"] = job["completed_at"]
        elif job["status"] == "failed":
            payload["error_code"] = job["error_code"] or "OPENCLAW_UNAVAILABLE"
            payload["completed_at"] = job["completed_at"]
        return payload

    def _bad_request(self, message: str, code: Optional[str] = None) -> None:
        payload = {"success": False, "error": message}
        if code is not None:
            payload["error_code"] = code
        self._json(HTTPStatus.BAD_REQUEST, payload)

    def _json(self, status: HTTPStatus, payload: Dict[str, Any]) -> None:
        body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        self.send_response(status.value)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format: str, *args: Any) -> None:
        # Do not log request paths, query strings, addresses, or identifiers.
        return


def make_server(config: Config) -> BridgeServer:
    return BridgeServer((config.host, config.port), RequestHandler, config)


def main() -> None:
    parser = argparse.ArgumentParser(description="RyougiWatch Bridge")
    parser.add_argument("--check-config", action="store_true", help="validate configuration without network or job storage")
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    try:
        config = Config.from_environment()
        if args.check_config:
            config.make_direct_relay()
            if config.deepseek_api_key:
                read_prompt(BASE_DIR / config.direct_prompt_file)
            print("Bridge configuration is valid.")
            return
        server = make_server(config)
    except ValueError as exc:
        raise SystemExit("Configuration error: %s" % exc)
    except OSError:
        raise SystemExit("Bridge could not read its configuration or start.")
    LOG.info("Ryougi Bridge started (mode=%s, workers=%s)", config.mode, config.worker_count)
    try:
        server.serve_forever(poll_interval=0.5)
    except KeyboardInterrupt:
        LOG.info("Stopping")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
