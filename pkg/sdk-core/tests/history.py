"""Compare Temporal CLI histories while preserving operation order and causal references."""
import base64
import difflib
import json

# Never hide a workflow task failure, timeout, or unrecognized event.
INFRA = {"WORKFLOW_TASK_SCHEDULED", "WORKFLOW_TASK_STARTED", "WORKFLOW_TASK_COMPLETED"}
VOLATILE = {
    "identity", "requestId", "originalExecutionRunId", "firstExecutionRunId",
    "workflowExecutionExpirationTime", "workflowTaskCompletedEventId", "workerVersion",
    "workerVersionStamp", "acceptedRequestSequencingEventId", "acceptedRequestMessageId",
    "clock", "workerDeploymentVersion", "lastWorkerDeploymentVersion", "buildIdRedirectCounter",
}
ALIASES = {"timerId": "timer", "activityId": "activity", "updateId": "update",
           "protocolInstanceId": "update"}


def normalize(history, strict=False):
    """Canonicalize only service attributes. User JSON stays opaque to field filtering."""
    events = history["events"]
    if not events or events[0]["eventType"] != "EVENT_TYPE_WORKFLOW_EXECUTION_STARTED":
        raise ValueError("expected a complete history beginning at WorkflowExecutionStarted")
    start = events[0]["workflowExecutionStartedEventAttributes"]
    workflow_id = start["workflowId"]
    queue = start["taskQueue"]["name"]
    aliases, references, trace = {}, {}, []
    runs = {start[k]: "$run" for k in ("originalExecutionRunId", "firstExecutionRunId") if start.get(k)}

    def canonical(obj, key=""):
        if isinstance(obj, list):
            return [canonical(item) for item in obj]
        if isinstance(obj, dict):
            if key in ("fields", "indexedFields", "details") and "payloads" not in obj:
                # Map keys belong to the application, even keys named "identity" or "runId".
                return {k: canonical(v) for k, v in obj.items()}
            if "metadata" in obj and "encoding" in obj["metadata"]:
                if base64.b64decode(obj["metadata"]["encoding"]) == b"json/plain":
                    return dict(obj, data=json.loads(base64.b64decode(obj["data"])))
                return obj
            return {k: canonical(v, k) for k, v in obj.items() if k not in VOLATILE}
        if key.endswith("EventId") and str(obj) != "0":
            if str(obj) not in references:
                raise ValueError(f"{key} points to absent event {obj}")
            return references[str(obj)]
        if key == "runId":
            return runs.get(obj, obj)
        if key == "workflowId" and (obj == workflow_id or obj.startswith(workflow_id + "-")):
            return "$workflow" + obj[len(workflow_id):]
        if key == "name" and obj == queue:
            return "$queue"
        if key in ALIASES:
            group = ALIASES[key]
            if group in ("activity", "timer") and not obj.removeprefix(group + "-").isdecimal():
                return obj
            ids = aliases.setdefault(group, {})
            return ids.setdefault(obj, f"{group}-{len(ids) + 1}")
        return obj

    previous = 0
    for event in events:
        current = int(event["eventId"])
        if current <= previous:
            raise ValueError(f"out-of-order event ID {current}")
        previous = current
        name = event["eventType"].removeprefix("EVENT_TYPE_")
        if name in INFRA:
            continue
        if name in {"WORKFLOW_TASK_FAILED", "WORKFLOW_TASK_TIMED_OUT"}:
            raise ValueError(f"unexpected {name} at event {event['eventId']}")
        attrs, = [v for k, v in event.items() if k.endswith("EventAttributes")]
        if not strict and name == "MARKER_RECORDED" and attrs["markerName"] == "blood-update":
            # Only skip ownership bookkeeping for a known, accepted update.
            owner = canonical(attrs["details"]["id"])["payloads"][0]["data"]
            if owner not in aliases.get("update", {}):
                raise ValueError("orphaned Blood update marker")
            continue
        if name == "CHILD_WORKFLOW_EXECUTION_STARTED":
            run = attrs["workflowExecution"]["runId"]
            if not run or run in runs:
                raise ValueError("invalid child run ID")
            runs[run] = f"$child-{len(trace) + 1}"
        row = canonical(attrs)
        if event.get("links"):
            row["links"] = canonical(event["links"])
        references[str(event["eventId"])] = len(trace) + 1
        trace.append({"event": name, "attributes": row})
    if trace[-1]["event"] not in {"WORKFLOW_EXECUTION_" + suffix for suffix in
                                   ("COMPLETED", "FAILED", "CANCELED", "TERMINATED", "TIMED_OUT", "CONTINUED_AS_NEW")}:
        raise ValueError("incomplete workflow history")
    return trace


def render(value):
    return json.dumps(value, indent=2, sort_keys=True, allow_nan=False) + "\n"


def compare(left, right):
    # JSON text keeps booleans distinct from numbers and canonicalizes object key order.
    if render(left) == render(right):
        return
    index = next((i for i, (a, b) in enumerate(zip(left, right)) if render(a) != render(b)),
                 min(len(left), len(right)))
    diff = difflib.unified_diff(render(left).splitlines(), render(right).splitlines(),
                                fromfile="blood", tofile="rust", lineterm="")
    raise ValueError(f"first difference at semantic event {index + 1}\n" + "\n".join(diff))
