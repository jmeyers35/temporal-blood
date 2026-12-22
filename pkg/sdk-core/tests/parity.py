#!/usr/bin/env python3
"""Drive paired Blood and Rust workers against one local Temporal server."""
import argparse
import json
import os
from pathlib import Path
import subprocess as sp
import sys
import time
import uuid
from contextlib import contextmanager, ExitStack

from history import normalize, render, compare

ROOT = Path(__file__).resolve().parents[3]
CASES = {
    "quote": ("Quote", "tea", "tea costs 10"),
    "counter": ("Counter", 5, 14),
    "deposit": ("Counter", 5, 32),
    "child": ("Checkout", "tea", "approved tea"),
    "timeout": ("Checkout", "manual", "expired"),
}


@contextmanager
def process(args, log):
    with log.open("w") as output:
        proc = sp.Popen(args, cwd=ROOT, env=dict(os.environ, ITEM_PRICE="10"),
                        stdout=output, stderr=sp.STDOUT)
        try:
            yield proc
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=4)
                except sp.TimeoutExpired:
                    proc.kill()
                    proc.wait()


def drive(port, queue, case, target):
    name, value, expected = CASES[case]
    workflow_id = f"{queue}-{case}"
    observations = []
    def command(*args):
        return ["temporal", "workflow", *args, "--address", f"127.0.0.1:{port}",
                "--workflow-id", workflow_id, "--command-timeout", "18s", "-o", "json"]

    def workflow(*args, reject=None):
        proc = sp.run(command(*args), capture_output=True, text=True, timeout=21)
        if reject:
            if proc.returncode == 0 or reject not in proc.stderr + proc.stdout:
                raise ValueError(f"expected rejection {reject}: {proc.stdout} {proc.stderr}")
            observations.append({"rejected": reject})
            return
        if proc.returncode:
            raise ValueError(proc.stderr or proc.stdout)
        return json.loads(proc.stdout or "null")

    def expect(label, actual, wanted):
        observations.append({label: actual})
        if render(actual) != render(wanted):
            raise ValueError(f"{label}: expected {wanted!r}, got {actual!r}")

    def query(want):
        reply = workflow("query", "--type", "count", "--input", "0")
        expect("query", reply["queryResult"], [want])

    workflow("start", "--type", name, "--task-queue", queue, "--input", json.dumps(value),
             "--execution-timeout", "60s")
    if case in ("counter", "deposit"):
        query(5)
        update = "deposit" if case == "deposit" else "set"
        reason = "deposit must be positive" if case == "deposit" else "the counter cannot be negative"
        workflow("update", "execute", "--name", update, "--input=-1", reject=reason)
        if case == "counter":
            result = workflow("update", "execute", "--name", "set", "--input", "11")
            expect("update", result["result"], 11)
            workflow("signal", "--name", "add", "--input", "3")
        else:
            log = target.with_suffix(".update")
            with process(command("update", "execute", "--name", "deposit", "--input", "20"), log) as proc:
                for _ in range(60):
                    if any(e["eventType"] == "EVENT_TYPE_TIMER_STARTED" for e in workflow("show")["events"]):
                        break
                    time.sleep(.05)
                else:
                    raise ValueError("update did not schedule a timer")
                query(5)
                workflow("signal", "--name", "add", "--input", "7")
                if proc.wait(timeout=20):
                    raise ValueError(log.read_text())
                expect("update", json.loads(log.read_text())["result"], expected)
        query(expected)
        workflow("signal", "--name", "finish", "--input", '"done"')
    result = workflow("result")
    history = workflow("show")
    target.write_text(render(history))
    if case == "deposit":
        order = [e["eventType"].removeprefix("EVENT_TYPE_") for e in history["events"]
                 if e.get("workflowExecutionSignaledEventAttributes", {}).get("signalName", "add") == "add"]
        required = ["TIMER_STARTED", "WORKFLOW_EXECUTION_SIGNALED", "TIMER_FIRED",
                    "WORKFLOW_EXECUTION_UPDATE_COMPLETED"]
        if [name for name in order if name in required] != required:
            raise ValueError("deposit needs one signal between timer start and fire, then update completion")
    expect("status", result["status"], "COMPLETED")
    expect("result", result["result"], expected)
    return observations


