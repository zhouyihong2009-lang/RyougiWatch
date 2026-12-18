import json
import os
import shutil
import sqlite3
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
import uuid
from contextlib import closing
from dataclasses import replace
from pathlib import Path
from unittest import mock

import server
from job_store import JobStore, QueueFullError


TOKEN = "t" * 40
REQUEST_ID = "d2719b27-f22e-4e25-a17a-29bc4720040f"
CONVERSATION_ID = "fc94f7d3-f2e0-4248-b212-545c91806eb1"


def config(mode="mock", data_dir=None, workers=2):
    return server.Config(
        host="127.0.0.1",
        port=0,
        bridge_token=TOKEN,
        mode=mode,
        openclaw_agent="watch-chat",
        openclaw_timeout_seconds=10,
        upstream_url="",
        upstream_token="",
        data_dir=data_dir or tempfile.mkdtemp(prefix="ryougi-tests-"),
        worker_count=workers,
    )


class RunningServer:
    def __init__(self, mode="mock"):
        self.temp = tempfile.TemporaryDirectory(prefix="ryougi-http-tests-")
        self.config = config(mode, self.temp.name)

    def __enter__(self):
        self.httpd = server.make_server(self.config)
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()
        self.base = "http://127.0.0.1:%d" % self.httpd.server_address[1]
        return self

    def __exit__(self, *_):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.thread.join(timeout=2)
        self.temp.cleanup()

    def request(self, path, body=None, token=TOKEN, *, timeout=3):
        data = json.dumps(body).encode("utf-8") if body is not None else None
        headers = {"Content-Type": "application/json"}
        if token is not None:
            headers["Authorization"] = "Bearer " + token
        request = urllib.request.Request(
            self.base + path,
            data=data,
            headers=headers,
            method="POST" if data is not None else "GET",
        )
        try:
            with urllib.request.urlopen(request, timeout=timeout) as response:
                return response.status, json.loads(response.read())
        except urllib.error.HTTPError as exc:
            try:
                return exc.code, json.loads(exc.read())
            finally:
                exc.close()

    def create_job(self, request_id=REQUEST_ID, **options):
        body = {
            "message": "你好",
            "session_id": "watch-main",
            "request_id": request_id,
            "conversation_id": CONVERSATION_ID,
            **options,
        }
        return self.request("/v1/chat/jobs", body)

    def await_terminal(self, job_id, timeout=3):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            status, payload = self.request("/v1/chat/jobs/" + job_id)
            if payload.get("status") in {"completed", "failed"}:
                return status, payload
            time.sleep(0.02)
        self.fail("job did not reach a terminal state")

    def fail(self, message):
        raise AssertionError(message)


