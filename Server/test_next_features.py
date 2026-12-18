import base64
import http.client
import json
import re
import shutil
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from dataclasses import replace
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase, mock, skipUnless
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from test_server import RunningServer, StreamingGateway, TOKEN
from test_direct import event
from providers import ProviderStore, public_addresses, reasoning_parameters


class AttachmentTests(TestCase):
    @skipUnless(shutil.which("node"), "Node.js needed for the Gateway transport")
    def test_gateway_delivery_accepts_empty_final_only_with_binary_file(self):
        with StreamingGateway("empty") as gateway:
            running = gateway.bridge()
            secret = "u" * 40
            running.config = replace(running.config, agent_upload_token=secret)
            with running as bridge:
                _, job = bridge.create_job()
                deadline = time.monotonic() + 3
                while not (gateway.package / "request.json").exists() and time.monotonic() < deadline:
                    time.sleep(0.02)
                args = gateway.request["args"]
                delivery = re.search(r"Watch file delivery ID: ([0-9a-f]{32})", args["message"]).group(1)
                self.assertNotIn(secret, args["message"])
                self.assertIs(args["deliver"], False)
                request = Request(bridge.base + "/v1/agent/files/" + delivery, data=b"%PDF-fixture", headers={
                    "Authorization": "Bearer " + secret,
                    "X-Filename-B64": "Zml4dHVyZS5wZGY=",
                })
                with urlopen(request, timeout=2) as response:
                    self.assertEqual(response.status, 201)
                gateway.release()
                _, result = bridge.await_terminal(job["job_id"])
                self.assertEqual((result["status"], result["result"]), ("completed", ""))
                self.assertEqual(result["attachments"][0]["name"], "fixture.pdf")
                _, no_files = bridge.create_job(str(uuid.uuid4()))
                _, result = bridge.await_terminal(no_files["job_id"])
                self.assertEqual((result["status"], result["error_code"]), ("failed", "OPENCLAW_BAD_RESPONSE"))

    @skipUnless(shutil.which("node"), "Node.js needed for the Gateway transport")
    def test_agent_inventory_live_activity_and_photo_only_reply(self):
        photo = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a9t0AAAAASUVORK5CYII=")
        with StreamingGateway("empty") as gateway:
            running = gateway.bridge()
            secret = "u" * 40
            running.config = replace(running.config, agent_upload_token=secret, openclaw_action_agent="watch-agent")
            with running as bridge:
                self.assertEqual(bridge.request("/v1/agent/extensions", token=None)[0], 401)
                _, inventory = bridge.request("/v1/agent/extensions", timeout=15)
                self.assertTrue(inventory["pluginsComplete"])
                self.assertEqual({row["id"] for row in inventory["rows"] if row["available"]}, {"superpowers", "test-plugin"})
                _, job = bridge.create_job(agent=True, agent_extension="superpowers", persona="direct-only")
                deadline = time.monotonic() + 3
                while time.monotonic() < deadline:
                    _, snapshot = bridge.request("/v1/chat/jobs/" + job["job_id"])
                    if snapshot["activity"]:
                        break
                    time.sleep(0.02)
                self.assertEqual(snapshot["status"], "running")
                self.assertEqual(snapshot["activity"], [{"id": "0", "kind": "tool", "title": "edit", "detail": "fixture.md", "phase": "start"}])
                args = gateway.request["args"]
                self.assertEqual(args["sessionKey"], "agent:watch-agent:watch-main")
                self.assertIn("superpowers", args["message"])
                self.assertNotIn("direct-only", args["message"])
                delivery = re.search(r"Watch file delivery ID: ([0-9a-f]{32})", args["message"]).group(1)
                upload = Request(bridge.base + "/v1/agent/files/" + delivery, data=photo, headers={
                    "Authorization": "Bearer " + secret,
                    "X-Filename-B64": base64.b64encode(b"fixture.png").decode(),
                })
                with urlopen(upload, timeout=2) as response:
                    self.assertEqual(response.status, 201)
                gateway.release()
                _, result = bridge.await_terminal(job["job_id"])
                self.assertEqual((result["status"], result["result"]), ("completed", ""))
                attachment, = result["attachments"]
                self.assertEqual(attachment["name"], "fixture.png")
                download = Request(bridge.base + "/v1/chat/jobs/" + job["job_id"] + "/files/" + attachment["id"],
                                   headers={"Authorization": "Bearer " + TOKEN})
                with urlopen(download, timeout=2) as response:
                    self.assertEqual(response.read(), photo)
                self.assertEqual(result["activity"], snapshot["activity"])

    def test_agent_file_only_roundtrip_and_authorization(self):
        running = RunningServer("http")
        secret = "u" * 40
        running.config = replace(running.config, agent_upload_token=secret)
        entered, finish = threading.Event(), threading.Event()
        delivery = []

        def agent(message, session_id, *, delivery_id=None, **kwargs):
            delivery.append(delivery_id)
            entered.set()
            finish.wait(4)
            return ""

        files = {"声音.mp3": b"ID3\x00\xff", "报告.pdf": b"%PDF-1.7\xff", "sample.exe": b"MZ\x00\xff"}
        with running as bridge, mock.patch.object(bridge.httpd.adapter, "chat", side_effect=agent):
            _, job = bridge.create_job()
            self.assertTrue(entered.wait(2))

            def upload(name, content, token=secret):
                request = Request(bridge.base + "/v1/agent/files/" + delivery[0], data=content, headers={
                    "Authorization": "Bearer " + token,
                    "X-Filename-B64": base64.b64encode(name.encode()).decode(),
                })
                return urlopen(request, timeout=2)

            try:
                with self.assertRaises(HTTPError) as denied:
                    upload("x", b"x", TOKEN)
                self.assertEqual(denied.exception.code, 401)
                denied.exception.close()
                with self.assertRaises(HTTPError) as bad_name:
                    upload("../escape", b"x")
                self.assertEqual(bad_name.exception.code, 400)
                bad_name.exception.close()
                for name, data in files.items():
                    with upload(name, data) as response:
                        self.assertEqual(response.status, 201)
            finally:
                finish.set()
            _, result = bridge.await_terminal(job["job_id"])
            self.assertEqual(result["status"], "completed")
            self.assertEqual(result["result"], "")
            self.assertEqual({a["name"] for a in result["attachments"]}, set(files))
            for item in result["attachments"]:
                path = bridge.base + "/v1/chat/jobs/" + job["job_id"] + "/files/" + item["id"]
                with self.assertRaises(HTTPError) as denied:
                    urlopen(path, timeout=2)
                self.assertEqual(denied.exception.code, 401)
                denied.exception.close()
                with urlopen(Request(path, headers={"Authorization": "Bearer " + TOKEN}), timeout=2) as response:
                    self.assertEqual(response.headers.get_content_type(), "application/octet-stream")
                    self.assertEqual(response.read(), files[item["name"]])
            with self.assertRaises(HTTPError) as closed:
                upload("late.pdf", b"late")
            self.assertEqual(closed.exception.code, 404)
            closed.exception.close()
            bridge.httpd.store.cleanup_expired(-1)
            self.assertEqual(bridge.httpd.store.list_files(job["job_id"]), [])


