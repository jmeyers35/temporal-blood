import base64
import json
import unittest
from copy import deepcopy

from history import compare, normalize


def event(index, name, **attrs):
    return {"eventType": "EVENT_TYPE_" + name, "eventId": str(index),
            "workflowExecutionStartedEventAttributes" if index == 1 else "testEventAttributes": attrs}


def history(worker, timer, data):
    payload = {"metadata": {"encoding": "anNvbi9wbGFpbg=="},
               "data": base64.b64encode(json.dumps(data).encode()).decode()}
    return {"events": [
        event(1, "WORKFLOW_EXECUTION_STARTED", workflowId=worker, identity=worker, taskQueue={"name": worker}),
        event(2, "WORKFLOW_TASK_SCHEDULED"),
        event(3, "TIMER_STARTED", timerId=timer, startToFireTimeout="1s"),
        event(4, "TIMER_FIRED", timerId=timer, startedEventId="3"),
        event(5, "WORKFLOW_EXECUTION_COMPLETED", result={"payloads": [payload]}),
    ]}


class Comparison(unittest.TestCase):
    def test_infrastructure_does_not_change_semantics(self):
        left = history("blood", "timer-0", {"a": 1, "b": 2})
        right = history("rust", "1", {"b": 2, "a": 1})
        right["events"].pop(1)
        compare(normalize(left), normalize(right))

    def test_detects_payload_duration_cancellation_and_reference_drift(self):
        raw = history("blood", "timer-0", {"identity": True})
        for index, field, value in [(2, "startToFireTimeout", "2s"), (3, "startedEventId", "1"),
                                    (3, "timerId", "wrong"), (3, "eventType", "EVENT_TYPE_TIMER_CANCELED")]:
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

    def test_incomplete_and_failed_histories_fail_closed(self):
        raw = history("blood", "timer-0", 1)
        with self.assertRaisesRegex(ValueError, "incomplete"):
            normalize({"events": raw["events"][:-1]})
        raw["events"][1]["eventType"] = "EVENT_TYPE_WORKFLOW_TASK_FAILED"
        with self.assertRaisesRegex(ValueError, "FAILED"):
            normalize(raw)


if __name__ == "__main__":
    unittest.main()