class StreamingGateway:
    def __init__(self, ending="done"):
        self.ending = ending

    def __enter__(self):
        self.temp = tempfile.TemporaryDirectory(prefix="ryougi-gateway-tests-")
        self.package = Path(self.temp.name)
        (self.package / "package.json").write_text(json.dumps({
            "name": "openclaw", "exports": {"./plugin-sdk/gateway-runtime": "./gateway.mjs"},
        }))
        (self.package / "ending").write_text(self.ending)
        (self.package / "gateway.mjs").write_text(r"""
import { existsSync, readFileSync, writeFileSync } from "node:fs";

const file = name => new URL(name, import.meta.url);
export class GatewayClient {
    constructor(options) { this.options = options; }
    start() { queueMicrotask(() => this.options.onHelloOk()); }
    async request(method, args) {
        if (process.env.BRIDGE_TEST_ENV_SENTINEL !== undefined) {
            throw new Error("Bridge inherited an unrelated environment variable");
        }
        const {onEvent, onClose, url, token, scopes, caps} = this.options;
        if (method === "skills.status") return { skills: [{ name: "superpowers", eligible: args.agentId === "watch-agent" }] };
        if (method === "plugins.list") return { plugins: [{ id: "test-plugin", runtime: { state: "active" } }] };
        if (method === "tools.catalog") return { groups: [] };
        if (method === "sessions.list") return { defaults: { thinkingLevels: ["off", "max", "ultra"].map(id => ({ id })) } };
        writeFileSync(file("request.json"), JSON.stringify({method,args,url,token,scopes,caps}));
        const emit = (state, text, runId = args.idempotencyKey, sessionKey = args.sessionKey) => onEvent({
            event: "chat",
            payload: { runId, sessionKey, state, errorMessage: "private upstream error",
                errorCode: ending === "timeout" ? "TIMEOUT" : undefined,
                message: { role: "assistant", content: [{type: "thinking", thinking: "private"},
                    {type: "text", text}] } }
        });
        const ending = readFileSync(file("ending"), "utf8");
        if (caps?.includes("tool-events")) {
            const tool = (runId, name, args) => onEvent({ event: "agent", payload: {
                runId, stream: "tool", sessionKey: this.sessionKey,
                data: { phase: "start", name, args },
            } });
            tool("other-job", "other-run", {});
            tool(args.idempotencyKey, "edit", { path: "fixture.md", newText: "private content" });
        }
        emit("delta", "unrelated event", "other-job");
        emit("delta", "foreign session", args.idempotencyKey, "agent:watch-chat:another-session");
        if (ending === "staged") {
            const waitFor = name => new Promise(resolve => {
                this.poll = setInterval(() => {
                    if (!existsSync(file(name))) return;
                    clearInterval(this.poll);
                    resolve();
                }, 20);
            });
            await waitFor("ack");
            void (async () => {
                await waitFor("reasoning");
                emit("delta", "");
                await waitFor("release");
                emit("final", "answer");
            })();
            return {runId: args.idempotencyKey, status: "started"};
        }
        emit("delta", "第一段\n");
        this.poll = setInterval(() => {
            if (!existsSync(file("release"))) return;
            clearInterval(this.poll);
            if (ending === "done") emit("final", "第一段\n第二段");
            if (ending === "empty") emit("final", "");
            if (ending === "attachment") emit("final", "附件如下\n\n````file:说明.txt\nα\n  beta\n```\n````\n");
            if (ending === "error") emit("error", "");
            if (ending === "timeout") emit("error", "");
            if (ending === "eof") onClose();
        }, 30);
        return {runId: args.idempotencyKey, status: "started"};
    }
    async stopAndWait() { clearInterval(this.poll); }
}
""", encoding="utf-8")
        return self

    def __exit__(self, *_):
        self.temp.cleanup()

    @property
    def request(self):
        return json.loads((self.package / "request.json").read_text())

    def release(self):
        (self.package / "release").touch()

    def bridge(self):
        app = RunningServer("openclaw-gateway")
        app.config = replace(
            app.config, gateway_sdk_root=str(self.package), gateway_token=TOKEN,
            gateway_thinking_levels=("off", "high", "max"),
        )
        return app


def next_snapshot(response):
    while line := response.readline():
        if line.startswith(b"data: "):
            if response.readline().strip():
                raise AssertionError("SSE snapshot is missing its blank line")
            return json.loads(line[6:])
    raise AssertionError("SSE connection closed before the next snapshot")


