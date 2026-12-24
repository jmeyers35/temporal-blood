#!/usr/bin/env python3
"""Drive paired Blood and Rust workers against one local Temporal server."""
import argparse
import base64
import json
import os
from pathlib import Path
import subprocess as sp
import sys
import time
import uuid
from contextlib import contextmanager, ExitStack

from deployment import ROUTES, deployment_pair
from history import normalize, render, compare

ROOT = Path(__file__).resolve().parents[3]
APPROVAL = ROOT / "bin/approvals"
HANDLERS = {"deposit", "overlap", "async-signal", "reserve", "decline"}


def status(item, reviewer="", *, reminded=False, withdrawn=False):
    return dict(item=item, reviewer=reviewer, reminded=reminded, withdrawn=withdrawn)


CASES = {
    "approval": ("Approval", "release", status("release", "ada")),
    "approval-tie": ("Approval", "urgent", status("urgent", withdrawn=True)),
    "approval-retry": ("Approval", "urgent", status("urgent", reminded=True, withdrawn=True)),
    "approval-inflight": ("Approval", "slow", status("slow", "ada", reminded=True)),
    "heartbeat-retry": ("Lifecycle", "heartbeat-retry", "resumed page-7"),
    "deployment": ("Route", None, None),
    "quote": ("Quote", "tea", "tea costs 10"),
    "counter": ("Counter", 5, 14),
    "deposit": ("Counter", 5, 32),
    "child": ("Checkout", "tea", "approved tea"),
    "restart": ("Counter", 5, 18),
    "reserve": ("Counter", 5, 34),
    "decline": ("Counter", 5, 4),
    "overlap": ("Counter", 5, 32),
    "async-signal": ("Counter", 5, 17),
    "parallel": ("Lifecycle", "parallel", "fast/slow"),
    "local": ("LocalPrice", "tea", "10"),
    "nexus": ("Lifecycle", None, "packed tea in east, hold canceled"),
    "terminate": ("Lifecycle", "blocked", None),
    "run-timeout": ("Lifecycle", "blocked", None),
    "cancel": ("Lifecycle", "cancel", None),
    "reject": ("Lifecycle", "reject", None),
    "continue": ("Lifecycle", "continue", "resumed"),
    "patch": ("Lifecycle", "patch", "v2"),
    "codec": ("Lifecycle", "codec", "packed"),
    "propagate": ("Lifecycle", "propagate", None),
    "failure": ("Lifecycle", "failure", "rejected"),
    "deadline": ("Lifecycle", "deadline", "stopped"),
    "heartbeat": ("Lifecycle", "heartbeat", "resumed page-7"),
    "activity-cancel": ("Lifecycle", "activity-cancel", "stopped"),
    "timeout": ("Checkout", "manual", "expired"),
    "groups": ("Lifecycle", "groups", "tea"),
    "intercept": ("Lifecycle", "intercept", "order:AB"),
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


@contextmanager
def nexus_endpoint(port, endpoint, out):
    def operator(action, *args):
        sp.run(["temporal", "operator", "nexus", "endpoint", action, "--name", endpoint,
                "--address", f"127.0.0.1:{port}", *args], check=True, timeout=15,
               stdout=sp.DEVNULL)

    operator("create", "--target-namespace", "default", "--target-task-queue", endpoint)
    try:
        with ExitStack() as workers:
            for mode in ("workflow", "nexus"):
                workers.enter_context(process([ROOT / "bin/nexus", str(port), mode, endpoint],
                                              out / f"endpoint-{mode}.log"))
            yield
    finally:
        operator("delete")


def drive(port, queue, case, target, restart, *, rust=None):
    name, value, expected = CASES[case]
    if case == "nexus":
        value = f"nexus-{target.parent.name}"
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

    def until(check, label):
        for _ in range(100):
            if check():
                return
            time.sleep(.05)
        raise ValueError(f"never observed {label}")

    def recorded(event, count=1):
        until(lambda: sum(e["eventType"] == "EVENT_TYPE_" + event
                          for e in workflow("show")["events"]) >= count, event)

    if name == "Approval":
        def client(*args, reject=None):
            cmd = [APPROVAL, str(port), "client", queue, workflow_id, *args]
            proc = sp.run(cmd, capture_output=True, text=True, timeout=21)
            if reject:
                if not proc.returncode or reject not in proc.stderr:
                    raise ValueError(f"expected {reject}: {proc.stdout} {proc.stderr}")
                observations.append({"rejected": reject})
            elif proc.returncode:
                raise ValueError(proc.stderr or proc.stdout)
            return proc.stdout

        run = client("start", value)
        expect("stable start ID", bool(run) and client("start", value) == run, True)
        recorded("TIMER_STARTED")
        expect("initial", json.loads(client("status")), status(value))
        if case == "approval":
            client("approve", "", reject="invalid approval")
            expect("approved", client("approve", "ada"), "ada")
        elif case == "approval-tie":
            # Queue both events while no worker can consume either one.
            def withdraw_after_expiry():
                recorded("TIMER_FIRED")
                expect("withdraw", client("withdraw"), "sent")
            restart(withdraw_after_expiry)
        elif case == "approval-inflight":
            recorded("ACTIVITY_TASK_SCHEDULED")
            expect("approved", client("approve", "ada"), "ada")
        elif case == "approval-retry":
            recorded("ACTIVITY_TASK_COMPLETED")
            expect("reminded", json.loads(client("status")), status(value, reminded=True))
            restart()
            expect("cold query", json.loads(client("status")), status(value, reminded=True))
            expect("withdraw", client("withdraw"), "sent")
        expect("typed result", json.loads(client("result")), expected)
    else:
        start = workflow("start", "--type", name, "--task-queue", queue, "--input", json.dumps(value),
                         *(["--task-timeout", "1s"] if case == "parallel" else []),
                         "--execution-timeout", "3s" if case == "run-timeout" else "60s")
    if case == "intercept":
        recorded("WORKFLOW_TASK_COMPLETED")
        workflow("signal", "--name", "stamp", "--input", '"order:"')
    if case == "terminate":
        recorded("TIMER_STARTED")
        workflow("terminate", "--reason", "inventory unavailable")
    if case == "cancel":
        recorded("WORKFLOW_TASK_COMPLETED")
        workflow("cancel")
    if case == "heartbeat":
        until(lambda: any(a.get("lastHeartbeatTime") for a in
                          workflow("describe").get("pendingActivities", [])), "checkpoint")
        restart()
    if case == "restart":
        query(5)
        for delta in [3, 4]:
            workflow("signal", "--name", "add", "--input", str(delta))
        query(12)
        restart()
        query(12)
        workflow("signal", "--name", "add", "--input", "6")
        query(18)
        workflow("signal", "--name", "finish", "--input", '"done"')
    if case == "async-signal":
        query(5)
        workflow("signal", "--name", "delayed_add", "--input", "9")
        recorded("TIMER_STARTED")
        workflow("signal", "--name", "add", "--input", "3")
        query(8)
        workflow("signal", "--name", "finish", "--input", '"done"')
    if case == "reserve":
        query(5)
        handles = []
        with ExitStack() as pending:
            for index, amount in enumerate((10, 15), 1):
                log = target.with_suffix(f".{index}.update")
                proc = pending.enter_context(process(command("update", "execute", "--name",
                    "reserve", "--input", str(amount)), log))
                handles.append((proc, log))
                recorded("TIMER_STARTED", index)
                query(15 if index == 1 else 30)
                if index == 1:
                    restart()
                    query(15)
            workflow("signal", "--name", "add", "--input", "2")
            for (proc, log), balance in zip(reversed(handles), [33, 34]):
                if proc.wait(timeout=20):
                    raise ValueError(log.read_text())
                expect("settled", json.loads(log.read_text())["result"], balance)
        query(expected)
        workflow("signal", "--name", "finish", "--input", '"done"')
    if case == "decline":
        query(5)
        workflow("update", "execute", "--name", "reserve", "--input=-1", reject="reservation declined")
        recorded("WORKFLOW_EXECUTION_UPDATE_COMPLETED")
        query(4)
        restart()
        query(4)
        workflow("signal", "--name", "finish", "--input", '"done"')
    if case == "overlap":
        query(5)
        handles = []
        with ExitStack() as pending:
            for index, amount in enumerate((10, 15), 1):
                log = target.with_suffix(f".{index}.update")
                proc = pending.enter_context(process(command("update", "execute", "--name",
                    "deposit", "--input", str(amount)), log))
                handles.append((proc, log))
                recorded("TIMER_STARTED", index)
                time.sleep(.2)
            workflow("signal", "--name", "add", "--input", "2")
            query(7)
            for (proc, log), balance in zip(handles, [17, 32]):
                if proc.wait(timeout=20):
                    raise ValueError(log.read_text())
                expect("balance", json.loads(log.read_text())["result"], balance)
        query(expected)
        workflow("signal", "--name", "finish", "--input", '"done"')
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
    external = {"terminate": "TERMINATED", "run-timeout": "TIMED_OUT", "cancel": "CANCELED", "reject": "FAILED", "propagate": "FAILED"}
    if case in external:
        recorded("WORKFLOW_EXECUTION_" + external[case])
    elif case == "codec":
        recorded("WORKFLOW_EXECUTION_COMPLETED")
    else:
        result = workflow("result")
    history = workflow("show")
    if case == "groups":
        check_groups(history, rust, port, workflow_id, expect)
    target.write_text(render(history))
    types = [e["eventType"].removeprefix("EVENT_TYPE_") for e in history["events"]]
    if case == "intercept":
        expect("signal count", types.count("WORKFLOW_EXECUTION_SIGNALED"), 1)
        signal = history["events"][types.index("WORKFLOW_EXECUTION_SIGNALED")]
        original = signal["workflowExecutionSignaledEventAttributes"]["input"]["payloads"][0]
        expect("recorded signal", json.loads(base64.b64decode(original["data"])), "order:")
        expect("timer count", types.count("TIMER_STARTED"), 1)
        expect("timer fired", types.count("TIMER_FIRED"), 1)
        timer = history["events"][types.index("TIMER_STARTED")]
        summary = timer["userMetadata"]["summary"]["data"]
        expect("outbound timer", json.loads(base64.b64decode(summary)), "BA")
    if name == "Approval":
        check_approval(case, types, history, expect)
        # The trace comparator aliases IDs and skips workflow tasks. Check the
        # original wire values independently, including the canceled timer.
        start_attrs = history["events"][types.index("TIMER_STARTED")]["timerStartedEventAttributes"]
        end_type, field = (("TIMER_CANCELED", "timerCanceledEventAttributes") if case == "approval"
                           else ("TIMER_FIRED", "timerFiredEventAttributes"))
        end_attrs = history["events"][types.index(end_type)][field]
        expect("timer IDs", [start_attrs["timerId"], end_attrs["timerId"]], ["1", "1"])
        first_task = history["events"][types.index("WORKFLOW_TASK_COMPLETED")]
        metadata = first_task["workflowTaskCompletedEventAttributes"]["sdkMetadata"]
        expect("terminal command ordering", 3 in metadata["coreUsedFlags"], True)
        # The simulator advances one activation per step. Only live workers
        # can consume an offline timer and a signal in the same task.
        if case != "approval-tie":
            sim = sp.run([APPROVAL, "simulate", value], capture_output=True, text=True, timeout=10)
            if sim.returncode:
                raise ValueError(f"virtual approval: {sim.stderr}")
            check_virtual(json.loads(sim.stdout), history, result, expect)
    if case in HANDLERS:
        expect("markers", types.count("MARKER_RECORDED"), 0)
        timers = [e["timerStartedEventAttributes"] for e in history["events"] if "timerStartedEventAttributes" in e]
        expect("raw timer IDs", [t["timerId"] for t in timers],
               ["1", "2", "3"] if case == "reserve" else ["1", "2"] if case == "overlap" else ["1"])
        if case == "reserve":
            expect("timer order", [t["startToFireTimeout"] for t in timers], ["4s", "1s", "1s"])
            expect("fired", [e["timerFiredEventAttributes"]["timerId"] for e in history["events"]
                             if "timerFiredEventAttributes" in e], ["2", "1", "3"])
            accepted = [e["eventId"] for e in history["events"] if "workflowExecutionUpdateAcceptedEventAttributes" in e]
            completed = [e["workflowExecutionUpdateCompletedEventAttributes"]["acceptedEventId"]
                         for e in history["events"] if "workflowExecutionUpdateCompletedEventAttributes" in e]
            expect("reverse completion", len(accepted) == 2 and completed == accepted[::-1], True)
    if case == "patch":
        first_task = history["events"][types.index("WORKFLOW_TASK_COMPLETED")]
        flags = first_task["workflowTaskCompletedEventAttributes"]["sdkMetadata"]["coreUsedFlags"]
        expect("Core patch upsert", 2 in flags, True)
        marker = types.index("MARKER_RECORDED")
        expect("patch then index", types[marker:marker + 2],
               ["MARKER_RECORDED", "UPSERT_WORKFLOW_SEARCH_ATTRIBUTES"])
    if case == "parallel":
        expect("markers", types.count("MARKER_RECORDED"), 2)
        expect("renewed", types.count("WORKFLOW_TASK_COMPLETED") >= 2, True)
    if case == "codec":
        trace = normalize(history)
        # Verify the exact inner Payload including the original encoding. The command
        # and both results must be compressed even though the CLI input was plain.
        for event, field in [("ACTIVITY_TASK_SCHEDULED", "input"), ("ACTIVITY_TASK_COMPLETED", "result"),
                             ("WORKFLOW_EXECUTION_COMPLETED", "result")]:
            row, = [row for row in trace if row["event"] == event]
            payload, = row["attributes"][field]["payloads"]
            expect(event, base64.b64decode(payload["metadata"]["encoding"]).decode(), "binary/zlib")
            inner = base64.b64decode(payload["data"])
            expect(field, inner == b'\x0a\x16\x0a\x08encoding\x12\x0ajson/plain\x12\x08"packed"', True)
        return observations
    if case in external:
        expect("status", types[-1], "WORKFLOW_EXECUTION_" + external[case])
        if case in ("terminate", "run-timeout"):
            expect("pending timer", types.count("TIMER_STARTED"), 1)
        if case in ("reject", "propagate"):
            failure = history["events"][-1]["workflowExecutionFailedEventAttributes"]["failure"]
            if case == "propagate":
                expect("activity", failure["activityFailureInfo"]["activityType"]["name"], "Validate")
                failure = failure["cause"]
            expect("failure", failure["message"], "out of stock")
        return observations
    required_event = {"failure": "ACTIVITY_TASK_FAILED", "deadline": "ACTIVITY_TASK_TIMED_OUT",
                      "activity-cancel": "ACTIVITY_TASK_CANCELED", "patch": "MARKER_RECORDED",
                      "local": "MARKER_RECORDED"}.get(case)
    if required_event:
        expect(required_event, types.count(required_event), 1)
    if case == "nexus":
        operations = [event["nexusOperationScheduledEventAttributes"] for event in history["events"]
                      if "nexusOperationScheduledEventAttributes" in event]
        expect("operations", [op["operation"] for op in operations], ["Select", "Discount", "Prepare", "Hold"])
        for op in operations:
            expect("target", [op["endpoint"], op["service"], op["nexusHeader"]["shop-zone"],
                              op["scheduleToCloseTimeout"]], [value, "Shop", "east", "30s"])
        for event, count in (("STARTED", 2), ("COMPLETED", 2), ("FAILED", 1), ("CANCEL_REQUESTED", 1),
                             ("CANCEL_REQUEST_COMPLETED", 1), ("CANCELED", 1)):
            expect(event, types.count("NEXUS_OPERATION_" + event), count)
    if case in ("heartbeat", "heartbeat-retry", "approval-retry"):
        attrs = history["events"][types.index("ACTIVITY_TASK_STARTED")]["activityTaskStartedEventAttributes"]
        expect("attempt", attrs["attempt"], 2)
        if case != "heartbeat":
            failure = attrs["lastFailure"]
            info = failure["applicationFailureInfo"]
            expect("retryable", info.get("nonRetryable", False), False)
            expect("retry cause", [info["type"], failure["message"]],
                   ["Transient", "try again"] if case == "heartbeat-retry" else ["Unavailable", "mailbox busy"])
    if case == "continue":
        original = workflow("show", "--run-id", start["runId"])
        target.with_suffix(".first.json").write_text(render(original))
        close = original["events"][-1]["workflowExecutionContinuedAsNewEventAttributes"]
        resumed = history["events"][0]["workflowExecutionStartedEventAttributes"]
        expect("linked", close["newExecutionRunId"] == resumed["originalExecutionRunId"] and
               resumed["continuedExecutionRunId"] == start["runId"], True)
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


def check_approval(case, types, history, expect):
    # Check the contract even when both implementations make the same mistake.
    expect("timers", types.count("TIMER_STARTED"), 1)
    expect("canceled", types.count("TIMER_CANCELED"), int(case == "approval"))
    expect("expired", types.count("TIMER_FIRED"), int(case != "approval"))
    reminder = case in ("approval-retry", "approval-inflight")
    expect("reminders", types.count("ACTIVITY_TASK_SCHEDULED"), int(reminder))
    if case == "approval":
        expect("accepted updates", types.count("WORKFLOW_EXECUTION_UPDATE_ACCEPTED"), 1)
        expect("canceled on approval", types.index("WORKFLOW_EXECUTION_UPDATE_ACCEPTED")
               < types.index("TIMER_CANCELED"), True)
    if case == "approval-tie":
        expect("withdrawals", types.count("WORKFLOW_EXECUTION_SIGNALED"), 1)
        fired = types.index("TIMER_FIRED")
        signal = types.index("WORKFLOW_EXECUTION_SIGNALED")
        expect("one activation", fired < signal and "WORKFLOW_TASK_STARTED" not in types[fired:signal], True)
    if case == "approval-inflight":
        expect("updates", types.count("WORKFLOW_EXECUTION_UPDATE_ACCEPTED"), 1)
        expect("update during activity", types.index("ACTIVITY_TASK_SCHEDULED")
               < types.index("WORKFLOW_EXECUTION_UPDATE_ACCEPTED") < types.index("ACTIVITY_TASK_COMPLETED"), True)
    if reminder:
        expect("reminders completed", types.count("ACTIVITY_TASK_COMPLETED"), 1)
        done = history["events"][types.index("ACTIVITY_TASK_COMPLETED")]["activityTaskCompletedEventAttributes"]
        payload, = done["result"]["payloads"]
        expect("attempt metadata", json.loads(base64.b64decode(payload["data"])),
               "review urgent on attempt 2" if case == "approval-retry" else "review slow on attempt 1")
        attrs = history["events"][types.index("ACTIVITY_TASK_SCHEDULED")]["activityTaskScheduledEventAttributes"]
        expect("timeouts", [attrs["startToCloseTimeout"], attrs["scheduleToCloseTimeout"]], ["5s", "30s"])
        policy = attrs["retryPolicy"]
        expect("retry budget", [policy["maximumAttempts"], policy["initialInterval"]], [4, "0.500s"])


def blood_binary(case, binaries, lifecycle):
    return {"Lifecycle": lifecycle, "Approval": APPROVAL}.get(CASES[case][0], binaries["blood"])


def replay_rust(lifecycle, rust, queue, saved):
    # WorkflowHistory.from_json expects Rust serde JSON. Feed the SDK the recorded
    # protobuf instead so neither replayer sees a normalized comparison trace.
    wire = sp.run([lifecycle, "protobuf", saved], timeout=15, capture_output=True)
    if wire.returncode:
        raise ValueError(f"History conversion failed: {wire.stderr.decode()}")
    replay = sp.run([rust, "replay", queue], input=wire.stdout, timeout=15, capture_output=True)
    if replay.returncode:
        raise ValueError(f"Rust replay failed for {saved.name}: {replay.stderr.decode()}")


def replay_blood_on_rust(lifecycle, rust, saved):
    # Use the queue and IDs from the original export, never the comparison trace.
    first = json.loads(saved.read_text())["events"][0]
    queue = first["workflowExecutionStartedEventAttributes"]["taskQueue"]["name"]
    replay_rust(lifecycle, rust, queue, saved)


def replay_blood(blood, saved, mode="replay"):
    replay = sp.run([blood, mode, saved], timeout=15, capture_output=True, text=True)
    if replay.returncode:
        raise ValueError(f"Blood replay failed for {saved.name}: {replay.stderr}")


def check(paths, strict, restart=False, decline=False):
    traces = []
    for path in paths:
        history = json.loads(path.read_text())
        if decline:
            accepted, = [e["eventId"] for e in history["events"] if "workflowExecutionUpdateAcceptedEventAttributes" in e]
            completed, = [e["workflowExecutionUpdateCompletedEventAttributes"] for e in history["events"]
                          if "workflowExecutionUpdateCompletedEventAttributes" in e]
            if completed["acceptedEventId"] != accepted:
                raise ValueError("decline completed a different update")
            cause = {"message": "reservation declined", "applicationFailureInfo": {}}
            compare([completed["outcome"]], [{"failure": dict(cause, cause=cause)}])
        traces.append(normalize(history, strict, restart=restart))
    compare(*traces)
    return len(traces[0])


def replay_pairs(directory, cases, binaries, lifecycle, deployment):
    """Check both migration directions offline, including every run and route."""
    failed = 0
    for case in cases:
        blood = blood_binary(case, binaries, lifecycle)
        runs = [(case, "")]
        if case == "deployment":
            blood = deployment
            runs = [(f"deployment-{route}", "") for route in ROUTES]
        elif case == "continue":
            runs.insert(0, (case, ".first"))
        for name, suffix in runs:
            for source in ("blood", "rust"):
                path = directory / f"{name}.{source}{suffix}.json"
                try:
                    if source == "rust":
                        replay_blood(blood, path, "replay-zlib" if case == "codec" else "replay")
                    else:
                        replay_blood_on_rust(lifecycle, binaries["rust"], path)
                except (OSError, IndexError, KeyError, ValueError, sp.TimeoutExpired) as error:
                    print(f"FAIL  {path.name}: {error}", file=sys.stderr)
                    failed += 1
                else:
                    print(f"PASS  {path.name}", flush=True)
    if failed:
        raise SystemExit(1)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("cases", nargs="*", metavar="CASE", help=", ".join(CASES))
    p.add_argument("--port", type=int, help="use a running loopback server")
    offline = p.add_mutually_exclusive_group()
    offline.add_argument("--compare", nargs=2, type=Path, metavar=("BLOOD", "RUST"))
    offline.add_argument("--replay-pairs", type=Path, metavar="DIR",
                         help="use existing binaries to replay each saved history on the other SDK")
    p.add_argument("--strict-markers", action="store_true", help="also compare private handler markers")
    p.add_argument("--cross-replay", action="store_true",
                   help="retained for compatibility, handler replay is always required")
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
    target = Path(os.environ.get("CARGO_TARGET_DIR", ROOT / "bin" / "rust")).resolve()
    binaries = {"blood": ROOT / "bin/shop", "rust": target / "release/counter-interop"}
    lifecycle = ROOT / "bin/lifecycle"
    deployment = ROOT / "bin/deployment"
    if args.replay_pairs:
        return replay_pairs(args.replay_pairs, args.cases or CASES, binaries, lifecycle, deployment)
    tag = uuid.uuid4().hex[:12]
    out = (args.output / tag).resolve()
    out.mkdir(parents=True)
    print(f"Histories and worker logs: {out}", flush=True)
    binaries["blood"].parent.mkdir(exist_ok=True)
    nexus = "nexus" in (args.cases or CASES)
    if not args.skip_build:
        if any(CASES[case][0] == "Approval" for case in args.cases or CASES):
            sp.run(["pkg/macros/src/temporal-gen", "--app", "pkg/sdk-core/tests/fixtures/approval", "--check"],
                   cwd=ROOT, check=True)
            sp.run(["blood", "build", "--dev", "approvals.main", "-o", str(APPROVAL)], cwd=ROOT, check=True)
        if not args.cases or "deployment" in args.cases:
            sp.run(["blood", "build", "--dev", "deployment.main", "-o", str(deployment)], cwd=ROOT, check=True)
        if nexus:
            sp.run(["blood", "build", "--dev", "nexusdemo.main", "-o", "bin/nexus"], cwd=ROOT, check=True)
        sp.run(["blood", "build", "--dev", "parity.main", "-o", str(lifecycle)], cwd=ROOT, check=True)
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
        workers = {}

        def ensure_worker(binary, queue, restart=False, offline=None):
            if queue in workers:
                if not restart:
                    return
                proc = workers[queue]
                if proc.poll() is not None:
                    raise ValueError(f"{queue} exited before restart")
                proc.kill()
                proc.wait(timeout=5)
            log = out / (queue + (".restart.log" if restart else ".log"))
            if offline is not None:
                offline()
            command = [binary, str(port), queue]
            if binary == APPROVAL:
                command.insert(2, "worker")
            workers[queue] = stack.enter_context(process(command, log))

        failed = 0
        for case in args.cases or CASES:
            if case == "nexus":
                stack.enter_context(nexus_endpoint(port, f"nexus-{tag}", out))
            paths, observed = [], []
            try:
                if case == "deployment":
                    deployment_pair(port, out, deployment, binaries["rust"], process,
                                    lambda queue, path: replay_rust(lifecycle, binaries["rust"], queue, path))
                    continue
                blood = blood_binary(case, binaries, lifecycle)
                for sdk, binary in (("blood", blood), ("rust", binaries["rust"])):
                    queue = f"parity-{sdk}-{binary.name}-{tag}"
                    if case in ("codec", "intercept"):
                        queue = f"parity-{case}-{sdk}-{tag}"
                    if case in ("reserve", "decline"):
                        queue = f"parity-reserve-{sdk}-{tag}"
                    if case == "approval-tie":
                        queue = f"parity-tie-{sdk}-{tag}"
                    ensure_worker(binary, queue)
                    path = out / f"{case}.{sdk}.json"
                    paths.append(path)
                    def restart(offline=None):
                        ensure_worker(binary, queue, restart=True, offline=offline)

                    observed.append(drive(port, queue, case, path, restart, rust=binaries["rust"]))
                    path.with_suffix(".observed.json").write_text(render(observed[-1]))
                    trace = normalize(json.loads(path.read_text()), args.strict_markers, restart=case == "heartbeat")
                    path.with_suffix(".trace.json").write_text(render(trace))
                first = [path.with_suffix(".first.json") for path in paths] if case == "continue" else []
                mode = "replay-zlib" if case == "codec" else "replay"
                for saved in [paths[0], *first[:1]]:
                    replay_blood(blood, saved, mode)
                    replay_blood_on_rust(lifecycle, binaries["rust"], saved)
                for saved in [paths[1], *first[1:]]:
                    replay_rust(lifecycle, binaries["rust"], queue, saved)
                    replay_blood(blood, saved, mode)
                compare(*observed)
                count = check(paths, args.strict_markers or case in HANDLERS, restart=case == "heartbeat",
                              decline=case == "decline")
                if first:
                    count += check(first, args.strict_markers)
                print(f"PASS  {case}: {count} history events and {len(observed[0])} observations, replayed both ways",
                      flush=True)
            except (ValueError, KeyError, sp.TimeoutExpired) as exc:
                print(f"FAIL  {case}: {exc}", file=sys.stderr, flush=True)
                failed += 1
        if failed:
            raise SystemExit(1)


def check_virtual(simulation, history, result, expect):
    attempts = [e["activityTaskStartedEventAttributes"]["attempt"] for e in history["events"]
                if "activityTaskStartedEventAttributes" in e]
    expect("virtual attempts", [simulation["attempt"]] if simulation["attempt"] else [], attempts)
    expect("virtual result", simulation["result"], result["result"])


def check_groups(history, rust, port, workflow_id, expect):
    # Older Temporal CLIs omit eventGroupMarkers. Keep the server's values for both replayers.
    raw = json.loads(sp.check_output([rust, str(port), workflow_id, "history"], timeout=15))
    for event, source in zip(history["events"], raw["events"], strict=True):
        if int(event["eventId"]) != source["event_id"]:
            raise ValueError("CLI and SDK history event IDs disagree")
        markers = source["event_group_markers"]
        if event.get("eventGroupMarkers", markers) != markers:
            raise ValueError("CLI and SDK event group markers disagree")
        if markers:
            event["eventGroupMarkers"] = markers
    timer = "EVENT_TYPE_TIMER_STARTED"
    activity = "EVENT_TYPE_ACTIVITY_TASK_SCHEDULED"
    commands = [(e["eventType"], e.get("eventGroupMarkers", [])) for e in history["events"]
                if e["eventType"] in (timer, activity) or e.get("eventGroupMarkers")]
    label = {"metadata": {"encoding": base64.b64encode(b"json/plain").decode()},
             "data": base64.b64encode(b'"Review"').decode()}
    review = {"label": {"id": "review", "label": label}}
    check = {"label": {"id": "check"}}
    expect("group scopes", commands, [(timer, []), (timer, [review]), (activity, [review, check]),
                                      (timer, [review]), (timer, [])])


if __name__ == "__main__":
    try:
        main()
    except (KeyError, ValueError) as error:
        sys.exit(str(error))
