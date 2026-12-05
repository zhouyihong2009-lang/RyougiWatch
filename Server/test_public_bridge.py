"""Public Bridge contracts with local fixtures only."""

import http.client
import json
import os
import threading
import unittest
from contextlib import closing
from dataclasses import replace
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock

import server
from test_server import RunningServer, StreamingGateway, TOKEN, config, next_snapshot


ATTACHMENT = '请阅读这份文本附件。\n附件（UTF-8，JSON 格式）\n' + json.dumps(
    {"content": "α\n  beta\n```\n", "filename": "说明.txt"},
    ensure_ascii=False, separators=(",", ":"), sort_keys=True,
)
FENCED_REPLY = "附件如下\n\n````file:说明.txt\nα\n  beta\n```\n````\n"


class PublicBridgeTests(unittest.TestCase):
    def test_example_starts_in_mock_without_configuring_a_provider(self):
        env_file = Path(__file__).with_name("config.example.env")
        with mock.patch.dict(os.environ, {}, clear=True):
            original = server.load_dotenv

            def load_example(_):
                original(env_file)
                os.environ["BRIDGE_TOKEN"] = TOKEN

            with mock.patch.object(server, "load_dotenv", load_example):
                settings = server.Config.from_environment()
                self.assertEqual(settings.mode, "mock")
                self.assertEqual(settings.host, "127.0.0.1")
                self.assertIsNone(settings.make_direct_relay())
                self.assertEqual(settings.deepseek_api_key, "")

    def test_cli_must_migrate_to_a_chat_transport(self):
        with mock.patch.dict(os.environ, {
            "BRIDGE_TOKEN": TOKEN, "MOCK_MODE": "false", "OPENCLAW_MODE": "cli",
        }, clear=True), mock.patch.object(server, "load_dotenv"):
            with self.assertRaisesRegex(ValueError, "CLI mode has been removed"):
                server.Config.from_environment()

    def test_gateway_requires_an_explicit_chat_only_agent(self):
        with mock.patch.dict(os.environ, {
            "BRIDGE_TOKEN": TOKEN, "MOCK_MODE": "false", "OPENCLAW_MODE": "openclaw-gateway",
            "OPENCLAW_GATEWAY_TOKEN": TOKEN,
        }, clear=True), mock.patch.object(server, "load_dotenv"):
            with self.assertRaisesRegex(ValueError, "OPENCLAW_CHAT_ONLY"):
                server.Config.from_environment()

    def test_pairing_uses_public_health_and_authenticated_capabilities(self):
        with RunningServer() as app:
            self.assertEqual(app.request("/health", token=None)[0], 200)
            self.assertEqual(app.request("/v1/capabilities", token="wrong")[0], 401)
            self.assertEqual(app.request("/v1/diagnostics", token=None)[0], 401)
            status, details = app.request("/v1/capabilities")
            self.assertEqual(status, 200)
            self.assertIn("async_chat_jobs", details["capabilities"])
            self.assertEqual(app.request("/v1/diagnostics")[1]["components"]["bridge"], "ok")

    def test_gateway_preserves_attachment_request_and_streamed_reply(self):
        with StreamingGateway("attachment") as gateway, gateway.bridge() as app:
            status, job = app.create_job(message=ATTACHMENT)
            self.assertEqual(status, 202)
            connection = http.client.HTTPConnection("127.0.0.1", app.httpd.server_port, timeout=4)
            with closing(connection):
                connection.request("GET", "/v1/chat/jobs/" + job["job_id"] + "/events",
                                   headers={"Authorization": "Bearer " + TOKEN})
                with connection.getresponse() as response:
                    snapshot = next_snapshot(response)
                    while not snapshot.get("partial_result"):
                        snapshot = next_snapshot(response)
                    self.assertEqual(snapshot["partial_result"], "第一段\n")
                    self.assertEqual(gateway.request["args"]["message"], ATTACHMENT)
                    self.assertEqual(gateway.request["method"], "chat.send")
                    self.assertFalse(gateway.request["args"]["deliver"])
                    gateway.release()
                    terminal = next_snapshot(response)
                    self.assertEqual(terminal["result"], FENCED_REPLY)
            self.assertEqual(app.request("/v1/chat/jobs/" + job["job_id"])[1]["result"], FENCED_REPLY)

    def test_gateway_helper_does_not_inherit_unrelated_environment(self):
        with mock.patch.dict(os.environ, {"BRIDGE_TEST_ENV_SENTINEL": "fixture"}):
            with StreamingGateway("attachment") as gateway, gateway.bridge() as app:
                gateway.release()
                status, reply = app.request("/chat", {"message": "Test"})
                self.assertEqual((status, reply["reply"]), (200, FENCED_REPLY))

    def test_gateway_legacy_chat_uses_the_same_chat_rpc(self):
        with StreamingGateway("attachment") as gateway, gateway.bridge() as app:
            gateway.release()
            status, reply = app.request("/chat", {"message": ATTACHMENT})
            self.assertEqual(status, 200)
            self.assertEqual(reply["reply"], FENCED_REPLY)
            self.assertEqual(gateway.request["args"]["message"], ATTACHMENT)

    def test_gateway_rejects_operator_directives_before_dispatch(self):
        with StreamingGateway() as gateway, gateway.bridge() as app:
            for body in ({"message": " /example"}, {"message": "!example"}):
                self.assertEqual(app.request("/chat", body)[1]["error_code"], "CHAT_COMMAND_UNSUPPORTED")
                self.assertEqual(app.create_job(**body)[1]["error_code"], "CHAT_COMMAND_UNSUPPORTED")
            self.assertFalse((gateway.package / "request.json").exists())

    def test_mock_reports_when_photo_transport_is_unavailable(self):
        with RunningServer() as app:
            self.assertNotIn("image_attachments", app.request("/health")[1]["capabilities"])
            status, details = app.create_job(photo="/9j/2Q==")
            self.assertEqual((status, details["error_code"]), (400, "PHOTO_UNSUPPORTED"))

    def test_maximum_escaped_watch_attachment_fits_legacy_and_job_requests(self):
        content = '\\' * 4096
        message = "A" * 512 + "\n附件（UTF-8，JSON 格式）\n" + json.dumps(
            {"content": content, "filename": "example.txt"}, separators=(",", ":"),
        )
        with RunningServer() as app:
            status, reply = app.request("/chat", {"message": message})
            self.assertEqual(status, 200)
            self.assertIn(message, reply["reply"])
            status, job = app.create_job(message=message)
            self.assertEqual(status, 202)
            self.assertIn(message, app.await_terminal(job["job_id"])[1]["result"])