class BridgeHTTPTests(unittest.TestCase):
    def test_photo_is_forwarded_as_gateway_attachment(self):
        # A tiny JPEG fixture; the test verifies the exact wire bytes.
        photo = "/9j/2Q=="
        with StreamingGateway() as gateway, gateway.bridge() as app:
            _, health = app.request("/health")
            self.assertIn("image_attachments", health["capabilities"])
            status, job = app.create_job(photo=photo)
            self.assertEqual(status, 202)
            deadline = time.monotonic() + 3
            while not (gateway.package / "request.json").exists() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertEqual(gateway.request["args"]["attachments"], [
                {"type": "image", "mimeType": "image/jpeg", "content": photo, "fileName": "photo.jpg"}
            ])
            gateway.release()
            self.assertEqual(app.await_terminal(job["job_id"])[1]["status"], "completed")

    def test_health_keeps_legacy_fields_and_adds_capabilities(self):
        with RunningServer() as app:
            status, payload = app.request("/health")
            self.assertEqual(status, 200)
            self.assertEqual(payload["success"], True)
            self.assertEqual(payload["status"], "ok")
            self.assertEqual(payload["mode"], "mock")
            self.assertIn("async_chat_jobs", payload["capabilities"])
            self.assertIn("persistent_job_results", payload["capabilities"])
            self.assertNotIn("push_provider", payload)

    def test_legacy_chat_is_unchanged(self):
        with RunningServer() as app:
            status, payload = app.request(
                "/chat",
                {"message": "你好", "session_id": "watch-main", "request_id": REQUEST_ID},
            )
            self.assertEqual(status, 200)
            self.assertTrue(payload["success"])
            self.assertIn("完整看到", payload["reply"])

    def test_authentication_for_all_private_endpoints(self):
        with RunningServer() as app:
            for path, body in [
                ("/chat", {"message": "hello"}),
                ("/v1/chat/jobs", {"message": "hello"}),
            ]:
                status, payload = app.request(path, body, token="wrong")
                self.assertEqual(status, 401)
                self.assertFalse(payload["success"])
            status, _ = app.request("/v1/diagnostics", token="wrong")
            self.assertEqual(status, 401)

    def test_job_create_poll_and_completion(self):
        with RunningServer() as app:
            status, created = app.create_job()
            self.assertEqual(status, 202)
            status, completed = app.await_terminal(created["job_id"])
            self.assertEqual(status, 200)
            self.assertEqual(completed["status"], "completed")
            self.assertIn("完整看到", completed["result"])
            self.assertNotIn("request_text", completed)

    def test_request_id_idempotency_and_duplicate_completed(self):
        with RunningServer() as app:
            _, first = app.create_job()
            _, completed = app.await_terminal(first["job_id"])
            status, duplicate = app.create_job()
            self.assertEqual(status, 200)
            self.assertEqual(duplicate["job_id"], completed["job_id"])
            self.assertEqual(duplicate["status"], "completed")

    def test_failed_job_is_requeued_with_same_job_id(self):
        with RunningServer() as app:
            app.httpd.adapter.chat = mock.Mock(side_effect=RuntimeError("offline"))
            _, first = app.create_job()
            _, failed = app.await_terminal(first["job_id"])
            self.assertEqual(failed["status"], "failed")
            app.httpd.adapter.chat = mock.Mock(return_value="recovered")
            status, retried = app.create_job()
            self.assertEqual(status, 202)
            self.assertEqual(retried["job_id"], first["job_id"])
            _, completed = app.await_terminal(first["job_id"])
            self.assertEqual(completed["result"], "recovered")

    def test_worker_timeout_and_exception_are_contained(self):
        with RunningServer() as app:
            app.httpd.adapter.chat = mock.Mock(side_effect=TimeoutError("slow"))
            _, first = app.create_job()
            _, failed = app.await_terminal(first["job_id"])
            self.assertEqual(failed["error_code"], "OPENCLAW_TIMEOUT")
            app.httpd.adapter.chat = mock.Mock(side_effect=RuntimeError("broken"))
            _, second = app.create_job(str(uuid.uuid4()))
            _, failed = app.await_terminal(second["job_id"])
            self.assertEqual(failed["error_code"], "OPENCLAW_UNAVAILABLE")
            self.assertEqual(app.request("/health")[0], 200)

    def test_job_completion_has_no_server_notification_dependency(self):
        with RunningServer() as app:
            _, created = app.create_job()
            _, completed = app.await_terminal(created["job_id"])
            self.assertEqual(completed["status"], "completed")
            self.assertNotIn("notification_sent", completed)
            self.assertNotIn("push_delivery_error", app.httpd.store.get_job(created["job_id"]))

    def test_diagnostics_is_authenticated_and_safe(self):
        with RunningServer() as app:
            status, payload = app.request("/v1/diagnostics")
            self.assertEqual(status, 200)
            self.assertEqual(payload["components"]["bridge"], "ok")
            self.assertEqual(payload["components"]["gateway"], "ok")
            encoded = json.dumps(payload)
            self.assertNotIn(TOKEN, encoded)
            self.assertNotIn("filesystem", encoded)

    def test_http_validation_and_missing_job(self):
        with RunningServer() as app:
            self.assertEqual(app.request("/chat", {"message": "  "})[0], 400)
            self.assertEqual(app.request("/chat", {"message": "ok", "session_id": "bad session!"})[0], 400)
            self.assertEqual(app.request("/v1/chat/jobs/" + str(uuid.uuid4()))[0], 404)
            self.assertNotIn("direct_models", app.request("/health")[1])
            status, unavailable = app.create_job(model="vendor/fast")
            self.assertEqual((status, unavailable["error_code"]), (503, "DIRECT_NOT_CONFIGURED"))

    @unittest.skipUnless(shutil.which("node"), "OpenClaw streaming requires Node.js")
    def test_stream_publishes_text_before_completion_and_reconnects_to_same_job(self):
        with StreamingGateway() as gateway, gateway.bridge() as app:
            _, created = app.create_job()
            path = "/v1/chat/jobs/" + created["job_id"]
            self.assertEqual(app.request(path + "/events", token="wrong")[0], 401)
            request = urllib.request.Request(app.base + path + "/events", headers={"Authorization": "Bearer " + TOKEN})
            with urllib.request.urlopen(request, timeout=3) as response:
                self.assertEqual(response.headers.get_content_type(), "text/event-stream")
                while True:
                    snapshot = next_snapshot(response)
                    if snapshot.get("partial_result"):
                        break
                    self.assertIn(snapshot["status"], {"queued", "running"})
                self.assertEqual(snapshot["partial_result"], "第一段\n")
                self.assertEqual(snapshot["status"], "running")

            self.assertEqual(app.request(path)[1]["partial_result"], "第一段\n")
            self.assertEqual(app.create_job()[1]["job_id"], created["job_id"])
            with urllib.request.urlopen(request, timeout=3) as response:
                self.assertEqual(next_snapshot(response)["partial_result"], "第一段\n")
                gateway.release()
                while True:
                    snapshot = next_snapshot(response)
                    if snapshot["status"] == "completed":
                        break
                self.assertEqual(snapshot["result"], "第一段\n第二段")
                self.assertEqual(response.read(), b"")

            self.assertEqual(app.request(path)[1]["result"], "第一段\n第二段")
            sent = gateway.request
            self.assertEqual(sent["method"], "chat.send")
            self.assertEqual(sent["url"], "ws://127.0.0.1:18789")
            self.assertEqual(sent["token"], TOKEN)
            self.assertEqual(sent["scopes"], ["operator.read", "operator.write"])
            self.assertEqual(sent["args"]["sessionKey"], "agent:watch-chat:watch-main")
            self.assertEqual(sent["args"]["message"], "你好")
            self.assertFalse(sent["args"]["deliver"])
            self.assertEqual(sent["args"]["thinking"], "off")
            self.assertTrue(uuid.UUID(sent["args"]["idempotencyKey"]))


    @unittest.skipUnless(shutil.which("node"), "OpenClaw streaming requires Node.js")
    def test_thinking_level_is_validated_and_forwarded_per_job(self):
        with StreamingGateway() as gateway, gateway.bridge() as app:
            self.assertEqual(app.request("/health")[1]["thinking_levels"], ["off", "high", "max"])
            self.assertEqual(app.create_job(thinking_level="medium")[0], 400)
            self.assertEqual(app.create_job(thinking_level=[])[0], 400)
            status, job = app.create_job(thinking_level="max")
            self.assertEqual(status, 202)
            self.assertEqual(job["thinking_level"], "max")
            _, duplicate = app.create_job(thinking_level="high")
            self.assertEqual(duplicate["job_id"], job["job_id"])
            self.assertEqual(duplicate["thinking_level"], "max")
            gateway.release()
            _, final = app.await_terminal(job["job_id"])
            self.assertEqual(final["status"], "completed")
            self.assertEqual(gateway.request["args"]["thinking"], "max")
            self.assertEqual(app.request("/v1/models/refresh", {}, timeout=15)[1]["thinking_levels"], ["off", "max", "ultra"])
            self.assertEqual(app.create_job(str(uuid.uuid4()), thinking_level="ultra")[0], 202)

    @unittest.skipUnless(shutil.which("node"), "OpenClaw streaming requires Node.js")
    def test_gateway_ack_and_session_scoped_reasoning_drive_phases(self):
        with StreamingGateway("staged") as gateway, gateway.bridge() as app:
            _, job = app.create_job(session_id="watch-other", show_thinking=True)
            path = "/v1/chat/jobs/" + job["job_id"]
            deadline = time.monotonic() + 2
            while not (gateway.package / "request.json").exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            request = urllib.request.Request(app.base + path + "/events",
                                             headers={"Authorization": "Bearer " + TOKEN})
            try:
                with urllib.request.urlopen(request, timeout=3) as response:
                    dispatching = next_snapshot(response)
                    self.assertEqual(dispatching["phase"], "dispatching")
                    self.assertNotIn("partial_result", dispatching)
                    deadline = time.monotonic() + 3
                    while not (gateway.package / "request.json").exists() and time.monotonic() < deadline:
                        time.sleep(0.02)
                    self.assertEqual(gateway.request["args"]["sessionKey"], "agent:watch-chat:watch-other")
                    (gateway.package / "ack").touch()
                    delivered = next_snapshot(response)
                    self.assertEqual(delivered["phase"], "delivered")
                    self.assertNotIn("partial_result", delivered)
                    (gateway.package / "reasoning").touch()
                    thinking = next_snapshot(response)
                    self.assertEqual(thinking["phase"], "thinking")
                    self.assertNotIn("thinking_preview", thinking)
                    self.assertNotIn("private", json.dumps(thinking))
                    gateway.release()
                    self.assertEqual(next_snapshot(response)["result"], "answer")
            finally:
                for stage in ("ack", "reasoning", "release"):
                    (gateway.package / stage).touch()

    @unittest.skipUnless(shutil.which("node"), "OpenClaw streaming requires Node.js")
    def test_incomplete_or_failed_stream_does_not_publish_a_final_result(self):
        for ending in ("eof", "error", "timeout"):
            with self.subTest(ending=ending), StreamingGateway(ending) as gateway, gateway.bridge() as app:
                _, created = app.create_job()
                job_id = created["job_id"]
                path = "/v1/chat/jobs/" + job_id + "/events"
                request = urllib.request.Request(app.base + path, headers={"Authorization": "Bearer " + TOKEN})
                with urllib.request.urlopen(request, timeout=3) as response:
                    while True:
                        snapshot = next_snapshot(response)
                        if snapshot.get("partial_result"):
                            break
                        self.assertIn(snapshot["status"], {"queued", "running"})
                gateway.release()
                _, failed = app.await_terminal(job_id)
                self.assertEqual(failed["status"], "failed")
                self.assertEqual(failed["error_code"],
                                 "OPENCLAW_TIMEOUT" if ending == "timeout" else "OPENCLAW_UNAVAILABLE")
                self.assertNotIn("result", failed)
                self.assertNotIn("partial_result", failed)
                self.assertNotIn("private upstream error", json.dumps(failed))


