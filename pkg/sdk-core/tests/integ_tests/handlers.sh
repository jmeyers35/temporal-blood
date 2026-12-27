#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected Temporal test server port}
queue=handlers-$(uuidgen)
mkdir -p bin
blood build --dev shop.main -o bin/shop
worker=
stop() {
    if [[ -n "$worker" ]]; then
        kill "$worker" 2>/dev/null || true
        wait "$worker" 2>/dev/null || true
        worker=
    fi
}
trap stop EXIT
start() {
    bin/shop "$port" "$queue" &
    worker=$!
}
workflow() {
    temporal workflow "$@" --address "127.0.0.1:$port" --workflow-id "$queue-$case_name" --command-timeout 12s -o json
}
await_timers() {
    for i in {1..60}; do
        if workflow show | jq -e --argjson n "$1" '[.events[] | select(.timerStartedEventAttributes)] | length == $n' >/dev/null; then return; fi
        sleep .05
    done
    return 1
}

case_name=drain
workflow start --type Counter --task-queue "$queue" --input 5 --execution-timeout 60s >/dev/null
workflow signal --name delayed_add --input 3 >/dev/null
workflow update execute --name deposit --input 10 >bin/first.json &
first=$!
workflow update execute --name deposit --input 20 >bin/second.json &
second=$!
start
await_timers 3
workflow query --type count --input 0 | jq -e '.queryResult == [5]' >/dev/null
stop
workflow signal --name finish --input '"done"' >/dev/null
start
wait "$first"
wait "$second"
jq -es 'map(.result) == [18,38] or map(.result) == [38,28]' bin/first.json bin/second.json >/dev/null
workflow result | jq -e '.status == "COMPLETED" and .result == 38' >/dev/null
workflow show >bin/drain.history.json
workflow query --type count --input 0 | jq -e '.queryResult == [38]' >/dev/null
jq -e '([.events[] | select(.workflowExecutionUpdateCompletedEventAttributes)] | length == 2) and
       ([.events[] | select(.markerRecordedEventAttributes)] | length == 0) and
       all(.events[]; .eventType != "EVENT_TYPE_WORKFLOW_TASK_FAILED")' bin/drain.history.json >/dev/null
bin/shop replay bin/drain.history.json
echo 'PASS  two accepted updates and an async signal settle once across restart and early finish'

case_name=cancel
workflow start --type Counter --task-queue "$queue" --input 5 --execution-timeout 60s >/dev/null
workflow update execute --name deposit --input 10 >bin/canceled.log 2>&1 &
pending=$!
await_timers 1
workflow cancel >/dev/null
if wait "$pending"; then echo 'canceled update succeeded' >&2; exit 1; fi
grep -q 'handler canceled' bin/canceled.log
for i in {1..60}; do
    workflow show >bin/handler-cancel.history.json
    if jq -e '.events[-1].workflowExecutionCanceledEventAttributes' bin/handler-cancel.history.json >/dev/null; then break; fi
    sleep .05
done
jq -e '.events[-1].workflowExecutionCanceledEventAttributes and
       any(.events[]; .timerCanceledEventAttributes) and
       any(.events[]; .workflowExecutionUpdateCompletedEventAttributes.outcome.failure ==
           {message: "handler canceled", applicationFailureInfo: {type: "BloodError", nonRetryable: true}}) and
       all(.events[]; .eventType != "EVENT_TYPE_WORKFLOW_TASK_FAILED")' bin/handler-cancel.history.json >/dev/null
jq -e '[.events[].workflowTaskCompletedEventAttributes | select(.) | .sdkMetadata] as $tasks |
       $tasks[0].coreUsedFlags == [2, 3] and $tasks[0].sdkName == "temporal-blood" and
       ($tasks[0].sdkVersion | length > 0) and ($tasks[0] | has("langUsedFlags") | not) and
       all($tasks[1:][]; . == null)' bin/handler-cancel.history.json >/dev/null
bin/shop replay bin/handler-cancel.history.json
echo 'PASS  workflow cancellation cancels the handler timer and fails the accepted update'

case_name=wake
workflow start --type Counter --task-queue "$queue" --input 5 --execution-timeout 60s >/dev/null
workflow update execute --name wait_for --input 8 >bin/waiting.json &
waiting=$!
for i in {1..60}; do
    if workflow show | jq -e 'any(.events[]; .workflowExecutionUpdateAcceptedEventAttributes)' >/dev/null; then break; fi
    sleep .05
done
workflow signal --name delayed_add --input 3 >/dev/null
wait "$waiting"
jq -e '.result == 8' bin/waiting.json >/dev/null
workflow signal --name finish --input '"done"' >/dev/null
workflow result | jq -e '.status == "COMPLETED" and .result == 8' >/dev/null
workflow show >bin/wake.history.json
bin/shop replay bin/wake.history.json
echo 'PASS  a later signal completion wakes a blocked update without another client request'

jq '(.events[].workflowExecutionSignaledEventAttributes | select(.signalName == "delayed_add")
    | .input.payloads[0].data) = ("4" | @base64)' bin/wake.history.json >bin/changed-signal.history.json
if bin/shop replay bin/changed-signal.history.json 2>bin/changed-signal.error; then
    echo 'replay accepted a changed signal input' >&2
    exit 1
fi
grep -Fq 'workflow no longer matches history' bin/changed-signal.error
echo 'PASS  replay rejects a changed signal input that alters the update result'

# Keep the next event so the export ends after the task's command batch.
jq '.events |= ((map(.eventType) | index("EVENT_TYPE_WORKFLOW_EXECUTION_UPDATE_COMPLETED")) as $i
    | .[:$i] + [(.[$i+1] | .eventId = ($i+1 | tostring))])' \
    bin/wake.history.json >bin/missing-completion.json
if bin/shop replay bin/missing-completion.json 2>bin/missing-completion.error; then
    echo 'replay accepted a missing update completion' >&2
    exit 1
fi
grep -Fq 'missing recorded handler completion' bin/missing-completion.error
echo 'PASS  open history must contain the committed handler response'

# Keep IDs and durations individually valid but exchange two timer delays.
jq '([.events | to_entries[] | select(.value.timerStartedEventAttributes) | .key]) as $i |
    .events[$i[0]].timerStartedEventAttributes.startToFireTimeout = "2s" |
    .events[$i[1]].timerStartedEventAttributes.startToFireTimeout = "1s"' \
    bin/drain.history.json >bin/changed-order.json
if bin/shop replay bin/changed-order.json 2>bin/changed-order.error; then
    echo 'replay accepted changed timer order' >&2
    exit 1
fi
grep -Fq 'workflow no longer matches history' bin/changed-order.error
jq '(.events[] | select(.workflowExecutionUpdateCompletedEventAttributes)
    | .workflowExecutionUpdateCompletedEventAttributes.outcome.success.payloads[0].data) = ("41" | @base64)' \
    bin/drain.history.json >bin/changed-update.json
if bin/shop replay bin/changed-update.json 2>bin/changed-update.error; then
    echo 'replay accepted changed handler results' >&2
    exit 1
fi
grep -Fq 'workflow no longer matches history' bin/changed-update.error
echo 'PASS  replay rejects changed timer order and update results'