def check(paths, strict):
    traces = []
    for path in paths:
        trace = normalize(json.loads(path.read_text()), strict)
        traces.append(trace)
    compare(*traces)
    return len(traces[0])


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("cases", nargs="*", metavar="CASE", help=", ".join(CASES))
    p.add_argument("--port", type=int, help="use a running loopback server")
    p.add_argument("--compare", nargs=2, type=Path, metavar=("BLOOD", "RUST"))
    p.add_argument("--strict-markers", action="store_true", help="also compare Blood update ownership markers")
    p.add_argument("--skip-build", action="store_true")
    p.add_argument("--output", type=Path, default=ROOT / "bin" / "parity")
    args = p.parse_args()
    if args.compare:
        print(f"PASS  {check(args.compare, args.strict_markers)} equivalent history events")
        return
    if len(set(args.cases)) != len(args.cases):
        p.error("specify each case once")
    for case in args.cases:
        if case not in CASES:
            p.error(f"unknown case {case}")
    tag = uuid.uuid4().hex[:12]
    out = (args.output / tag).resolve()
    out.mkdir(parents=True)
    print(f"Histories and worker logs: {out}", flush=True)
    target = Path(os.environ.get("CARGO_TARGET_DIR", ROOT / "bin" / "rust")).resolve()
    binaries = {"blood": ROOT / "bin/shop", "rust": target / "release/counter-interop"}
    binaries["blood"].parent.mkdir(exist_ok=True)
    if not args.skip_build:
        sp.run(["blood", "build", "--dev", "shop.main", "-o", str(binaries["blood"])], cwd=ROOT, check=True)
        sp.run(["cargo", "build", "--manifest-path", "pkg/sdk-core/tests/integ_tests/rust/Cargo.toml",
                "--target-dir", target, "--locked", "--release"], cwd=ROOT, check=True)
    port = args.port or 19473
    with ExitStack() as stack:
        if not args.port:
            server = stack.enter_context(process(["temporal", "server", "start-dev", "--headless",
                                                  "--ip", "127.0.0.1", "--port", str(port)], out / "server.log"))
            for _ in range(100):
                if server.poll() is not None:
                    raise ValueError((out / "server.log").read_text())
                if "Temporal Server:" in (out / "server.log").read_text():
                    break
                time.sleep(.1)
            else:
                raise ValueError("dev server did not start")
        queues = {sdk: f"parity-{sdk}-{tag}" for sdk in binaries}
        for sdk, binary in binaries.items():
            stack.enter_context(process([binary, str(port), queues[sdk]], out / f"{sdk}.log"))
        failed = 0
        for case in args.cases or CASES:
            paths, observed = [], []
            try:
                for sdk, queue in queues.items():
                    path = out / f"{case}.{sdk}.json"
                    paths.append(path)
                    observed.append(drive(port, queue, case, path))
                    path.with_suffix(".observed.json").write_text(render(observed[-1]))
                    trace = normalize(json.loads(path.read_text()), args.strict_markers)
                    path.with_suffix(".trace.json").write_text(render(trace))
                replay = sp.run([binaries["blood"], "replay", paths[0]], timeout=15,
                                capture_output=True, text=True)
                if replay.returncode:
                    raise ValueError(f"Blood replay failed: {replay.stderr}")
                compare(*observed)
                count = check(paths, args.strict_markers)
                print(f"PASS  {case}: {count} history events and {len(observed[0])} observations", flush=True)
            except (ValueError, KeyError, sp.TimeoutExpired) as exc:
                print(f"FAIL  {case}: {exc}", file=sys.stderr, flush=True)
                failed += 1
        if failed:
            raise SystemExit(1)


if __name__ == "__main__":
    try:
        main()
    except (KeyError, ValueError) as error:
        sys.exit(str(error))