class PersistenceTests(unittest.TestCase):
    def test_restart_persists_completed_job(self):
        with tempfile.TemporaryDirectory() as directory:
            store = JobStore(Path(directory))
            job, _ = store.create_or_get_job(
                request_id=REQUEST_ID, conversation_id=CONVERSATION_ID,
                session_id="watch-main", request_text="hello",
            )
            claimed = store.claim_next_job()
            self.assertEqual(claimed["job_id"], job["job_id"])
            store.complete_job(job["job_id"], "persisted")
            restarted = JobStore(Path(directory))
            loaded = restarted.get_job(job["job_id"])
            self.assertEqual(loaded["status"], "completed")
            self.assertEqual(loaded["result_text"], "persisted")

    def test_restart_requeues_running_job(self):
        with tempfile.TemporaryDirectory() as directory:
            store = JobStore(Path(directory))
            job, _ = store.create_or_get_job(
                request_id=REQUEST_ID, conversation_id=CONVERSATION_ID,
                session_id="watch-main", request_text="hello",
            )
            store.claim_next_job()
            restarted = JobStore(Path(directory))
            self.assertEqual(restarted.get_job(job["job_id"])["status"], "queued")

    def test_expired_job_cleanup(self):
        with tempfile.TemporaryDirectory() as directory:
            store = JobStore(Path(directory))
            job, _ = store.create_or_get_job(
                request_id=REQUEST_ID, conversation_id=CONVERSATION_ID,
                session_id="watch-main", request_text="hello",
            )
            store.claim_next_job()
            store.complete_job(job["job_id"], "old")
            with closing(sqlite3.connect(store.database_path)) as connection:
                with connection:
                    connection.execute("UPDATE jobs SET completed_at=?", (time.time() - 100,))
            self.assertEqual(store.cleanup_expired(50), 1)
            self.assertIsNone(store.get_job(job["job_id"]))

    def test_database_permissions_and_indexes(self):
        with tempfile.TemporaryDirectory() as directory:
            store = JobStore(Path(directory))
            self.assertEqual(store.database_path.stat().st_mode & 0o077, 0)
            with closing(sqlite3.connect(store.database_path)) as connection:
                names = {row[0] for row in connection.execute("SELECT name FROM sqlite_master WHERE type='index'")}
                tables = {row[0] for row in connection.execute("SELECT name FROM sqlite_master WHERE type='table'")}
                columns = {row[1] for row in connection.execute("PRAGMA table_info(jobs)")}
            self.assertIn("idx_jobs_request_id", names)
            self.assertIn("idx_jobs_status_created", names)
            self.assertNotIn("devices", tables)
            self.assertNotIn("device_id", columns)
            self.assertNotIn("push_delivery_error", columns)

    def test_active_job_limit(self):
        with tempfile.TemporaryDirectory() as directory:
            store = JobStore(Path(directory), maximum_active_jobs=1)
            store.create_or_get_job(
                request_id=REQUEST_ID, conversation_id=CONVERSATION_ID,
                session_id="watch-main", request_text="one",
            )
            with self.assertRaises(QueueFullError):
                store.create_or_get_job(
                    request_id=str(uuid.uuid4()), conversation_id=CONVERSATION_ID,
                    session_id="watch-main", request_text="two",
                )


class AdapterTests(unittest.TestCase):
    def test_extract_reply_envelopes(self):
        self.assertEqual(server.extract_reply({"reply": "a"}), "a")
        self.assertEqual(server.extract_reply({"result": {"payloads": [{"text": "b"}]}}), "b")
        self.assertEqual(server.extract_reply({"messages": [{"content": "d"}]}), "d")

    def test_config_rejects_short_token(self):
        values = {
            "BRIDGE_TOKEN": "short", "MOCK_MODE": "true", "BRIDGE_PORT": "8787",
            "OPENCLAW_AGENT": "main", "OPENCLAW_TIMEOUT_SECONDS": "90",
        }
        with mock.patch.dict(os.environ, values, clear=True):
            with mock.patch.object(server, "load_dotenv"):
                with self.assertRaises(ValueError):
                    server.Config.from_environment()


if __name__ == "__main__":
    unittest.main(verbosity=2)
