"""Compare worker deployment routing under the same Blood client."""
from contextlib import ExitStack
import json
import subprocess as sp

from history import compare, normalize, render


ROUTES = {
    "current": ("stable", "PINNED"),
    "ramp": ("canary", "AUTO_UPGRADE"),
    "pinned": ("stable", "PINNED"),
}


def run(*args):
    proc = sp.run(args, capture_output=True, text=True, timeout=55)
    if proc.returncode:
        raise ValueError(f"{args}: {proc.stderr or proc.stdout}")
    return proc.stdout


def observe(history, queue, label, sdk):
    build, behavior = ROUTES[label]
    completions = [e["workflowTaskCompletedEventAttributes"] for e in history["events"]
                   if e["eventType"] == "EVENT_TYPE_WORKFLOW_TASK_COMPLETED"]
    if len(completions) < 2:
        raise ValueError(f"{label} did not run both workflow tasks")
    if sdk == "rust":
        metadata = completions[0]["sdkMetadata"]
        if (metadata["sdkName"], metadata["sdkVersion"]) != ("temporal-rust", "1.4.0"):
            raise ValueError(f"unexpected reference worker: {metadata}")
    for task in completions:
        version = task["deploymentVersion"]
        if (version["deploymentName"], task["workerDeploymentName"], version["buildId"],
                task["versioningBehavior"]) != (queue, queue, build, "VERSIONING_BEHAVIOR_" + behavior):
            raise ValueError(f"{label} routed incorrectly: {task}")
    trace = normalize(history)
    override = trace[0]["attributes"].get("versioningOverride")
    if label == "pinned":
        pinned = (override or {})["pinned"]
        if (pinned["version"] != {"deploymentName": queue, "buildId": build}
                or pinned["behavior"] != "PINNED_OVERRIDE_BEHAVIOR_PINNED"):
            raise ValueError(f"unexpected pinned override: {override}")
        pinned["version"]["deploymentName"] = "$deployment"
    elif override != ({"autoUpgrade": True} if label == "ramp" else None):
        raise ValueError(f"unexpected {label} override: {override}")
    expected = f"{label} on {build}"
    for event in ("ACTIVITY_TASK_COMPLETED", "WORKFLOW_EXECUTION_COMPLETED"):
        results = [e["attributes"]["result"]["payloads"][0]["data"]
                   for e in trace if e["event"] == event]
        if results != [expected]:
            raise ValueError(f"{label} {event} expected {expected!r}, got {results!r}")
    return trace, {"route": label, "result": results[0], "tasks": [
        {"build": task["deploymentVersion"]["buildId"], "behavior": task["versioningBehavior"]}
        for task in completions]}


def deployment_pair(port, out, blood, rust, process, replay_rust):
    traces, observations = [], []
    for sdk, binary in (("blood", blood), ("rust", rust)):
        queue = f"deployment-{sdk}-{out.name}"
        with ExitStack() as workers:
            for build in ("stable", "canary"):
                args = [binary, str(port), queue]
                if sdk == "rust":
                    args.append("deployment")
                workers.enter_context(process([*args, build], out / f"{queue}.{build}.log"))
            run(blood, str(port), queue)
        runs, versions = [], []
        for label in ROUTES:
            history = json.loads(run("temporal", "workflow", "show", "--address", f"127.0.0.1:{port}",
                                     "--workflow-id", f"{queue}-{label}", "-o", "json"))
            path = out / f"deployment-{label}.{sdk}.json"
            path.write_text(render(history))
            run(blood, "replay", path)
            if sdk == "rust":
                replay_rust(queue, path)
            trace, observed = observe(history, queue, label, sdk)
            path.with_suffix(".trace.json").write_text(render(trace))
            runs.extend(trace)
            versions.append(observed)
        (out / f"deployment.{sdk}.observed.json").write_text(render(versions))
        traces.append(runs)
        observations.append(versions)
    compare(*observations)
    compare(*traces)
    print(f"PASS  deployment: {len(traces[0])} history events and {len(ROUTES)} routes", flush=True)
