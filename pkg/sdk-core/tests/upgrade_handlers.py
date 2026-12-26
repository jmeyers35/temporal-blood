"""Replay an in-flight versionless Blood run, then issue new operations on it."""
import argparse
import json
import subprocess as sp
import time
import uuid
from pathlib import Path

from parity import ROOT, process, render, replay_blood


def upgrade(old, new, port, out):
    queue = f"upgrade-{out.name}"
    address = f"127.0.0.1:{port}"

    def workflow(*args):
        result = sp.run(["temporal", "workflow", *args, "--address", address,
                         "--workflow-id", queue, "--command-timeout", "16s", "-o", "json"],
                        capture_output=True, text=True, timeout=20)
        if result.returncode:
            raise ValueError(result.stderr)
        return json.loads(result.stdout or "null")

    with process([old, str(port), queue], out / "old.log"):
        workflow("start", "--task-queue", queue, "--type", "Counter", "--input", "5",
                 "--execution-timeout", "60s")
        workflow("signal", "--name", "delayed_add", "--input", "3")
        for _ in range(60):
            before = workflow("show")
            if any("timerStartedEventAttributes" in e for e in before["events"]):
                break
            time.sleep(.05)
        else:
            raise ValueError("old worker did not schedule a timer")
        (out / "pending.json").write_text(render(before))
        assert any(e.get("markerRecordedEventAttributes", {}).get("markerName") == "blood-signal-owner"
                   for e in before["events"]), "expected a versionless Blood worker"
    replay_blood(new, out / "pending.json")
    with process([new, str(port), queue], out / "new.log"):
        for _ in range(60):
            if workflow("query", "--type", "count", "--input", "0")["queryResult"] == [8]:
                break
            time.sleep(.05)
        else:
            raise ValueError("new worker did not restore signal state")
        result = workflow("update", "execute", "--name", "deposit", "--input", "10")
        assert result["result"] == 18
        workflow("signal", "--name", "finish", "--input", '"done"')
        assert workflow("result")["result"] == 18
        history = workflow("show")
        saved = out / "completed.json"
        saved.write_text(render(history))
        events = history["events"]
        assert not any("workflowTaskFailedEventAttributes" in e for e in events)
        assert [e["markerRecordedEventAttributes"]["markerName"] for e in events
                if "markerRecordedEventAttributes" in e] == ["blood-signal-owner", "blood-signal", "blood-update"]
        replay_blood(old, saved)
        replay_blood(new, saved)
        print(f"PASS  old → new worker, retained marker protocol, replayed on both versions: {out}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("old", type=Path)
    parser.add_argument("--port", type=int, default=19761)
    parser.add_argument("--use-running-server", action="store_true")
    args = parser.parse_args()
    directory = ROOT / "bin" / "upgrade" / uuid.uuid4().hex[:12]
    directory.mkdir(parents=True)
    if args.use_running_server:
        upgrade(args.old.resolve(), ROOT / "bin/shop", args.port, directory)
        raise SystemExit(0)
    log = directory / "server.log"
    with process(["temporal", "server", "start-dev", "--headless", "--ip", "127.0.0.1",
                  "--port", str(args.port)], log) as server:
        for _ in range(100):
            if server.poll() is not None:
                raise ValueError(log.read_text())
            if "Temporal Server:" in log.read_text():
                break
            time.sleep(.1)
        else:
            raise ValueError("dev server did not start")
        upgrade(args.old.resolve(), ROOT / "bin/shop", args.port, directory)
