"""One generated trial. Ephyra calls this again on each shrink candidate."""
import json
import os
from pathlib import Path
import subprocess as sp
import sys
import uuid

from parity import ROOT, process, replay_blood, replay_blood_on_rust


def trial(prefix, skip, pattern, retry):
    port = os.environ["TEMPORAL_PORT"]
    blood = Path(os.getenv("STREAMS_WORKER", ROOT / "bin/streams")).resolve()
    rust = ROOT / "bin/rust/release/counter-interop"
    out = ROOT / "bin/ephyra" / uuid.uuid4().hex[:12]
    out.mkdir(parents=True)
    case = [prefix, skip, pattern, retry]
    print(f"Ids {case} -> {out}", flush=True)
    (out / "case.json").write_text(json.dumps(case))
    observations = []
    for sdk, binary in (("blood", blood), ("rust", rust)):
        queue = f"ids-{out.name}-{sdk}"
        history = out / f"{sdk}.json"

        def call(*args):
            data = sp.check_output(["temporal", "workflow", *args, "--address", f"127.0.0.1:{port}",
                                    "--workflow-id", queue, "--command-timeout", "6s", "-o", "json"],
                                   timeout=9)
            return json.loads(data or b"null")

        with process([binary, port, queue], out / f"{sdk}.log"):
            call("start", "--type", "Ids", "--task-queue", queue, "--input", "0",
                 "--execution-timeout", "30s")
            try:
                for i in range(prefix + 1):
                    call("signal", "--name", "draw", "--input", str(i if i < prefix else skip))
                event = [e for e in call("show")["events"] if "workflowExecutionSignaledEventAttributes" in e][-1]
                update_id = ("s", "u", "credit-", "s/ü/")[pattern] + str(event["eventId"])
                results = [call("update", "execute", "--name", "issue", "--input", str(skip),
                                "--update-id", update_id)["result"] for _ in range(2 if retry else 1)]
                call("signal", "--name", "finish", "--input", "0")
                observations.append((results, call("result")["result"]))
            finally:
                history.write_text(json.dumps(call("show"), indent=2))
        (out / f"{sdk}.observed.json").write_text(json.dumps(observations[-1]))
    expected = ([True] * (2 if retry else 1), prefix + 4)
    if observations != [expected, expected]:
        raise ValueError(f"Blood/Rust {observations}, expected {expected}")
    for history in (out / "blood.json", out / "rust.json"):
        replay_blood(blood, history)
        replay_blood_on_rust(ROOT / "bin/lifecycle", rust, history)


if __name__ == "__main__":
    trial(*map(int, sys.argv[1:4]), sys.argv[4] == "true")
