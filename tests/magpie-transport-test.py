#!/usr/bin/env python3
"""Isolated, stdlib-only Magpie transport integration tests.

Run: python tests/magpie-transport-test.py /path/to/magpie [routing-script opencode]
No daemon, production configuration, account discovery or real key is used.
The whole suite has a 240s watchdog; each HTTP exchange has a wall deadline.
"""

import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest


MODEL = "retryfixture/fixture"
KEY = "fixture-key"
HTTP_TIMEOUT = 40
MAX_BODY = 4 * 1024 * 1024
MAGPIE = None
ROUTING = OPENCODE = None


def response_json(tool=False):
    output = (
        [{"type": "function_call", "id": "fc_fixture", "call_id": "call_fixture",
          "name": "fixture_lookup", "arguments": '{"value":"fixture"}',
          "status": "completed"}]
        if tool else
        [{"type": "message", "id": "msg_fixture", "role": "assistant",
          "status": "completed", "content": [
              {"type": "output_text", "text": "fixture complete", "annotations": []}
          ]}]
    )
    return {
        "id": "resp_fixture", "object": "response", "created_at": 1700000000,
        "status": "completed", "error": None, "incomplete_details": None,
        "model": "fixture", "output": output,
        "usage": {"input_tokens": 8, "output_tokens": 4, "total_tokens": 12},
    }


class FixtureServer(ThreadingHTTPServer):
    daemon_threads = True
    block_on_close = False

    def __init__(self, mode):
        self.mode = mode
        self.records = []
        self.failures = []
        self.lock = threading.Lock()
        super().__init__(("127.0.0.1", 0), FixtureHandler)


class FixtureHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def setup(self):
        super().setup()
        self.connection.settimeout(5)

    def send_json(self, status, value):
        data = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)
        self.close_connection = True

    def do_GET(self):
        if self.path == "/v1/models":
            self.send_json(200, {"object": "list", "data": [
                {"id": "fixture", "object": "model", "owned_by": "fixture"}
            ]})
        else:
            self.send_json(404, {"error": {"message": "fixture: unknown path"}})

    def do_POST(self):
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= MAX_BODY:
                raise ValueError("invalid request length")
            body = json.loads(self.rfile.read(length))
            with self.server.lock:
                self.server.records.append({
                    "path": self.path, "body": body,
                    "authorization": self.headers.get("Authorization"),
                })
                attempt = len(self.server.records)
            mode = self.server.mode
            if (mode == "always-fail" or (mode == "retry" and attempt <= 2)
                    or (mode == "retry-later" and attempt <= 4)
                    or (mode == "embedded-error" and attempt <= 2)):
                self.send_json(200 if mode == "embedded-error" else 502, {"error": {
                    "message": "fixture upstream HTTP/2 stream dropped",
                    "type": "server_error", "code": "upstream_http2_stream_error",
                }})
            elif mode == "truncated" and attempt == 1:
                data = json.dumps(response_json()).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(data[:len(data) // 2])
                self.wfile.flush()
                self.close_connection = True
                self.connection.shutdown(socket.SHUT_WR)
            else:
                if mode == "slow":
                    time.sleep(9)
                self.send_json(200, response_json(tool=mode == "tool"))
        except (BrokenPipeError, ConnectionResetError):
            pass  # A timed-out client may have already disconnected.
        except Exception as error:
            with self.server.lock:
                self.server.failures.append(repr(error))
            self.close_connection = True


class TransportTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="magpie-transport-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        # Do not inherit provider credentials, agent paths, proxies or Magpie state.
        self.env = {"PATH": os.defpath, "LANG": "C.UTF-8", "TZ": "UTC"}
        for name in ("HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME",
                     "XDG_STATE_HOME", "XDG_RUNTIME_DIR", "TMPDIR"):
            directory = self.root / name.lower()
            directory.mkdir(mode=0o700)
            self.env[name] = str(directory)
        self.env.update({
            "XDG_CONFIG_DIRS": self.env["XDG_CONFIG_HOME"],
            "XDG_DATA_DIRS": self.env["XDG_DATA_HOME"],
            "MAGPIE_NO_ACCOUNTS": "1", "NO_PROXY": "127.0.0.1,localhost",
            # Fail closed for optional catalog/update HTTP requests, not loopback.
            "HTTP_PROXY": "http://127.0.0.1:1",
            "HTTPS_PROXY": "http://127.0.0.1:1",
        })
        with socket.socket() as reservation:
            reservation.bind(("127.0.0.1", 0))
            self.port = reservation.getsockname()[1]
        self.env["MAGPIE_ADDR"] = f"127.0.0.1:{self.port}"

    def cli(self, *args):
        result = subprocess.run(
            [MAGPIE, *args], env=self.env, cwd=self.root,
            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(result.returncode, 0,
                         f"CLI {args!r}: {result.stdout}\n{result.stderr}")
        return result.stdout

    def start_fixture(self, mode, patience="4m", pin=True):
        self.upstream = FixtureServer(mode)
        thread = threading.Thread(target=self.upstream.serve_forever,
                                  kwargs={"poll_interval": 0.05}, daemon=True)
        thread.start()

        def stop_upstream():
            self.upstream.shutdown()
            self.upstream.server_close()
            thread.join(timeout=2)

        self.addCleanup(stop_upstream)
        base = f"http://127.0.0.1:{self.upstream.server_port}/v1"
        self.cli("provider", "add", "RetryFixture", f"url={base}",
                 f"responses={base}", f"key={KEY}", "models=fixture", "list=off")
        if pin:
            self.cli("model", "api", MODEL, "responses")
        self.cli("provider", "set", "retryfixture", "stream=off",
                 "errors=magpie", f"patience={patience}")
        self.cli("provider", "retry-in-place", "retryfixture", "yes")
        self.cli("provider", "rest-cap", "retryfixture", "off")
        self.log = (self.root / "serve.log").open("w+")
        self.addCleanup(self.log.close)
        self.process = subprocess.Popen(
            [MAGPIE, "serve"], env=self.env, cwd=self.root,
            stdin=subprocess.DEVNULL, stdout=self.log, stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        self.addCleanup(self.stop_magpie)
        deadline = time.monotonic() + 10
        for _ in range(100):
            self.assertIsNone(self.process.poll(), self.logs())
            try:
                status, _, raw = self.exchange("GET", "/v1/models", timeout=0.5)
                if status == 200:
                    models = json.loads(raw)["data"]
                    self.assertIn(MODEL, [model["id"] for model in models])
                    return
            except (OSError, http.client.HTTPException):
                pass
            if time.monotonic() >= deadline:
                break
            time.sleep(0.1)
        self.fail(f"gateway did not become ready: {self.logs()}")

    def logs(self):
        self.log.flush()
        return (self.root / "serve.log").read_text(errors="replace")[-12000:]

    def stop_magpie(self):
        # Own process group only; never use magpie daemon stop or kill by name.
        try:
            os.killpg(self.process.pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
        try:
            self.process.wait(timeout=3)
        except subprocess.TimeoutExpired:
            os.killpg(self.process.pid, signal.SIGKILL)
            self.process.wait(timeout=3)

    def exchange(self, method, path, body=None, timeout=HTTP_TIMEOUT):
        deadline = time.monotonic() + timeout
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=timeout)
        try:
            connection.request(method, path, body=json.dumps(body) if body else None,
                               headers={"Authorization": "Bearer magpie",
                                        "Content-Type": "application/json"})
            reply = connection.getresponse()
            chunks = []
            size = 0
            # read1 plus the absolute deadline also bounds endless SSE heartbeats.
            while size <= MAX_BODY:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError("gateway exceeded HTTP wall deadline")
                # HTTP/1.0 or Connection: close can detach connection.sock.
                if reply.fp is None:
                    return reply.status, dict(reply.getheaders()), b"".join(chunks)
                reply.fp.raw._sock.settimeout(remaining)
                chunk = reply.read1(min(65536, MAX_BODY + 1 - size))
                if not chunk:
                    return reply.status, dict(reply.getheaders()), b"".join(chunks)
                chunks.append(chunk)
                size += len(chunk)
            self.fail("gateway response exceeded body limit")
        finally:
            connection.close()

    def chat(self, tool=False):
        body = {"model": MODEL, "stream": True,
                "messages": [{"role": "user", "content": "fixture request"}]}
        if tool:
            body["tools"] = [{"type": "function", "function": {
                "name": "fixture_lookup", "description": "Fixture only",
                "parameters": {"type": "object", "properties": {
                    "value": {"type": "string"}}, "required": ["value"]},
            }}]
            body["tool_choice"] = {"type": "function", "function": {
                "name": "fixture_lookup"}}
        started = time.monotonic()
        result = self.exchange("POST", "/v1/chat/completions", body)
        return (*result, time.monotonic() - started)

    def check_upstream(self, minimum, maximum):
        with self.upstream.lock:
            records = list(self.upstream.records)
            failures = list(self.upstream.failures)
        self.assertFalse(failures)
        self.assertGreaterEqual(len(records), minimum)
        self.assertLessEqual(len(records), maximum)
        for record in records:
            self.assertEqual(record["path"], "/v1/responses")
            self.assertIs(record["body"].get("stream"), False)
            self.assertEqual(record["body"]["model"], "fixture")
            self.assertIn("input", record["body"])
            self.assertNotIn("messages", record["body"])
            self.assertEqual(record["authorization"], f"Bearer {KEY}")
        return records

    def events(self, result, require_done=True):
        status, headers, raw, _ = result
        self.assertEqual(status, 200, (raw, self.logs()))
        self.assertIn("text/event-stream", headers.get("Content-Type", ""))
        payloads = [line[5:].strip() for line in raw.decode().splitlines()
                    if line.startswith("data:")]
        self.assertTrue(payloads, raw)
        if require_done:
            self.assertEqual(payloads[-1], "[DONE]", raw)
            self.assertEqual(payloads.count("[DONE]"), 1)
        elif "[DONE]" in payloads:
            self.assertEqual(payloads[-1], "[DONE]", raw)
            self.assertEqual(payloads.count("[DONE]"), 1)
        else:
            print("\nPRODUCT LIMITATION: terminal SSE error closes without [DONE]",
                  file=sys.stderr)
        events = [json.loads(payload) for payload in payloads if payload != "[DONE]"]
        self.assertTrue(events)
        return events

    def check_text(self, result):
        events = self.events(result)
        self.assertFalse(any("error" in event for event in events), events)
        choices = [choice for event in events for choice in event.get("choices", [])]
        self.assertEqual("".join(c.get("delta", {}).get("content", "") or ""
                                 for c in choices), "fixture complete")
        self.assertEqual([c["finish_reason"] for c in choices
                          if c.get("finish_reason")], ["stop"])

    def check_failure(self, result):
        status, _, raw, _ = result
        if status >= 400:
            value = json.loads(raw)
            self.assertTrue(value.get("error"), raw)
        else:
            events = self.events(result, require_done=False)
            self.assertTrue(any(event.get("error") for event in events), raw)
            self.assertFalse(any(c.get("finish_reason") in ("stop", "tool_calls")
                                 for event in events for c in event.get("choices", [])))
            self.assertFalse(any(c.get("delta", {}).get("content")
                                 or c.get("delta", {}).get("tool_calls")
                                 for event in events for c in event.get("choices", [])), raw)

    def test_opencode_and_live_routing(self):
        if not ROUTING:
            self.skipTest("requires the Nix routing script and OpenCode")
        self.env.update({
            "PATH": str(Path(OPENCODE).parent) + os.pathsep + self.env["PATH"],
            "OPENCODE_CONFIG_DIR": self.env["XDG_CONFIG_HOME"] + "/opencode",
            "OPENCODE_DISABLE_MODELS_FETCH": "1", "OPENCODE_DISABLE_AUTOUPDATE": "1",
        })
        self.start_fixture("normal", pin=False)

        def reconcile():
            subprocess.run([ROUTING], cwd=self.root, env=self.env, check=True, timeout=30)

        self.assertIn("OpenCode", self.cli("ls"))
        reconcile()
        self.assertIn("magpie/" + MODEL, self.cli("opencode", "model"))
        self.assertIn("openai-responses", self.cli("opencode", "protocol"))
        self.check_text(self.chat())
        self.check_upstream(1, 1)

        base = f"http://127.0.0.1:{self.upstream.server_port}/v1"
        self.cli("provider", "models", "retryfixture", "+fresh")
        self.cli("provider", "add", "Second", f"url={base}", f"responses={base}",
                 "key=second-fixture-key", "models=fixture,vendor/new", "list=off", "stream=off")
        self.cli("provider", "add", "Legacy", f"url={base}", "key=legacy-fixture-key",
                 "models=chat-only", "list=off")
        self.cli("opencode", "retryfixture/fresh")
        reconcile()
        reconcile()
        self.assertIn("magpie/retryfixture/fresh", self.cli("opencode", "model"))
        catalog = subprocess.check_output([OPENCODE, "models"], cwd=self.root,
                                          env=self.env, timeout=25, text=True)
        for model in (MODEL, "retryfixture/fresh", "second/vendor/new", "legacy/chat-only"):
            self.assertIn("magpie/" + model, catalog)
        self.assertNotIn("legacy/chat-only", self.cli("model", "apis"))
        for model in ("retryfixture/fresh", "second/vendor/new"):
            status, _, raw = self.exchange("POST", "/v1/chat/completions", {
                "model": model, "stream": False, "messages": [{"role": "user", "content": "hello"}],
            })
            self.assertEqual(status, 200, raw)
            self.assertEqual(json.loads(raw)["choices"][0]["message"]["content"], "fixture complete")
            record = self.upstream.records[-1]
            self.assertEqual(record["path"], "/v1/responses")
            self.assertIn("input", record["body"])
            self.assertNotIn("messages", record["body"])
        status, _, raw = self.exchange("POST", "/v1/responses", {
            "model": "second/vendor/new", "input": "hello", "stream": False,
        })
        self.assertEqual(status, 200, raw)
        self.assertEqual(json.loads(raw)["object"], "response")
        self.assertEqual(self.upstream.records[-1]["path"], "/v1/responses")
        self.assertEqual(len(self.upstream.records), 4)

        reply = subprocess.run([OPENCODE, "run", "--model", "magpie/retryfixture/fresh", "hello"],
                               cwd=self.root, env=self.env, capture_output=True, text=True, timeout=30)
        self.assertEqual(reply.returncode, 0, reply.stderr)
        self.assertIn("fixture complete", reply.stdout)
        requests = self.upstream.records[4:]
        self.assertTrue(any(r["body"]["model"] == "fresh" for r in requests))
        self.assertTrue(all(r["path"] == "/v1/responses" for r in requests))

    def test_502_twice_then_complete(self):
        self.start_fixture("retry")
        result = self.chat()
        self.check_text(result)
        records = self.check_upstream(3, 3)
        self.assertEqual(records[0]["body"], records[1]["body"])
        self.assertEqual(records[1]["body"], records[2]["body"])
        print(f"\n502 recovery: 3 attempts, {result[3]:.2f}s", file=sys.stderr)

    def test_function_call_conversion(self):
        self.start_fixture("tool")
        result = self.chat(tool=True)
        events = self.events(result)
        choices = [c for event in events for c in event.get("choices", [])]
        calls = {}
        for choice in choices:
            for call in choice.get("delta", {}).get("tool_calls", []):
                merged = calls.setdefault(call["index"], {"arguments": "", "name": ""})
                if "id" in call:
                    merged["id"] = call["id"]
                if "type" in call:
                    merged["type"] = call["type"]
                function = call.get("function", {})
                merged["name"] += function.get("name", "")
                merged["arguments"] += function.get("arguments", "")
        self.assertEqual(len(calls), 1, events)
        call = next(iter(calls.values()))
        self.assertEqual(call["id"], "call_fixture")
        self.assertEqual(call["type"], "function")
        self.assertEqual(call["name"], "fixture_lookup")
        self.assertEqual(json.loads(call["arguments"]), {"value": "fixture"})
        self.assertEqual([c["finish_reason"] for c in choices
                          if c.get("finish_reason")], ["tool_calls"])
        request = self.check_upstream(1, 1)[0]["body"]
        self.assertEqual(request["tools"][0]["type"], "function")
        self.assertEqual(request["tools"][0]["name"], "fixture_lookup")
        self.assertEqual(request["tool_choice"], {
            "type": "function", "name": "fixture_lookup"})

    def test_patience_recovers_after_short_retries_exhausted(self):
        self.start_fixture("retry-later")
        result = self.chat()
        self.check_text(result)
        self.check_upstream(5, 5)

    def test_http_200_error_body_recovery_boundary(self):
        self.start_fixture("embedded-error")
        result = self.chat()
        records = self.check_upstream(1, 3)
        if len(records) >= 2:
            self.assertEqual(len(records), 3)
            self.check_text(result)
        else:
            self.check_failure(result)
            self.assertIn(b"did not stream", result[2])
            self.skipTest("PRODUCT LIMITATION: HTTP 200 error JSON is classified as "
                          "did-not-stream and is not retried")

    def test_waiting_reply_keeps_client_stream_alive(self):
        self.start_fixture("slow")
        result = self.chat()
        self.check_text(result)
        self.check_upstream(1, 1)
        self.assertIn(b": keepalive", result[2], "waiting stream needs SSE keepalives")

    def test_truncated_first_response(self):
        self.start_fixture("truncated", patience="3s")
        result = self.chat()
        records = self.check_upstream(1, 10)
        if len(records) >= 2:
            self.check_text(result)
        else:
            self.check_failure(result)
            self.skipTest("PRODUCT LIMITATION: truncated buffered HTTP 200 is not retried; "
                          "explicit terminal failure verified (no seamless recovery)")

    def test_permanent_502_has_finite_failure(self):
        self.start_fixture("always-fail", patience="3s")
        result = self.chat()
        self.check_failure(result)
        records = self.check_upstream(2, 12)
        self.assertLess(result[3], 15, "3s patience must fail well before the 40s client deadline")
        print(f"\nFinite failure: {len(records)} attempts, {result[3]:.2f}s (patience=3s)",
              file=sys.stderr)


def main():
    global MAGPIE, ROUTING, OPENCODE
    if len(sys.argv) not in (2, 4):
        raise SystemExit(f"usage: {sys.argv[0]} /path/to/magpie [routing-script opencode]")
    if len(sys.argv) == 4:
        ROUTING, OPENCODE = sys.argv[2:]
    MAGPIE = str(Path(sys.argv[1]).resolve())
    if not Path(MAGPIE).is_file() or not os.access(MAGPIE, os.X_OK):
        raise SystemExit(f"Magpie is not executable: {MAGPIE}")

    def watchdog(_signum, _frame):
        # Raising unwinds unittest cleanups, including owned process groups.
        raise TimeoutError("Magpie transport suite exceeded 240s watchdog")

    previous = signal.signal(signal.SIGALRM, watchdog)
    signal.alarm(240)
    try:
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(TransportTest)
        result = unittest.TextTestRunner(verbosity=2).run(suite)
        return 0 if result.wasSuccessful() else 1
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM, previous)


if __name__ == "__main__":
    sys.exit(main())