class HttpOpenClawTests(unittest.TestCase):
    def setUp(self):
        self.requests = []
        self.status = 200
        fixture = self

        class Upstream(BaseHTTPRequestHandler):
            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                fixture.requests.append((self.path, self.headers["Authorization"], json.loads(body)))
                self.send_response(fixture.status)
                if fixture.status == 307:
                    self.send_header("Location", "/elsewhere")
                self.end_headers()
                self.wfile.write(json.dumps({"reply": FENCED_REPLY}).encode())

            def log_message(self, *_):
                pass

        self.upstream = ThreadingHTTPServer(("127.0.0.1", 0), Upstream)
        thread = threading.Thread(target=self.upstream.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(thread.join, 2)
        self.addCleanup(self.upstream.server_close)
        self.addCleanup(self.upstream.shutdown)
        self.app = RunningServer("http")
        self.addCleanup(self.app.temp.cleanup)
        self.app.config = replace(
            self.app.config,
            upstream_url=f"http://127.0.0.1:{self.upstream.server_port}/chat",
            upstream_token="test-upstream-token",
        )

    def test_http_transport_preserves_text_attachments_in_both_routes(self):
        with self.app as app:
            status, reply = app.request("/chat", {"message": ATTACHMENT, "tools": [{"type": "demo"}]})
            self.assertEqual((status, reply["reply"]), (200, FENCED_REPLY))
            _, job = app.create_job(message=ATTACHMENT)
            self.assertEqual(app.await_terminal(job["job_id"])[1]["result"], FENCED_REPLY)
        self.assertEqual(self.requests, [
            ("/chat", "Bearer test-upstream-token", {"message": ATTACHMENT, "session_id": "watch-main"})
        ] * 2)

    def test_http_rejects_redirect_without_making_a_second_request(self):
        self.status = 307
        with self.app as app:
            self.assertEqual(app.request("/chat", {"message": ATTACHMENT})[0], 502)
        self.assertEqual(len(self.requests), 1)