class ProviderTests(TestCase):
    def test_admin_crud_discovery_and_real_streamed_route(self):
        sent = []

        class Upstream(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_GET(self):
                self.send_response(200)
                self.end_headers()
                if self.path == "/models":
                    rows = [{"id": "deepseek-flash", "name": "Flash", "input_modalities": ["text", "image"],
                             "effort": {"supported_levels": ["low", "high"]}}]
                else:
                    rows = [{"id": "shared", "supported_reasoning_efforts": ["high", "future-level", "invalid value"]}, {"id": "simple"}]
                self.wfile.write(json.dumps({"data": rows}).encode())

            def do_POST(self):
                sent.append((self.headers["Authorization"], json.loads(self.rfile.read(int(self.headers["Content-Length"])))))
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.end_headers()
                self.wfile.write(event({"content": "ok"}, "stop") + b"data: [DONE]\n\n")

        upstream = ThreadingHTTPServer(("127.0.0.1", 0), Upstream)
        thread = threading.Thread(target=upstream.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(thread.join, 2)
        self.addCleanup(upstream.server_close)
        self.addCleanup(upstream.shutdown)

        def loopback(*args, **kwargs):
            return http.client.HTTPConnection("127.0.0.1", upstream.server_port, **kwargs)

        running = RunningServer()
        admin = "a" * 40
        running.config = replace(running.config, provider_admin_token=admin)
        with running as bridge, mock.patch("providers.PublicHTTPSConnection", loopback), \
                mock.patch("server.PublicHTTPSConnection", loopback):
            def operation(suffix="", body=None):
                request = Request(bridge.base + "/v1/providers" + suffix,
                                  data=json.dumps(body).encode() if body is not None else None,
                                  headers={"Authorization": "Bearer " + TOKEN, "X-Provider-Admin": admin})
                with urlopen(request, timeout=3) as response:
                    return json.load(response)

            self.assertEqual(bridge.request("/v1/providers")[0], 403)
            settings = {"name": "Provider", "url": "https://provider.example/v1", "api_key": "synthetic-value"}
            discovered = operation("/discover", settings)["models"]
            self.assertEqual({model["id"]: model["efforts"] for model in discovered}, {"shared": ["high", "future-level"], "simple": []})
            deepseek, = operation("/discover", {**settings, "url": "https://api.deepseek.com", "protocol": "deepseek"})["models"]
            self.assertEqual(deepseek, {"id": "deepseek-flash", "name": "Flash",
                                        "vision": True, "efforts": ["off", "low", "high"]})
            saved = operation(body={**settings, "models": [discovered[0]]})["provider"]
            operation(body={**settings, "name": "Other", "api_key": "alternate-value", "models": [discovered[0]]})
            self.assertNotIn("synthetic-value", str(operation()))
            health = bridge.request("/health")[1]
            self.assertNotIn("synthetic-value", str(health))
            one, two = [model["id"] for model in health["managed_models"]]
            status, bad = bridge.create_job(model=one, thinking_level="max")
            self.assertEqual((status, bad["error_code"]), (400, "DIRECT_REASONING_UNSUPPORTED"))
            for route, options in ((one, {"thinking_level": "high"}), (two, {})):
                _, job = bridge.create_job(str(uuid.uuid4()), model=route, **options)
                self.assertEqual(bridge.await_terminal(job["job_id"])[1]["result"], "ok")
            self.assertEqual([key for key, _ in sent], ["Bearer synthetic-value", "Bearer alternate-value"])
            self.assertEqual(sent[0][1]["model"], "shared")
            self.assertEqual(sent[0][1]["reasoning_effort"], "high")
            self.assertNotIn("reasoning_effort", sent[1][1])
            self.assertEqual(len(sent[1][1]["messages"]), 2, "A different provider must not receive old history")
            self.assertTrue(operation("/delete", {"id": saved["id"]})["success"])

    def test_persistent_namespaced_model_and_write_only_key(self):
        with TemporaryDirectory() as folder:
            path = Path(folder)
            store = ProviderStore(path)
            body = {"name": "One", "url": "https://one.example/v1", "api_key": "synthetic",
                    "protocol": "compatible", "models": [{"id": "shared", "efforts": ["high"]}]}
            one = store.save(body)
            two = store.save({**body, "name": "Two", "url": "https://two.example/v1"})
            store = ProviderStore(path)
            first, second = store.catalog()
            self.assertNotEqual(first["id"], second["id"])
            self.assertEqual(store.resolve(first["id"])[1]["id"], "shared")
            self.assertNotIn("synthetic", str(store.list()))
            self.assertEqual((path / "providers.json").stat().st_mode & 0o777, 0o600)
            changed = store.save({**one, "name": "New"})
            self.assertEqual(changed["id"], one["id"])
            self.assertEqual(store.resolve(first["id"])[0]["api_key"], "synthetic")
            store.delete(two["id"])
            self.assertEqual(len(store.catalog()), 1)

    def test_reasoning_fields_and_private_dns(self):
        self.assertEqual(reasoning_parameters("compatible", "default"), {})
        self.assertEqual(reasoning_parameters("compatible", "high"), {"reasoning_effort": "high"})
        self.assertEqual(reasoning_parameters("deepseek", "off"), {"thinking": {"type": "disabled"}})
        self.assertEqual(reasoning_parameters("deepseek", "max"),
                         {"thinking": {"type": "enabled"}, "reasoning_effort": "max"})
        with mock.patch("socket.getaddrinfo", return_value=[(2, 1, 6, "", ("127.0.0.1", 443))]):
            with self.assertRaises(ValueError):
                public_addresses("provider.example", 443)
