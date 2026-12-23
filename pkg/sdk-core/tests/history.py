"""Compare Temporal CLI histories while preserving operation order and causal references."""
import base64
import difflib
import json
import zlib

# Only the deliberate crash scenario can admit a sticky timeout, checked below.
INFRA = {"WORKFLOW_TASK_SCHEDULED", "WORKFLOW_TASK_STARTED", "WORKFLOW_TASK_COMPLETED"}
VOLATILE = {
    "identity", "requestId", "originalExecutionRunId", "firstExecutionRunId",
    "workflowExecutionExpirationTime", "workflowTaskCompletedEventId", "workerVersion",
    "workerVersionStamp", "acceptedRequestSequencingEventId", "acceptedRequestMessageId",
    "clock", "workerDeploymentVersion", "lastWorkerDeploymentVersion", "buildIdRedirectCounter",
}
ALIASES = {"timerId": "timer", "activityId": "activity", "updateId": "update",
           "protocolInstanceId": "update"}


def normalize(history, strict=False, *, restart=False):
    """Canonicalize only service attributes. User JSON stays opaque to field filtering."""
    events = history["events"]
    if not events or events[0]["eventType"] != "EVENT_TYPE_WORKFLOW_EXECUTION_STARTED":
        raise ValueError("expected a complete history beginning at WorkflowExecutionStarted")
    start = events[0]["workflowExecutionStartedEventAttributes"]
    workflow_id = start["workflowId"]
    queue = start["taskQueue"]["name"]
    aliases, references, trace = {}, {}, []
    runs = {start[k]: "$run" for k in ("originalExecutionRunId", "firstExecutionRunId") if start.get(k)}

    nexus_requests, nexus_ids = {}, {}
    signals, completed_signals = set(), set()
    sticky_expired = False

    def canonical(obj, key=""):
        if isinstance(obj, list):
            return [canonical(item) for item in obj]
        if isinstance(obj, dict):
            if key in ("fields", "indexedFields", "details") and "payloads" not in obj:
                # Map keys belong to the application, even keys named "identity" or "runId".
                return {k: canonical(v) for k, v in obj.items()}
            if "metadata" in obj and "encoding" in obj["metadata"]:
                encoding = base64.b64decode(obj["metadata"]["encoding"])
                if encoding == b"binary/zlib":
                    try:
                        stream = zlib.decompressobj()
                        data = stream.decompress(base64.b64decode(obj["data"]), 16_777_217)
                    except zlib.error as error:
                        raise ValueError("invalid compressed payload") from error
                    if not stream.eof or stream.unused_data or len(data) > 16_777_216:
                        raise ValueError("incomplete or oversized compressed payload")
                    return dict(obj, data=base64.b64encode(data).decode())
                if encoding == b"json/plain":
                    return dict(obj, data=json.loads(base64.b64decode(obj["data"])))
                return obj
            return {k: canonical(v, k) for k, v in obj.items() if k not in VOLATILE}
        if key.endswith("EventId") and str(obj) != "0":
            if str(obj) not in references:
                raise ValueError(f"{key} points to absent event {obj}")
            return references[str(obj)]
        if key in ("operationToken", "operationId", "workflowId") and obj in nexus_ids:
            return nexus_ids[obj]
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
    for index, event in enumerate(events):
        current = int(event["eventId"])
        if current <= previous:
            raise ValueError(f"out-of-order event ID {current}")
        previous = current
        name = event["eventType"].removeprefix("EVENT_TYPE_")
        if name in INFRA:
            continue
        if name == "WORKFLOW_TASK_TIMED_OUT" and restart and not sticky_expired and 0 < index < len(events)-1:
            timeout = event["workflowTaskTimedOutEventAttributes"]
            prev, following = events[index-1], events[index+1]
            def queue_kind(e):
                return e.get("workflowTaskScheduledEventAttributes", {}).get("taskQueue", {}).get("kind")
            if (timeout.get("timeoutType") == "TIMEOUT_TYPE_SCHEDULE_TO_START"
                    and timeout.get("scheduledEventId") == prev["eventId"]
                    and queue_kind(prev) == "TASK_QUEUE_KIND_STICKY"
                    and queue_kind(following) == "TASK_QUEUE_KIND_NORMAL"):
                sticky_expired = True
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
        if name == "WORKFLOW_EXECUTION_SIGNALED":
            signals.add(current)
        if not strict and name == "MARKER_RECORDED" and attrs["markerName"] in ("blood-signal-owner", "blood-signal"):
            owner = canonical(attrs["details"]["id"])["payloads"][0]["data"]
            if type(owner) is not int or owner not in signals or owner in completed_signals:
                raise ValueError("invalid Blood signal owner")
            if attrs["markerName"] == "blood-signal":
                if not attrs["details"]["result"]["payloads"]:
                    raise ValueError("missing signal result")
                completed_signals.add(owner)
            continue
        if (name == "NEXUS_OPERATION_SCHEDULED" and attrs["service"] == "Shop"
                and attrs["endpoint"].startswith("nexus-") and attrs["operation"] in ("Prepare", "Hold")):
            nexus_requests[str(current)] = attrs["requestId"]
        if name == "NEXUS_OPERATION_STARTED" and attrs["scheduledEventId"] in nexus_requests:
            # Only alias this fixture's generated IDs after checking the request, token and link.
            scheduled = attrs["scheduledEventId"]
            request = nexus_requests[scheduled]
            workflow = "shop-" + request
            token = attrs["operationToken"]
            padded = token + "=" * (-len(token) % 4)
            decoded = json.loads(base64.b64decode(padded, altchars=b"-_", validate=True))
            link, = event["links"]
            target = link["workflowEvent"]
            run = target["runId"]
            if (not request or attrs["requestId"] != request or attrs["operationId"] != token
                    or decoded != {"ns": "default", "wid": workflow, "t": 1}
                    or target["namespace"] != "default" or target["workflowId"] != workflow
                    or target["eventRef"] != {"eventType": "EVENT_TYPE_WORKFLOW_EXECUTION_STARTED", "eventId": "1"}
                    or not run or run in runs or token in nexus_ids):
                raise ValueError("inconsistent Nexus operation link")
            alias = f"$nexus-{references[scheduled]}"
            runs[run] = alias + "-run"
            nexus_ids[token] = alias + "-token"
            nexus_ids[workflow] = alias + "-workflow"
        if name == "CHILD_WORKFLOW_EXECUTION_STARTED":
            run = attrs["workflowExecution"]["runId"]
            if not run or run in runs:
                raise ValueError("invalid child run ID")
            runs[run] = f"$child-{len(trace) + 1}"
        row = canonical(attrs)
        # A retried Activity records its previous failure on the start event.
        # Apply the same SDK source normalization as terminal failures.
        for field in ("failure", "lastFailure"):
            failure = row.get(field)
            while failure:
                if failure.get("source") == "Blood":
                    del failure["source"]
                failure = failure.get("cause")
        if name == "MARKER_RECORDED" and row["markerName"] == "core_local_activity":
            meta = row["details"]["data"]["payloads"][0]["data"]
            for field in ("complete_time", "original_schedule_time"):
                if meta.get(field) is not None:
                    stamp = meta[field]
                    if stamp["seconds"] <= 0 or not 0 <= stamp.get("nanos", 0) < 1_000_000_000:
                        raise ValueError("invalid local activity timestamp")
                    meta[field] = "$timestamp"
        if name == "WORKFLOW_EXECUTION_CONTINUED_AS_NEW" and row.get("newExecutionRunId"):
            row["newExecutionRunId"] = "$next"
        if name == "WORKFLOW_EXECUTION_STARTED" and row.get("continuedExecutionRunId"):
            row["continuedExecutionRunId"] = "$previous"
            # Server minimum-interval throttling is measured from the first run's start.
            # Compare the requested backoff on the previous close instead.
            row.pop("firstWorkflowTaskBackoff", None)
            for point in row.get("prevAutoResetPoints", {}).get("points", []):
                for key in ("buildId", "createTime", "expireTime"):
                    point.pop(key, None)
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
