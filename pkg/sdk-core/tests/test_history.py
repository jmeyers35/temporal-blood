import base64
import json
import unittest
import zlib
from copy import deepcopy

from history import compare, normalize
from parity import check_approval


def event(index, name, **attrs):
    return {"eventType": "EVENT_TYPE_" + name, "eventId": str(index),
            "workflowExecutionStartedEventAttributes" if index == 1 else "testEventAttributes": attrs}


def payload(data):
    return {"metadata": {"encoding": "anNvbi9wbGFpbg=="},
            "data": base64.b64encode(json.dumps(data).encode()).decode()}


def history(worker, timer, data):
    return {"events": [
        event(1, "WORKFLOW_EXECUTION_STARTED", workflowId=worker, identity=worker, taskQueue={"name": worker}),
        event(2, "WORKFLOW_TASK_SCHEDULED"),
        event(3, "TIMER_STARTED", timerId=timer, startToFireTimeout="1s"),
        event(4, "TIMER_FIRED", timerId=timer, startedEventId="3"),
        event(5, "WORKFLOW_EXECUTION_COMPLETED", result={"payloads": [payload(data)]}),
    ]}


class Comparison(unittest.TestCase):
    def test_payloads_key_preserves_sibling_application_entries(self):
        def mapped(field, key, value):
            raw = history("blood", "1", 0)
            start = raw["events"][0]["workflowExecutionStartedEventAttributes"]
            entries = {"payloads": payload("fixed"), key: payload(value)}
            if field == "details":
                details = {k: {"payloads": [v]} for k, v in entries.items()}
                raw["events"][1] = event(2, "MARKER_RECORDED", markerName="custom", details=details)
            else:
                parent = "header" if field == "fields" else "searchAttributes"
                start[parent] = {field: entries}
            return normalize(raw)

        for field in ("fields", "indexedFields", "details"):
            for key in ("identity", "requestId"):
                with self.subTest(field=field, key=key):
                    with self.assertRaisesRegex(ValueError, "first difference"):
                        compare(mapped(field, key, 1), mapped(field, key, 2))

    def test_service_identity_is_ignored(self):
        raw = history("blood", "1", 0)
        other = deepcopy(raw)
        other["events"][0]["workflowExecutionStartedEventAttributes"]["identity"] = "rust"
        compare(normalize(raw), normalize(other))

    def test_retry_keeps_failure_details_attempt_and_policy(self):
        raw = history("blood", "1", {"source": "Blood"})
        raw["events"][2] = event(3, "ACTIVITY_TASK_SCHEDULED", activityId="activity-1",
                                 retryPolicy={"initialInterval": "0.500s", "maximumAttempts": 4})
        raw["events"][3] = event(4, "ACTIVITY_TASK_STARTED", scheduledEventId="3", attempt=2,
                                 lastFailure={"source": "Blood", "message": "mailbox busy",
                                              "applicationFailureInfo": {"type": "Unavailable",
                                                                         "details": {"payloads": [payload(1)]}}})
        other = deepcopy(raw)
        del other["events"][3]["testEventAttributes"]["lastFailure"]["source"]
        compare(normalize(raw), normalize(other))
        for index, path, changed in [
            (2, "retryPolicy.initialInterval", "1s"),
            (2, "retryPolicy.maximumAttempts", 1),
            (3, "attempt", 3),
            (3, "lastFailure.message", "another cause"),
            (3, "lastFailure.source", "unknown"),
            (3, "lastFailure.applicationFailureInfo.type", "Other"),
            (3, "lastFailure.applicationFailureInfo.details.payloads", [payload(2)]),
            (3, "lastFailure.applicationFailureInfo.nonRetryable", True),
        ]:
            with self.subTest(path=path):
                altered = deepcopy(other)
                attrs = altered["events"][index]["testEventAttributes"]
                *keys, key = path.split(".")
                for part in keys:
                    attrs = attrs[part]
                attrs[key] = changed
                with self.assertRaisesRegex(ValueError, "first difference"):
                    compare(normalize(raw), normalize(altered))

    def test_tie_requires_both_events_before_the_same_workflow_task(self):
        def expect(label, actual, expected):
            if actual != expected:
                raise ValueError(label)

        events = ["TIMER_STARTED", "TIMER_FIRED", "WORKFLOW_TASK_SCHEDULED",
                  "WORKFLOW_EXECUTION_SIGNALED", "WORKFLOW_TASK_STARTED"]
        check_approval("approval-tie", events, {}, expect)
        events.insert(3, "WORKFLOW_TASK_STARTED")
        with self.assertRaisesRegex(ValueError, "one activation"):
            check_approval("approval-tie", events, {}, expect)
        with self.assertRaisesRegex(ValueError, "reminders"):
            check_approval("approval-tie", events + ["ACTIVITY_TASK_SCHEDULED"], {}, expect)

    def test_crash_allows_only_a_sticky_requeue(self):
        raw = history("blood", "1", 1)
        def scheduled(index, kind):
            return {"eventId": str(index), "eventType": "EVENT_TYPE_WORKFLOW_TASK_SCHEDULED",
                    "workflowTaskScheduledEventAttributes": {"taskQueue": {"kind": "TASK_QUEUE_KIND_" + kind}}}
        timeout = {"timeoutType": "TIMEOUT_TYPE_SCHEDULE_TO_START", "scheduledEventId": "2"}
        raw["events"][1:4] = [scheduled(2, "STICKY"), {
            "eventId": "3", "eventType": "EVENT_TYPE_WORKFLOW_TASK_TIMED_OUT",
            "workflowTaskTimedOutEventAttributes": timeout}, scheduled(4, "NORMAL")]
        with self.assertRaisesRegex(ValueError, "TIMED_OUT"):
            normalize(raw)
        self.assertEqual(len(normalize(raw, restart=True)), 2)
        for field, changed in (("scheduledEventId", "1"), ("timeoutType", "TIMEOUT_TYPE_START_TO_CLOSE")):
            original = timeout[field]
            timeout[field] = changed
            with self.assertRaisesRegex(ValueError, "TIMED_OUT"):
                normalize(raw, restart=True)
            timeout[field] = original
        raw["events"][3] = scheduled(4, "STICKY")
        with self.assertRaisesRegex(ValueError, "TIMED_OUT"):
            normalize(raw, restart=True)

    def test_markers_are_part_of_the_comparison(self):
        raw = history("blood", "1", 1)
        other = deepcopy(raw)
        other["events"][1] = event(2, "MARKER_RECORDED", markerName="core_patch")
        with self.assertRaisesRegex(ValueError, "first difference"):
            compare(normalize(raw), normalize(other))

    def test_compression_level_is_irrelevant_but_corruption_fails(self):
        def compressed(data):
            raw = history("blood", "1", 1)
            payload = raw["events"][-1]["testEventAttributes"]["result"]["payloads"][0]
            payload["metadata"]["encoding"] = base64.b64encode(b"binary/zlib").decode()
            payload["data"] = base64.b64encode(data).decode()
            return normalize(raw)
        data = zlib.compress(b"test", 1)
        compare(compressed(data), compressed(zlib.compress(b"test", 9)))
        for invalid in (data[:-1], data + b"x", b"corrupt"):
            with self.assertRaisesRegex(ValueError, "compressed payload"):
                compressed(invalid)

    def test_infrastructure_does_not_change_semantics(self):
        left = history("blood", "2", {"a": 1, "b": 2})
        right = history("rust", "1", {"b": 2, "a": 1})
        right["events"].pop(1)
        compare(normalize(left), normalize(right))

    def test_detects_payload_duration_cancellation_and_reference_drift(self):
        raw = history("blood", "1", {"identity": True})
        for index, field, value in [(2, "startToFireTimeout", "2s"), (3, "startedEventId", "1"),
                                    (3, "timerId", "wrong"), (3, "timerId", "timer-1"),
                                    (3, "eventType", "EVENT_TYPE_TIMER_CANCELED")]:
            altered = deepcopy(raw)
            row = altered["events"][index]
            (row if field == "eventType" else row["testEventAttributes"])[field] = value
            with self.assertRaisesRegex(ValueError, "first difference"):
                compare(normalize(raw), normalize(altered))
        with self.assertRaisesRegex(ValueError, "first difference"):
            compare(normalize(raw), normalize(history("rust", "1", {"identity": 1})))

    def test_cancellation_must_target_the_same_child_run(self):
        def child(run):
            raw = history("workflow", "1", 0)
            raw["events"][2] = event(3, "CHILD_WORKFLOW_EXECUTION_STARTED",
                                     workflowExecution={"workflowId": "review", "runId": run})
            raw["events"][3] = event(4, "REQUEST_CANCEL_EXTERNAL_WORKFLOW_EXECUTION_INITIATED",
                                     workflowExecution={"workflowId": "review", "runId": run})
            return raw
        ref, other = child("actual-a"), child("actual-b")
        compare(normalize(ref), normalize(other))
        target = other["events"][3]["testEventAttributes"]["workflowExecution"]
        target["runId"] = "unrelated"
        with self.assertRaisesRegex(ValueError, "first difference"):
            compare(normalize(ref), normalize(other))
        del target["runId"]
        with self.assertRaisesRegex(ValueError, "first difference"):
            compare(normalize(ref), normalize(other))

    def test_nexus_token_must_match_the_callback_workflow_and_cancellation(self):
        def operation(request):
            raw = history("workflow", "1", 0)
            workflow = "shop-" + request
            data = json.dumps({"ns": "default", "wid": workflow, "t": 1})
            token = base64.urlsafe_b64encode(data.encode()).decode().rstrip("=")
            raw["events"][2] = event(3, "NEXUS_OPERATION_SCHEDULED", endpoint="nexus-test",
                                     service="Shop", operation="Hold", requestId=request)
            started = event(4, "NEXUS_OPERATION_STARTED", scheduledEventId="3", requestId=request,
                            operationId=token, operationToken=token)
            started["links"] = [{"workflowEvent": {
                "workflowId": workflow, "runId": "run-" + request, "namespace": "default",
                "eventRef": {"eventId": "1", "eventType": "EVENT_TYPE_WORKFLOW_EXECUTION_STARTED"},
            }}]
            raw["events"][3] = started
            raw["events"][-1]["eventId"] = "6"
            raw["events"].insert(4, event(5, "NEXUS_OPERATION_CANCELED", scheduledEventId="3",
                                         failure={"nexusOperationExecutionFailureInfo": {"operationToken": token}}))
            return raw

        left, right = operation("one"), operation("two")
        compare(normalize(left), normalize(right))
        wrong = deepcopy(right)
        wrong["events"][3]["links"][0]["workflowEvent"]["workflowId"] = "shop-one"
        with self.assertRaisesRegex(ValueError, "inconsistent Nexus"):
            normalize(wrong)
        failure = right["events"][4]["testEventAttributes"]["failure"]
        failure["nexusOperationExecutionFailureInfo"]["operationToken"] = "other"
        with self.assertRaisesRegex(ValueError, "first difference"):
            compare(normalize(left), normalize(right))

    def test_incomplete_and_failed_histories_fail_closed(self):
        raw = history("blood", "1", 1)
        with self.assertRaisesRegex(ValueError, "incomplete"):
            normalize({"events": raw["events"][:-1]})
        raw["events"][1]["eventType"] = "EVENT_TYPE_WORKFLOW_TASK_FAILED"
        with self.assertRaisesRegex(ValueError, "FAILED"):
            normalize(raw)


if __name__ == "__main__":
    unittest.main()
