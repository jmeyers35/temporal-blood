"""Check dispatch on a single Temporal matching partition with a known backlog."""
from datetime import datetime
import json
from pathlib import Path
import subprocess
import sys
import time
import uuid


def temporal(port, *args):
    return json.loads(subprocess.check_output([
        "temporal", *args, "--address", f"127.0.0.1:{port}", "--command-timeout", "3s", "-o", "json"
    ]))


def run(port, mode):
    queue = f"rates-{uuid.uuid4()}"
    batch = ["bin/rates", port, queue]
    subprocess.run([*batch, "start"], check=True, timeout=10)
    for _ in range(50):
        info = temporal(port, "task-queue", "describe", "--task-queue", queue, "--task-queue-type", "activity")
        if any(s.get("approximateBacklogCount") == 16 for s in info["stats"]):
            break
        time.sleep(.1)
    else:
        raise AssertionError(info)

    logs = {name: Path(f"bin/rates-{mode}-{name}.log") for name in ("slow", "fast")}
    workers = []
    try:
        for name, path in logs.items():
            with path.open("w") as log:
                workers.append(subprocess.Popen([*batch, mode, name], stderr=log))
        for _ in range(200):
            records = {name: path.read_text().splitlines() for name, path in logs.items()}
            if sum(lines.count("done") for lines in records.values()) == 16:
                break
            assert all(w.poll() is None for w in workers), records
            time.sleep(.05)
        else:
            raise AssertionError(records)
        for w in workers:
            w.terminate()
        for w in workers:
            code = w.wait(timeout=5)
            assert code == 0, records
    finally:
        for w in workers:
            if w.poll() is None:
                w.kill()
                w.wait()

    subprocess.run([*batch, "finish"], check=True, timeout=10)
    events = temporal(port, "workflow", "show", "--workflow-id", queue)["events"]
    assert "workflowExecutionCompletedEventAttributes" in events[-1], events[-1]
    starts = {name: [] for name in logs}
    for event in events:
        if task := event.get("activityTaskStartedEventAttributes"):
            assert task["attempt"] == 1, task
            second, _, fraction = event["eventTime"].removesuffix("Z").partition(".")
            ts = datetime.fromisoformat(second + "+00:00").timestamp() + float("0." + fraction)
            starts[task["identity"]].append(ts)
    assert sum(map(len, starts.values())) == 16, starts
    assert sum("activityTaskCompletedEventAttributes" in e for e in events) == 16
    receipts = {}
    for name, lines in records.items():
        assert not any(line.startswith("error") for line in lines), lines
        receipts[name] = times(lines, "receive")
        assert len(receipts[name]) == len(starts[name]) > 0, records
    if mode == "worker":
        for name, rate in [("slow", 2), ("fast", 4)]:
            polls = sorted(times(records[name], "poll"))
            assert all(b - a > .75 / rate for a, b in zip(polls, polls[1:])), polls
            for samples in [polls, receipts[name], starts[name]]:
                assert len(samples) >= 4, samples
                check_span(samples, (len(samples) - 1) / rate)
    else:
        for source in [starts, receipts]:
            samples = sorted(source["slow"] + source["fast"])
            if mode == "queue":
                check_span(samples[5:], 10 / 4)
            else:
                assert samples[-1] - samples[0] < 1, samples
    print(f"PASS  {mode}  activity starts {list(map(len, starts.values()))}")


def times(lines, tag):
    return [int(line.split()[1]) / 1e9 for line in lines if line.startswith(tag + " ")]


def check_span(samples, expected):
    elapsed = max(samples) - min(samples)
    assert abs(elapsed - expected) < .4, (elapsed, expected, samples)


def cancel_during_connect(port):
    log = Path("bin/rates-cancel.log")
    with log.open("w") as output:
        worker = subprocess.Popen(["bin/rates", port, f"cancel-{uuid.uuid4()}", "cancel", "slow"], stderr=output)
    try:
        for _ in range(100):
            if "connecting" in log.read_text():
                break
            assert worker.poll() is None, log.read_text()
            time.sleep(.02)
        else:
            raise AssertionError(log.read_text())
        worker.terminate()
        assert worker.wait(timeout=6) == 0, log.read_text()
    finally:
        if worker.poll() is None:
            worker.kill()
            worker.wait()
    assert not times(log.read_text().splitlines(), "poll"), log.read_text()
    print("PASS  shutdown during connection setup starts no polls")


if __name__ == "__main__":
    Path("bin").mkdir(exist_ok=True)
    subprocess.run(["blood", "build", "--dev", "rates.main", "-o", "bin/rates"], check=True)
    for mode in ("queue", "control", "worker"):
        run(sys.argv[1], mode)
    cancel_during_connect(sys.argv[1])
