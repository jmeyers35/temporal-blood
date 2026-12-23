"""Optional third worker and replayer for parity.py's Counter applications."""
import argparse
import asyncio
import json
from pathlib import Path

from temporalio import workflow
from temporalio.client import Client, WorkflowHistory
from temporalio.exceptions import ApplicationError
from temporalio.worker import Replayer, Worker


@workflow.defn
class Counter:
    def __init__(self):
        self.value = 0
        self.done = False

    @workflow.run
    async def run(self, value: int) -> int:
        self.value += value
        await workflow.wait_condition(lambda: self.done or self.value >= 100)
        await workflow.wait_condition(workflow.all_handlers_finished)
        return self.value

    @workflow.query
    def count(self, unused: int) -> int:
        return self.value

    @workflow.signal
    def add(self, delta: int):
        self.value += delta

    @workflow.signal
    async def delayed_add(self, delta: int):
        await asyncio.sleep(1)
        self.value += delta

    @workflow.signal
    def finish(self, reason: str):
        self.done = True

    @workflow.update
    async def deposit(self, amount: int) -> int:
        await asyncio.sleep(2)
        self.value += amount
        return self.value

    @deposit.validator
    def validate_deposit(self, amount: int):
        if amount <= 0:
            raise ValueError("deposit must be positive")

    @workflow.update
    async def reserve(self, amount: int) -> int:
        self.value += amount
        await asyncio.sleep(4 if amount == 10 else 1)
        if amount == 10:
            await asyncio.sleep(1)
        if amount < 0:
            raise ApplicationError("reservation declined", type="BloodError", non_retryable=True)
        self.value += 1
        return self.value


def live(reference, port):
    import sys
    import time
    import uuid
    from contextlib import ExitStack
    from parity import ROOT, drive, process, render, compare, check, replay_blood, normalize

    out = ROOT / "bin" / "python" / uuid.uuid4().hex[:12]
    out.mkdir(parents=True)
    print(f"Python histories: {out}", flush=True)
    log = out / "server.log"
    with ExitStack() as stack:
        server = stack.enter_context(process(["temporal", "server", "start-dev", "--headless",
                                              "--ip", "127.0.0.1", "--port", str(port)], log))
        for _ in range(100):
            if server.poll() is not None:
                raise ValueError(log.read_text())
            if "Temporal Server:" in log.read_text():
                break
            time.sleep(.1)
        else:
            raise ValueError("dev server did not start")
        for case in ("deposit", "overlap", "async-signal", "reserve", "decline"):
            queue = f"py-{case}-{out.name}"
            path = out / f"{case}.python.json"
            worker = [sys.executable, Path(__file__).resolve(), "--worker", str(port), queue]
            running = stack.enter_context(process(worker, out / f"{queue}.log"))

            def restart():
                nonlocal running
                running.kill()
                running.wait(timeout=5)
                running = stack.enter_context(process(worker, out / f"{queue}.restart.log"))

            observed = drive(port, queue, case, path, restart)
            path.with_suffix(".observed.json").write_text(render(observed))
            compare(json.loads((reference / f"{case}.blood.observed.json").read_text()), observed)
            blood = reference / f"{case}.blood.json"
            if case == "decline":
                # Python adds a traceback. Require the real handler frame,
                # and compare the full exception including its type and flags.
                expected = normalize(json.loads(blood.read_text()), True)
                actual = normalize(json.loads(path.read_text()), True)
                def failure(events):
                    row, = [e for e in events if e["event"] == "WORKFLOW_EXECUTION_UPDATE_COMPLETED"]
                    return row["attributes"]["outcome"]["failure"]
                stack_trace = failure(actual)["stackTrace"]
                if "python_handlers.py" not in stack_trace or "in reserve" not in stack_trace:
                    raise ValueError("missing Python reservation traceback")
                failure(expected)["stackTrace"] = stack_trace
                compare(expected, actual)
            else:
                check([blood, path], True)
            replay_blood(ROOT / "bin/shop", path)
            print(f"PASS  Python and Blood {case}, Python history replayed in Blood", flush=True)


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--worker", nargs=2, metavar=("PORT", "QUEUE"))
    parser.add_argument("--live", type=Path, help="compare against a saved Blood parity run")
    parser.add_argument("--port", type=int, default=19770)
    parser.add_argument("paths", nargs="*", type=Path)
    args = parser.parse_args()
    if args.worker:
        port, queue = args.worker
        client = await Client.connect(f"127.0.0.1:{port}")
        await Worker(client, task_queue=queue, workflows=[Counter], max_cached_workflows=0).run()
    elif args.live:
        live(args.live, args.port)
    elif args.paths:
        replayer = Replayer(workflows=[Counter])
        for path in args.paths:
            data = json.loads(path.read_text())
            wid = data["events"][0]["workflowExecutionStartedEventAttributes"]["workflowId"]
            await replayer.replay_workflow(WorkflowHistory.from_json(wid, data))
            print(f"PASS  Python replay {path.name}")
    else:
        parser.error("pass CLI histories or --worker PORT QUEUE")


if __name__ == "__main__":
    asyncio.run(main())
