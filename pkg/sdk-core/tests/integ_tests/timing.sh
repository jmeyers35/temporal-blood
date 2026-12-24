#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected Temporal test server port}
mkdir -p bin
pkg/macros/src/temporal-gen --check -o pkg/sdk/examples/timer_examples/registry.blood pkg/sdk/examples/timer_examples/workflows.blood
blood build --dev timing.main -o bin/timing
queue=timing-$(uuidgen)
bin/timing "$port" "$queue" &
worker=$!
trap 'kill "$worker" 2>/dev/null || true; wait "$worker" 2>/dev/null || true' EXIT
workflow() {
    temporal workflow "$@" --address "127.0.0.1:$port" --workflow-id "$queue" --command-timeout 15s -o json
}
workflow start --type Timing --task-queue "$queue" --input '"tea"' --execution-timeout 45s >/dev/null
id=$(workflow result | jq -er 'select(.status == "COMPLETED") | .result |
    capture("^confirmed tea by (?<id>[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12})$").id')
workflow show | jq -e --arg id "$id" '
    [.events[].timerStartedEventAttributes?.startToFireTimeout // empty] == ["0.075s"] and
    [.events[].startChildWorkflowExecutionInitiatedEventAttributes?.workflowId // empty] == [$id] and
    any(.events[].startChildWorkflowExecutionInitiatedEventAttributes;
        .workflowExecutionTimeout == "15s" and .workflowRunTimeout == "15s" and .workflowTaskTimeout == "15s") and
    any(.events[].activityTaskScheduledEventAttributes;
        .priority == {priorityKey: 2, fairnessKey: "orders", fairnessWeight: 1.5} and
        .startToCloseTimeout == "1.750s" and .scheduleToCloseTimeout == "5.500s" and
        .scheduleToStartTimeout == "2.250s" and .heartbeatTimeout == "0.900s" and
        .retryPolicy.initialInterval == "0.125s" and .retryPolicy.maximumInterval == "0.375s") and
    all(.events[]; .eventType != "EVENT_TYPE_WORKFLOW_TASK_FAILED")' >/dev/null
temporal workflow show --address "127.0.0.1:$port" --workflow-id "$id" --command-timeout 15s -o json |
    jq -e '[.events[].timerStartedEventAttributes?.startToFireTimeout // empty] == ["0.045s"]' >/dev/null
echo "PASS  fractional timers, activity timeouts, retry intervals and generated child ID"
