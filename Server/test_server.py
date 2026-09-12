import json
import os
import threading
import unittest
import urllib.error
import urllib.request
import subprocess
from unittest import mock

import server


TOKEN = "t" * 40


def config(mode="mock"):
    return server.Config(
        host="127.0.0.1",
        port=0,
        bridge_token=TOKEN,
        mode=mode,
        openclaw_command="openclaw",
        openclaw_agent="main",
        openclaw_timeout_seconds=10,
        upstream_url="",
        upstream_token="",
    )


class RunningServer:
    def __enter__(self):
        self.httpd = server.make_server(config())
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()
        self.base = "http://127.0.0.1:%d" % self.httpd.server_address[1]
        return self

    def __exit__(self, *_):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.thread.join(timeout=2)

    def request(self, path, body=None, token=TOKEN):
        data = json.dumps(body).encode("utf-8") if body is not None else None
        headers = {"Content-Type": "application/json"}
        if token is not None:
            headers["Authorization"] = "Bearer " + token
        req = urllib.request.Request(self.base + path, data=data, headers=headers, method="POST" if data else "GET")
        try:
            with urllib.request.urlopen(req, timeout=2) as response:
                return response.status, json.loads(response.read())
        except urllib.error.HTTPError as exc:
            return exc.code, json.loads(exc.read())


