import http.client
import json
import sqlite3
import tempfile
import threading
import unittest
import urllib.request
from urllib.parse import urlsplit
import uuid
from contextlib import closing
from dataclasses import replace
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock

from job_store import JobStore
from test_public_bridge import ATTACHMENT, FENCED_REPLY
from test_server import CONVERSATION_ID, REQUEST_ID, RunningServer, TOKEN, config, next_snapshot


def event(delta, finish=None):
    payload = {"choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
    return b"data: " + json.dumps(payload).encode() + b"\n\n"


class DirectRelayTests(unittest.TestCase):
    def setUp(self):
        self.requests = []
        self.release = threading.Event()
        self.script = self.finish
        self.model_rows = []
        self.model_status = 200
        test = self

        class Upstream(BaseHTTPRequestHandler):
            def do_GET(self):
                if self.path != "/v1/models" or self.headers["Authorization"] != "Bearer provider-secret":
                    self.send_error(403)
                    return
                self.send_response(test.model_status)
                self.end_headers()
                self.wfile.write(json.dumps({"data": test.model_rows}).encode())

            def do_POST(self):
                data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                test.requests.append((self.path, self.headers["Authorization"], data))
                try:
                    test.script(self)
                except (BrokenPipeError, ConnectionResetError):
                    pass

            def log_message(self, *args):
                pass

        self.upstream = ThreadingHTTPServer(("127.0.0.1", 0), Upstream)
        thread = threading.Thread(target=self.upstream.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(thread.join, 2)
        self.addCleanup(self.upstream.server_close)
        self.addCleanup(self.upstream.shutdown)
        self.addCleanup(self.release.set)
        # Use real HTTP framing on loopback. Production uses certificate-verified HTTPS.
        def loopback_connection(host, port, **kwargs):
            if (host, port) != ("127.0.0.1", self.upstream.server_port):
                raise AssertionError("Tests may only use the simulated Chat Completions endpoint")
            return http.client.HTTPConnection(host, port, **kwargs)

        factory = mock.patch("http.client.HTTPSConnection", loopback_connection)
        factory.start()
        self.addCleanup(factory.stop)

    def app(self, timeout=5):
        app = RunningServer()
        self.addCleanup(app.temp.cleanup)
        prompt = Path(app.temp.name) / "prompt.txt"
        prompt.write_text("You are the server-only assistant.\n", encoding="utf-8")
        app.config = replace(
            app.config, direct_url=f"https://127.0.0.1:{self.upstream.server_port}/v1/chat/completions",
            direct_api_key="provider-secret", direct_models=("vendor/fast", "vendor/other"),
            direct_prompt_file=str(prompt), direct_timeout_seconds=timeout,
        )
        return app

    def test_live_catalog_routes_new_model_and_drops_removed_model(self):
        self.model_rows = [{"id": "vendor/new", "supports_vision": True,
                            "supported_reasoning_efforts": ["high"]}]
        with self.app() as app:
            status, data = app.request("/v1/models/refresh", {})
            self.assertEqual(status, 200)
            self.assertEqual(data["direct_models"], ["vendor/new"])
            self.assertEqual(data["image_models"], ["vendor/new"])
            self.assertEqual(app.request("/health")[1]["direct_models"], ["vendor/new"])
            self.assertEqual(app.create_job(model="vendor/fast")[1]["error_code"], "DIRECT_MODEL_UNAVAILABLE")
            _, job = app.create_job(str(uuid.uuid4()), model="vendor/new", thinking_level="high")
            self.assertEqual(app.await_terminal(job["job_id"])[1]["result"], "answer")
            self.assertEqual(self.requests[-1][2]["model"], "vendor/new")
            self.assertEqual(self.requests[-1][2]["reasoning_effort"], "high")

    def test_persona_manual_reasoning_web_search_and_regenerate_use_selected_route(self):
        app = self.app()
        app.config = replace(app.config, search_api_key="search-test-key")
        sources = [{"title": "Fixture", "url": "https://example.org", "snippet": "Recent result"}]
        with app, mock.patch("server.search", return_value=sources) as search:
            def complete(**kwargs):
                status, job = app.create_job(str(uuid.uuid4()), **kwargs)
                self.assertEqual(status, 202)
                self.assertEqual(app.await_terminal(job["job_id"])[1]["status"], "completed")
                return job["job_id"]

            complete(model="vendor/fast", message="Prior context")
            original = complete(model="vendor/fast", message="Question")
            complete(model="vendor/fast", message="Later context")
            complete(model="vendor/other", message="Question", persona="Answer briefly",
                     thinking_level="xhigh", web_search=True, regenerate_job_id=original)
            body = self.requests[-1][2]
            self.assertEqual(body["model"], "vendor/other")
            self.assertEqual(body["reasoning_effort"], "xhigh")
            self.assertIn("Answer briefly", body["messages"][0]["content"])
            self.assertIn("https://example.org", body["messages"][1]["content"])
            self.assertEqual([message["content"] for message in body["messages"][2:]],
                             ["Prior context", "answer", "Question"])
            search.assert_called_once_with("Question", "search-test-key")

    def test_failed_refresh_keeps_last_list_and_successful_empty_list_removes_it(self):
        with self.app() as app, mock.patch("server.MODEL_REFRESH_INTERVAL", 0, create=True):
            self.model_rows = [{"id": "vendor/new"}]
            self.assertEqual(app.request("/v1/models/refresh", {})[1].get("direct_models"), ["vendor/new"])
            self.model_status = 403
            _, failed = app.request("/v1/models/refresh", {})
            self.assertEqual(failed["direct_models"], ["vendor/new"])
            self.assertEqual(failed["model_catalog_failures"], ["Direct"])
            self.model_status, self.model_rows = 200, []
            self.assertEqual(app.request("/v1/models/refresh", {})[1]["direct_models"], [])

    @staticmethod
    def headers(handler, status=200):
        handler.send_response(status)
        handler.send_header("Content-Type", "text/event-stream; charset=utf-8")
        handler.end_headers()

    def finish(self, handler):
        self.headers(handler)
        handler.wfile.write(event({"content": "answer"}) + event({}, "stop") + b"data: [DONE]\n\n")

    def test_deepseek_photo_routes_separately_and_uses_shared_persona(self):
        app = self.app()
        app.config = replace(app.config, deepseek_api_key="deepseek-test-secret")
        endpoint = urlsplit(app.config.direct_url)
        with mock.patch("direct_relay.direct_endpoint", return_value=endpoint):
            with app:
                health = app.request("/health")[1]
                self.assertEqual(health["image_models"], ["deepseek-flash"])
                photo = "/9j/2Q=="
                self.assertEqual(app.create_job(model="deepseek-v4-pro", photo=photo)[1]["error_code"],
                                 "PHOTO_MODEL_UNSUPPORTED")
                _, job = app.create_job(photo=photo)
                self.assertEqual(app.await_terminal(job["job_id"])[1]["result"], "answer")
                _, auth, body = self.requests[-1]
                self.assertEqual(auth, "Bearer deepseek-test-secret")
                self.assertEqual(body["model"], "deepseek-flash")
                self.assertEqual(body["messages"][0]["content"], "You are the server-only assistant.")
                self.assertEqual(body["messages"][-1]["content"][1]["image_url"]["url"],
                                 "data:image/jpeg;base64," + photo)

    def test_model_selection_and_original_options_are_durable(self):
        with self.app() as app:
            health = app.request("/health")[1]
            self.assertEqual(health["direct_models"], ["vendor/fast", "vendor/other"])
            self.assertNotIn("provider-secret", json.dumps(health))
            self.assertEqual(app.create_job(model="other")[1]["error_code"], "DIRECT_MODEL_UNAVAILABLE")
            self.assertEqual(app.create_job(model=[])[1]["error_code"], "INVALID_MODEL")
            self.assertEqual(app.create_job(show_thinking="true")[1]["error_code"], "INVALID_SHOW_THINKING")
            status, job = app.create_job(model="vendor/fast", show_thinking=True)
            self.assertEqual((status, job["phase"]), (202, "queued"))
            _, completed = app.await_terminal(job["job_id"])
            self.assertEqual(completed["result"], "answer")
            _, duplicate = app.create_job(model="vendor/other", show_thinking=False)
            self.assertEqual(duplicate["job_id"], job["job_id"])
            self.assertEqual(app.httpd.store.get_job(job["job_id"])["show_thinking"], 1)
            self.assertEqual(self.requests, [("/v1/chat/completions", "Bearer provider-secret", {
                "model": "vendor/fast", "stream": True, "messages": [
                    {"role": "system", "content": "You are the server-only assistant."},
                    {"role": "user", "content": "你好"},
                ],
            })])
            _, legacy = app.create_job(str(uuid.uuid4()), model=None)
            self.assertIn("测试回复", app.await_terminal(legacy["job_id"])[1]["result"])

    def test_health_lists_each_canonical_model_id_once(self):
        app = self.app()
        app.config = replace(app.config, direct_models=("vendor/fast", "deepseek-flash"),
                             deepseek_api_key="test-key")
        with app:
            self.assertEqual(app.request("/health")[1]["direct_models"],
                             ["vendor/fast", "deepseek-flash", "deepseek-v4-pro"])

    def test_configured_direct_vision_model_uses_original_provider_and_id(self):
        app = self.app()
        app.config = replace(app.config, direct_image_models=("vendor/fast",))
        with app:
            self.assertEqual(app.request("/health")[1]["image_models"], ["vendor/fast"])
            status, job = app.create_job(model="vendor/fast", photo="/9j/2Q==")
            self.assertEqual(status, 202)
            self.assertEqual(app.await_terminal(job["job_id"])[1]["result"], "answer")
            _, authorization, body = self.requests[-1]
            self.assertEqual(authorization, "Bearer provider-secret")
            self.assertEqual(body["model"], "vendor/fast")
            self.assertEqual(body["messages"][-1]["content"][1]["type"], "image_url")
            self.assertEqual(len(self.requests), 1)

    def test_text_attachment_roundtrip(self):
        def reply(handler):
            self.headers(handler)
            handler.wfile.write(event({"content": FENCED_REPLY[:12]}))
            handler.wfile.write(event({"content": FENCED_REPLY[12:]}, "stop") + b"data: [DONE]\n\n")

        self.script = reply
        with self.app() as app:
            status, job = app.create_job(model="vendor/fast", message=ATTACHMENT, tools=[{"type": "demo"}])
            self.assertEqual(status, 202)
            self.assertEqual(app.await_terminal(job["job_id"])[1]["result"], FENCED_REPLY)
            self.assertEqual(self.requests[0][2]["messages"][-1], {"role": "user", "content": ATTACHMENT})
            self.assertNotIn("tools", self.requests[0][2])

    def test_sse_phases_expose_only_opted_in_public_summaries(self):
        proceed = threading.Event()
        reasoning_sent = threading.Event()
        body_received = threading.Event()

        def script(handler):
            body_received.set()
            self.release.wait(3)
            self.headers(handler)
            proceed.wait(3)
            handler.wfile.write(event({"reasoning_content": "provider private raw",
                                      "reasoning_summary": "Checking sources"}))
            reasoning_sent.set()
            finish.wait(3)
            handler.wfile.write(event({"content": "ok"}, "stop") + b"data: [DONE]\n\n")

        self.script = script
        finish = threading.Event()
        with self.app() as app:
            for show in (True, False):
                self.release.clear()
                proceed.clear()
                reasoning_sent.clear()
                body_received.clear()
                finish.clear()
                try:
                    _, job = app.create_job(str(uuid.uuid4()), model="vendor/fast", show_thinking=show)
                    self.assertTrue(body_received.wait(2))
                    path = "/v1/chat/jobs/" + job["job_id"]
                    request = urllib.request.Request(app.base + path + "/events",
                                                     headers={"Authorization": "Bearer " + TOKEN})
                    with urllib.request.urlopen(request, timeout=3) as response:
                        self.assertEqual(next_snapshot(response)["phase"], "dispatching")
                        self.release.set()
                        self.assertEqual(next_snapshot(response)["phase"], "delivered")
                        proceed.set()
                        self.assertTrue(reasoning_sent.wait(2))
                        thinking = next_snapshot(response)
                        self.assertEqual(thinking["phase"], "thinking")
                        self.assertEqual(thinking.get("thinking_preview"), "Checking sources" if show else None)
                        self.assertNotIn("provider private raw", json.dumps(thinking))
                        finish.set()
                        while (snapshot := next_snapshot(response))["status"] != "completed":
                            pass
                        self.assertEqual((snapshot["phase"], snapshot["result"]), ("replying", "ok"))
                finally:
                    self.release.set()
                    proceed.set()
                    finish.set()

    def test_failures_use_stable_codes_and_exclude_upstream_details(self):
        with self.app(timeout=1) as app:
            cases = [(302, b"", "DIRECT_REDIRECT_BLOCKED"), (401, b"", "DIRECT_AUTH_FAILED"),
                     (429, b"", "DIRECT_RATE_LIMITED"), (503, b"", "DIRECT_UPSTREAM_UNAVAILABLE"),
                     (400, b"", "DIRECT_UPSTREAM_REJECTED"),
                     (200, b"data: {garbage}\n\n", "DIRECT_INVALID_RESPONSE"),
                     (200, event({"content": "truncated"}), "DIRECT_INVALID_RESPONSE"),
                     (200, b"data: [DONE]\n\n", "DIRECT_EMPTY_REPLY")]
            for status, stream, code in cases:
                with self.subTest(code=code):
                    def script(handler):
                        handler.send_response(status)
                        handler.send_header("Content-Type", "text/event-stream")
                        handler.send_header("Location", "/credential-destination")
                        handler.end_headers()
                        handler.wfile.write(stream)
                    self.script = script
                    _, job = app.create_job(str(uuid.uuid4()), model="vendor/fast")
                    failed = app.await_terminal(job["job_id"])[1]
                    self.assertEqual(failed["error_code"], code)
                    self.assertNotIn("partial_result", failed)
            self.assertTrue(all(path == "/v1/chat/completions" for path, _, _ in self.requests))

            def trickle(handler):
                self.headers(handler)
                while not self.release.wait(0.12):
                    handler.wfile.write(b": heartbeat\n\n")

            self.script = trickle
            _, job = app.create_job(str(uuid.uuid4()), model="vendor/fast")
            self.assertEqual(app.await_terminal(job["job_id"])[1]["error_code"], "DIRECT_TIMEOUT")

    def test_direct_history_uses_only_successful_pairs_and_serializes_conversation(self):
        first_started = threading.Event()

        def script(handler):
            if len(self.requests) == 1:
                first_started.set()
                self.release.wait(3)
            self.finish(handler)

        self.script = script
        with self.app() as app:
            try:
                _, first = app.create_job(model="vendor/fast", message="first")
                self.assertTrue(first_started.wait(2))
                _, second = app.create_job(str(uuid.uuid4()), model="vendor/other", message="second")
                _, other = app.create_job(str(uuid.uuid4()), model="vendor/fast",
                                          conversation_id=str(uuid.uuid4()), message="other")
                self.assertEqual(app.await_terminal(other["job_id"])[1]["status"], "completed")
                self.assertEqual(app.request("/v1/chat/jobs/" + second["job_id"])[1]["phase"], "queued")
                self.release.set()
                self.assertEqual(app.await_terminal(first["job_id"])[1]["status"], "completed")
                self.assertEqual(app.await_terminal(second["job_id"])[1]["status"], "completed")
                self.assertEqual(self.requests[1][2]["messages"][1:], [{"role": "user", "content": "other"}])
                self.assertEqual(self.requests[2][2]["messages"][1:], [
                    {"role": "user", "content": "first"}, {"role": "assistant", "content": "answer"},
                    {"role": "user", "content": "second"},
                ])
            finally:
                self.release.set()


class DirectPersistenceTests(unittest.TestCase):
    def test_setup_requires_https_and_a_readable_prompt(self):
        with tempfile.TemporaryDirectory() as directory:
            prompt = Path(directory) / "system.txt"
            prompt.write_text("System prompt", encoding="utf-8")
            settings = replace(config(data_dir=directory), direct_api_key="test-key",
                               direct_models=("vendor/fast",), direct_prompt_file=str(prompt))
            for url in ("http://example.test/v1/chat/completions",
                        "https://user:pass@example.test/v1/chat/completions",
                        "https://example.test/v1/chat/completions?key=secret"):
                with self.subTest(url=url), self.assertRaisesRegex(ValueError, "DIRECT_URL"):
                    replace(settings, direct_url=url).make_direct_relay()
            https = replace(settings, direct_url="https://example.test/v1/chat/completions")
            self.assertEqual(https.make_direct_relay().prompt, "System prompt")
            prompt.write_bytes(b"\xff")
            with self.assertRaisesRegex(ValueError, "DIRECT_PROMPT_FILE"):
                https.make_direct_relay()

    def test_history_caps_pairs_and_bytes_and_skips_failed_or_openclaw_jobs(self):
        with tempfile.TemporaryDirectory() as directory:
            store = JobStore(Path(directory))
            for number in range(10):
                job, _ = store.create_or_get_job(request_id=str(uuid.uuid4()), conversation_id=CONVERSATION_ID,
                                                session_id="watch-main", request_text=str(number), model="fast")
                store.claim_next_job()
                store.complete_job(job["job_id"], f"answer {number}")
            self.assertEqual([user for user, _ in store.direct_history(CONVERSATION_ID)],
                             ["2", "3", "4", "5", "6", "7", "8", "9"])
            for user, model, failed in (("wide", "fast", False), ("failed", "fast", True),
                                        ("openclaw", None, False)):
                job, _ = store.create_or_get_job(request_id=str(uuid.uuid4()), conversation_id=CONVERSATION_ID,
                                                session_id="watch-main", request_text=user, model=model)
                store.claim_next_job()
                if failed:
                    store.update_partial_result(job["job_id"], "temporary")
                    store.fail_job(job["job_id"], "DIRECT_UPSTREAM_UNAVAILABLE")
                else:
                    store.complete_job(job["job_id"], "好" * 10_920)
            self.assertEqual(store.direct_history(CONVERSATION_ID), [("wide", "好" * 10_920)])

    def test_legacy_schema_migration_and_direct_retry_preserve_original_options(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)
            with closing(sqlite3.connect(path / "jobs.sqlite3")) as connection, connection:
                connection.execute("""
                    CREATE TABLE jobs (
                        job_id TEXT PRIMARY KEY, request_id TEXT NOT NULL UNIQUE,
                        conversation_id TEXT NOT NULL, session_id TEXT NOT NULL,
                        status TEXT NOT NULL, request_text TEXT NOT NULL,
                        result_text TEXT, error_code TEXT, created_at REAL NOT NULL,
                        started_at REAL, completed_at REAL
                    )
                """)
                connection.execute("INSERT INTO jobs VALUES (?,?,?,?,?,?,?,?,?,?,?)", (
                    "legacy", "legacy-request", CONVERSATION_ID, "watch-main", "completed",
                    "old", "old reply", None, 1, 2, 3,
                ))
            store = JobStore(path)
            legacy = store.get_job("legacy")
            self.assertEqual((legacy["result_text"], legacy["model"], legacy["show_thinking"]),
                             ("old reply", None, 0))
            options = dict(request_id=REQUEST_ID, conversation_id=CONVERSATION_ID,
                           session_id="watch-main", request_text="hello")
            job, _ = store.create_or_get_job(**options, model="vendor/fast", show_thinking=True)
            job_id = job["job_id"]
            store.claim_next_job()
            store.update_phase(job_id, "thinking", "Visible summary")
            recovered = JobStore(path)
            job = recovered.claim_next_job()
            self.assertEqual((job["model"], job["show_thinking"], job["thinking_preview"]),
                             ("vendor/fast", 1, None))
            recovered.fail_job(job_id, "DIRECT_TIMEOUT")
            retried, created = recovered.create_or_get_job(**options, model="vendor/other")
            self.assertFalse(created)
            self.assertEqual((retried["job_id"], retried["model"], retried["show_thinking"], retried["phase"]),
                             (job_id, "vendor/fast", 1, "queued"))


if __name__ == "__main__":
    unittest.main()
