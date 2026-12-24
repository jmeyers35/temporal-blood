"""Drive a warm worker through the Lambda Runtime API on loopback."""
from http.server import BaseHTTPRequestHandler
from socketserver import TCPServer
import json
import os
import subprocess
import sys
import time
import uuid

BASE = "/2018-06-01/runtime/invocation"
QUEUE = f"lambda-{uuid.uuid4()}"
PORT = sys.argv[1]


class Runtime(BaseHTTPRequestHandler):
    def do_GET(self):
        self.server.request_path = self.path
        if self.server.budget is None:
            self.send_error(500)
            return
        self.send_response(200)
        self.send_header("Lambda-Runtime-Aws-Request-Id", QUEUE)
        self.send_header("Lambda-Runtime-Invoked-Function-Arn", "test-function")
        self.send_header("Lambda-Runtime-Deadline-Ms", str(int(time.time() * 1000) + self.server.budget))
        self.end_headers()
        self.wfile.write(b'{"task_queue":"ignore-me"}')

    def do_POST(self):
        self.server.request_path = self.path
        self.server.body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.send_response(202)
        self.end_headers()

    def log_message(self, *args):
        pass


def request(runtime, path, budget=None):
    runtime.request_path = None
    runtime.budget = budget
    runtime.body = ...
    runtime.handle_request()
    assert runtime.request_path == f"{BASE}/{path}", runtime.request_path


def temporal(*args):
    return subprocess.run(["temporal", *args, "--address", f"127.0.0.1:{PORT}", "-o", "json"],
                          capture_output=True, text=True, timeout=5)


def start(name, kind):
    temporal("workflow", "start", "--workflow-id", f"{QUEUE}-{name}", "--task-queue", QUEUE,
             "--type", kind, "--input", '"item"').check_returncode()


def history(name):
    reply = temporal("workflow", "show", "--workflow-id", f"{QUEUE}-{name}")
    reply.check_returncode()
    return json.loads(reply.stdout)["events"]


with TCPServer(("127.0.0.1", 0), Runtime) as runtime:
    runtime.timeout = 12
    env = dict(os.environ, AWS_LAMBDA_RUNTIME_API=f"127.0.0.1:{runtime.server_address[1]}")
    worker = subprocess.Popen(["bin/deployment", PORT, QUEUE, "lambda"], env=env, stderr=subprocess.PIPE, text=True)
    try:
        request(runtime, "next", 100)
        request(runtime, f"{QUEUE}/error")
        assert runtime.body["errorType"] == "InsufficientTime", runtime.body
        request(runtime, "next", 10000)
        for _ in range(30):
            result = temporal("worker", "deployment", "set-current-version", "--deployment-name",
                              QUEUE, "--build-id", "lambda", "--yes")
            if result.returncode == 0:
                break
            time.sleep(.1)
        else:
            raise AssertionError(result.stderr)
        start("valid", "Route")
        request(runtime, f"{QUEUE}/response")
        assert runtime.body is None
        result = temporal("workflow", "result", "--workflow-id", f"{QUEUE}-valid")
        assert json.loads(result.stdout)["result"] == "item on lambda", result
        start("invalid", "Unknown")
        assert "workflowTaskScheduledEventAttributes" in history("invalid")[-1]
        request(runtime, "next", 8000)
        request(runtime, f"{QUEUE}/response")
        assert runtime.body is None
        failure = history("invalid")[-1]["workflowExecutionFailedEventAttributes"]["failure"]
        assert failure["message"] == "unknown workflow Unknown", failure
        events = history("valid")
        assert sum("activityTaskCompletedEventAttributes" in e for e in events) == 1
        starts = [e["activityTaskStartedEventAttributes"] for e in events
                  if "activityTaskStartedEventAttributes" in e]
        assert len(starts) == 1 and starts[0]["identity"] == f"{QUEUE}@test-function", starts
        request(runtime, "next")
        _, error = worker.communicate(timeout=5)
        assert worker.returncode == 1 and "HTTP 500" in error, error
    finally:
        if worker.poll() is None:
            worker.kill()
            worker.wait()
print("PASS  Lambda invocation deadline, repeated delivery, workflow result and failure")


def probe(mode):
    with TCPServer(("127.0.0.1", 0), Runtime) as runtime:
        runtime.timeout = 4
        env = dict(os.environ, AWS_LAMBDA_RUNTIME_API=f"127.0.0.1:{runtime.server_address[1]}")
        process = subprocess.Popen(["bin/lambdadrain", mode], env=env, stderr=subprocess.PIPE, text=True)
        try:
            request(runtime, "next", 2400)
            if mode == "stuck":
                request(runtime, f"{QUEUE}/error")
                assert runtime.body["errorType"] == "DrainTimeout", runtime.body
            else:
                request(runtime, f"{QUEUE}/response")
                assert runtime.body is None
                request(runtime, "next")
            _, log = process.communicate(timeout=2)
            assert process.returncode == 1, log
            events = log.splitlines()
            hooks = [line.split() for line in events if line.startswith(("flush ", "close "))]
            assert [name for name, _ in hooks] == (["flush"] if mode == "slow" else ["flush", "close"]), events
            assert 0 < int(hooks[0][1]) <= 400, events
            if mode != "slow":
                assert 0 < int(hooks[1][1]) < int(hooks[0][1]), events
            if mode == "stuck":
                assert events[0] == "ignoring stop", events
            print(f"PASS  Lambda {mode} cleanup {hooks}")
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()


subprocess.run(["blood", "build", "--dev", "lambdadrain.main", "-o", "bin/lambdadrain"], check=True)
for mode in ("normal", "slow", "stuck"):
    probe(mode)