class BridgeTests(unittest.TestCase):
    def test_health(self):
        with RunningServer() as app:
            status, payload = app.request("/health")
            self.assertEqual(status, 200)
            self.assertTrue(payload["success"])
            self.assertEqual(payload["mode"], "mock")

    def test_mock_chat_and_unicode(self):
        with RunningServer() as app:
            status, payload = app.request(
                "/chat",
                {
                    "message": "你好",
                    "session_id": "watch-main",
                    "request_id": "d2719b27-f22e-4e25-a17a-29bc4720040f",
                },
            )
            self.assertEqual(status, 200)
            self.assertTrue(payload["success"])
            self.assertIn("完整看到", payload["reply"])

    def test_rejects_bad_token(self):
        with RunningServer() as app:
            status, payload = app.request("/chat", {"message": "你好"}, token="wrong")
            self.assertEqual(status, 401)
            self.assertFalse(payload["success"])

    def test_rejects_empty_message_and_bad_session(self):
        with RunningServer() as app:
            status, _ = app.request("/chat", {"message": "  "})
            self.assertEqual(status, 400)
            status, _ = app.request("/chat", {"message": "ok", "session_id": "bad session!"})
            self.assertEqual(status, 400)

    def test_extract_reply_envelopes(self):
        self.assertEqual(server.extract_reply({"reply": "a"}), "a")
        self.assertEqual(server.extract_reply({"result": {"payloads": [{"text": "b"}]}}), "b")
        self.assertEqual(server.extract_reply({"final": "done", "payloads": [{"text": "b"}]}), "done")
        self.assertEqual(server.extract_reply({"result": {"content": "c"}}), "c")
        self.assertEqual(server.extract_reply({"messages": [{"content": "d"}]}), "d")

    @mock.patch("server.subprocess.run")
    def test_cli_uses_fixed_agent_session(self, run):
        run.return_value = mock.Mock(returncode=0, stdout='{"reply":"ok"}', stderr="")
        adapter = server.OpenClawAdapter(config("cli"))
        self.assertEqual(adapter.chat("hello", "watch-main"), "ok")
        args = run.call_args.args[0]
        self.assertIn("agent:main:watch-main", args)
        self.assertNotIn("--deliver", args)
        self.assertFalse(run.call_args.kwargs["shell"])

    @mock.patch("server.subprocess.run")
    def test_cli_failure_is_contained(self, run):
        run.return_value = mock.Mock(returncode=1, stdout="", stderr="gateway offline")
        adapter = server.OpenClawAdapter(config("cli"))
        with self.assertRaises(RuntimeError):
            adapter.chat("hello", "watch-main")

    @mock.patch("server.subprocess.run")
    def test_cli_timeout_is_reported(self, run):
        run.side_effect = subprocess.TimeoutExpired(cmd="openclaw", timeout=20)
        adapter = server.OpenClawAdapter(config("cli"))
        with self.assertRaises(TimeoutError):
            adapter.chat("hello", "watch-main")

    @mock.patch("server.urllib.request.urlopen")
    def test_http_mode_reply(self, urlopen):
        http_config = config("http")
        object.__setattr__(http_config, "upstream_url", "http://127.0.0.1:9999/chat")
        response = mock.MagicMock()
        response.read.return_value = b'{"success":true,"reply":"http ok"}'
        urlopen.return_value.__enter__.return_value = response
        adapter = server.OpenClawAdapter(http_config)
        self.assertEqual(adapter.chat("hello", "watch-main"), "http ok")

    @mock.patch("server.urllib.request.urlopen")
    def test_http_mode_invalid_json(self, urlopen):
        http_config = config("http")
        object.__setattr__(http_config, "upstream_url", "http://127.0.0.1:9999/chat")
        response = mock.MagicMock()
        response.read.return_value = b'not-json'
        urlopen.return_value.__enter__.return_value = response
        adapter = server.OpenClawAdapter(http_config)
        with self.assertRaises(RuntimeError):
            adapter.chat("hello", "watch-main")

    @mock.patch("server.urllib.request.urlopen")
    def test_http_mode_upstream_error(self, urlopen):
        http_config = config("http")
        object.__setattr__(http_config, "upstream_url", "http://127.0.0.1:9999/chat")
        urlopen.side_effect = urllib.error.HTTPError(
            http_config.upstream_url, 503, "offline", hdrs=None, fp=None
        )
        adapter = server.OpenClawAdapter(http_config)
        with self.assertRaises(RuntimeError):
            adapter.chat("hello", "watch-main")

    def test_adapter_failure_returns_502_and_server_survives(self):
        with RunningServer() as app:
            app.httpd.adapter.chat = mock.Mock(side_effect=RuntimeError("offline"))
            status, payload = app.request("/chat", {"message": "hello"})
            self.assertEqual(status, 502)
            self.assertFalse(payload["success"])
            status, payload = app.request("/health")
            self.assertEqual(status, 200)
            self.assertTrue(payload["success"])

    def test_adapter_error_detail_is_not_returned(self):
        with RunningServer() as app:
            app.httpd.adapter.chat = mock.Mock(side_effect=RuntimeError("private diagnostic detail"))
            with self.assertLogs("ryougi-bridge", level="WARNING") as captured:
                status, payload = app.request(
                    "/chat",
                    {"message": "private message", "session_id": "private-session"},
                )
            self.assertEqual(status, 502)
            self.assertFalse(payload["success"])
            self.assertNotIn("private diagnostic detail", payload["error"])
            rendered_logs = "\n".join(captured.output)
            self.assertNotIn("private diagnostic detail", rendered_logs)
            self.assertNotIn("private message", rendered_logs)
            self.assertNotIn("private-session", rendered_logs)
            self.assertNotIn(TOKEN, rendered_logs)

    def test_empty_adapter_reply_returns_502(self):
        with RunningServer() as app:
            app.httpd.adapter.chat = mock.Mock(side_effect=RuntimeError("OpenClaw 没有返回文字内容。"))
            status, payload = app.request("/chat", {"message": "hello"})
            self.assertEqual(status, 502)
            self.assertEqual(payload["error"], "OpenClaw 暂时不可用。")

    def test_adapter_timeout_returns_504(self):
        with RunningServer() as app:
            app.httpd.adapter.chat = mock.Mock(side_effect=TimeoutError("slow"))
            status, payload = app.request("/chat", {"message": "hello"})
            self.assertEqual(status, 504)
            self.assertFalse(payload["success"])

    def test_config_rejects_short_token(self):
        values = {
            "BRIDGE_TOKEN": "short",
            "MOCK_MODE": "true",
            "BRIDGE_PORT": "8787",
            "OPENCLAW_AGENT": "main",
            "OPENCLAW_TIMEOUT_SECONDS": "90",
        }
        with mock.patch.dict(os.environ, values, clear=True):
            with mock.patch.object(server, "load_dotenv"):
                with self.assertRaises(ValueError):
                    server.Config.from_environment()


if __name__ == "__main__":
    unittest.main(verbosity=2)
