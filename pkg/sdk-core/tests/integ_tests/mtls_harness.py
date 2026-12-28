import json
import select
import subprocess
import sys
import uuid

if not __debug__:
    raise SystemExit("mTLS verification requires Python assertions")

directory, port = sys.argv[1:]
args = ["bin/features-harness", "--server", f"127.0.0.1:{port}", "--namespace", "default",
        "--tls-server-name", "temporal.test", "--ca-cert-path", f"{directory}/root.pem",
        f"signal/basic:mtls-{uuid.uuid4()}"]


def identity(name):
    return ["--client-cert-path", f"{directory}/{name}.pem", "--client-key-path", f"{directory}/{name}.key"]


for cert, code in [(identity("untrusted"), 14), ([], 14), (identity("client"), 16)]:
    result = subprocess.run([*args, "--role", "worker", *cert], stdout=subprocess.PIPE, text=True, timeout=10)
    assert "FEATURE_WORKER_READY" not in result.stdout, result
    assert result.returncode == 1, result
    failure = json.loads(result.stdout)
    assert failure["outcome"] == "FAILED" and f"gRPC {code}" in failure["message"], failure

args.extend(identity("harness"))
worker = subprocess.Popen([*args, "--role", "worker"], stdout=subprocess.PIPE, text=True)
try:
    if not select.select([worker.stdout], [], [], 10)[0]:
        raise AssertionError("worker readiness timed out")
    ready = worker.stdout.readline()
    assert ready == "FEATURE_WORKER_READY\n", ready
    client = subprocess.check_output([*args, "--role", "client"], timeout=20)
    assert json.loads(client)["outcome"] == "PASSED", client
    worker.terminate()
    status = worker.wait(timeout=5)
    assert status == 0, status
    assert json.load(worker.stdout)["outcome"] == "PASSED"
finally:
    if worker.poll() is None:
        worker.kill()
        worker.wait()
print("PASS  split-role mTLS worker rejects untrusted and missing certificates and completes signal/basic")
