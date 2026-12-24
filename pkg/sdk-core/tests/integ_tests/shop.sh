#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected Temporal test server port}
mkdir -p bin
pkg/macros/src/temporal-gen --check -o pkg/sdk/examples/shop/registry.blood pkg/sdk/examples/shop/workflows.blood pkg/sdk/examples/shop/activities.blood
blood build --dev shop.main -o bin/shop
queue=shop-$(uuidgen)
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
    ITEM_PRICE=$1 bin/shop "$port" "$queue" &
    worker=$!
}
workflow() {
    temporal workflow "$@" --address "127.0.0.1:$port" --workflow-id "$queue-$kind" --command-timeout 12s -o json
}
begin() {
    kind=${3:-$1}
    workflow start --type "$1" --task-queue "$queue" --input "$2" --execution-timeout 60s >/dev/null
}
save() {
    bin/shop capture "$port" "$queue-$kind" >"bin/$kind.history"
    workflow show >"bin/$kind.history.json"
}
start 10
begin Counter 5
workflow query --type count | jq -e '.queryResult == [5]' >/dev/null
workflow update execute --name set --input 11 | jq -e '.result == 11' >/dev/null
if rejection=$(workflow update execute --name set --input=-1 2>&1); then exit 1; fi
grep -Fq 'the counter cannot be negative' <<<"$rejection"
stop
start 10
workflow query --type count | jq -e '.queryResult == [11]' >/dev/null
workflow signal --name future_signal --input 1 >/dev/null
workflow query --type count | jq -e '.queryResult == [11]' >/dev/null
workflow signal --name add --input 89 >/dev/null
workflow result | jq -e '.status == "COMPLETED" and .result == 100' >/dev/null
workflow query --type count | jq -e '.queryResult == [100]' >/dev/null
save
echo 'PASS  typed signal, query, validated update, restart and condition'
begin Counter 5 Deposit
if rejected=$(workflow update execute --name deposit --input=-1 2>&1); then exit 1; fi
grep -Fq 'deposit must be positive' <<<"$rejected"
workflow update execute --name deposit --input 20 >bin/deposit.json &
deposit=$!
for i in {1..60}; do
    if workflow show | jq -e 'any(.events[]; .eventType == "EVENT_TYPE_TIMER_STARTED")' >/dev/null; then break; fi
    sleep .05
done
workflow query --type count | jq -e '.queryResult == [5]' >/dev/null
stop
workflow signal --name add --input 7 >/dev/null
start 10
wait "$deposit"
jq -e '.result == 32' bin/deposit.json >/dev/null
workflow query --type count | jq -e '.queryResult == [32]' >/dev/null
workflow signal --name finish --input '"done"' >/dev/null
workflow result | jq -e '.result == 32' >/dev/null
workflow show | jq -e '([.events[] | select(.eventType == "EVENT_TYPE_WORKFLOW_EXECUTION_UPDATE_COMPLETED")] | length == 1)
    and all(.events[]; .eventType != "EVENT_TYPE_WORKFLOW_TASK_FAILED")' >/dev/null
save
bin/shop replay bin/Deposit.history
echo "PASS  deferred validated update, signal, query, restart and replay"
kind=Order
workflow start --type Order --task-queue "$queue" --input '"tea"' --input 3 --execution-timeout 60s >/dev/null
workflow result | jq -e '.result == "3 x tea at 10"' >/dev/null
save
bin/shop replay bin/Order.history
echo "PASS  positional workflow and activity arguments"

begin Quote '"tea"'
for i in {1..50}; do
    if workflow show | jq -e 'any(.events[]; .eventType == "EVENT_TYPE_TIMER_STARTED")' >/dev/null; then break; fi
    sleep .05
done
stop
start 99
workflow result | jq -e '.status == "COMPLETED" and .result == "tea costs 10"' >/dev/null
workflow show | jq -e '[.events[].eventType | select(test("ACTIVITY_TASK_SCHEDULED|TIMER_FIRED"))] ==
    ["EVENT_TYPE_ACTIVITY_TASK_SCHEDULED","EVENT_TYPE_TIMER_FIRED"]' >/dev/null
save
echo 'PASS  typed activity, restart with changed catalog, recorded price and timer'
begin Review '"manual"' Cleanup
await_timer() {
    for i in {1..60}; do
        if workflow show | jq -e --argjson n "$1" '[.events[] | select(.eventType=="EVENT_TYPE_TIMER_STARTED")] | length == $n' >/dev/null; then return; fi
        sleep .05
    done
    return 1
}
await_timer 1
workflow cancel >/dev/null
await_timer 2
stop
start 99
# The cleanup timer can fire on the stopped worker’s sticky queue. Allow its
# five-second schedule-to-start timeout and reassignment to the new worker.
deadline=$((SECONDS + 12))
while (( SECONDS < deadline )); do
    if workflow show | jq -e '.events[-1].eventType == "EVENT_TYPE_WORKFLOW_EXECUTION_CANCELED"' >/dev/null; then break; fi
    sleep .05
done
workflow show | jq -e '.events[-1].eventType == "EVENT_TYPE_WORKFLOW_EXECUTION_CANCELED" and
    ([.events[] | select(.eventType == "EVENT_TYPE_TIMER_FIRED")] | length == 1) and
    all(.events[]; .eventType != "EVENT_TYPE_WORKFLOW_TASK_FAILED")' >/dev/null
save
bin/shop replay bin/Cleanup.history
echo 'PASS  cancellation cleanup survives restart and offline replay'
begin Checkout '"tea"'
workflow result | jq -e '.status == "COMPLETED" and .result == "approved tea"' >/dev/null
workflow show | jq -e '[.events[].eventType | select(test("CHILD_WORKFLOW_EXECUTION_COMPLETED|TIMER_CANCELED"))] ==
    ["EVENT_TYPE_CHILD_WORKFLOW_EXECUTION_COMPLETED","EVENT_TYPE_TIMER_CANCELED"]' >/dev/null
save
begin Checkout '"manual"' Timeout
workflow result | jq -e '.status == "COMPLETED" and .result == "expired"' >/dev/null
workflow show | jq -e 'any(.events[]; .eventType == "EVENT_TYPE_REQUEST_CANCEL_EXTERNAL_WORKFLOW_EXECUTION_INITIATED")' >/dev/null
save
begin LocalPrice '"tea"'
workflow result | jq -e '.status == "COMPLETED" and .result == "99"' >/dev/null
workflow show | jq -e 'any(.events[]; .markerRecordedEventAttributes.markerName == "core_local_activity") and
    all(.events[]; .eventType != "EVENT_TYPE_ACTIVITY_TASK_SCHEDULED")' >/dev/null
save
begin Reminder 0
for i in {1..50}; do
    if workflow show | jq -e 'any(.events[]; .eventType == "EVENT_TYPE_TIMER_STARTED")' >/dev/null; then break; fi
    sleep .05
done
workflow signal --name change --input 50 >/dev/null
workflow query --type delay | jq -e '.queryResult == [50]' >/dev/null
stop
start 45
workflow result | jq -e '.status == "COMPLETED" and .result == 50' >/dev/null
workflow show | jq -e '[.events[] | select(.eventType == "EVENT_TYPE_TIMER_STARTED") |
    .timerStartedEventAttributes.startToFireTimeout] == ["2s"] and
    all(.events[]; .eventType != "EVENT_TYPE_WORKFLOW_TASK_FAILED")' >/dev/null
save
echo 'PASS  later signal leaves earlier timer unchanged across a restart'
stop
for kind in Counter Quote Checkout Timeout LocalPrice Reminder; do bin/shop replay "bin/$kind.history"; done
echo 'PASS  both child race outcomes, cancellation and offline replay of six recorded runs'
for kind in Counter Deposit Order Quote Cleanup Checkout Timeout LocalPrice Reminder; do
    bin/shop replay "bin/$kind.history.json"
done
jq '.events[-1].workflowExecutionCompletedEventAttributes.result.payloads[0].data = ("\"changed\"" | @base64)' \
    bin/Quote.history.json >bin/changed.history.json
if bin/shop replay bin/changed.history.json 2>bin/changed.error; then exit 1; fi
grep -Fq 'workflow close decision changed' bin/changed.error
echo 'PASS  replayed nine Temporal CLI histories offline and rejected a changed result'

jq '(.events[] | select(.workflowExecutionUpdateCompletedEventAttributes)
    | .workflowExecutionUpdateCompletedEventAttributes.outcome.success.payloads[0].data) = ("999" | @base64)' \
    bin/Counter.history.json >bin/changed-sync-reply.json
if bin/shop replay bin/changed-sync-reply.json 2>bin/changed-sync-reply.error; then exit 1; fi
grep -Fq 'synchronous update set result changed at event' bin/changed-sync-reply.error
echo 'PASS  replay rejects a changed synchronous update reply even when state is unchanged'

signal_id=$(jq -r '.events[] | select(.workflowExecutionSignaledEventAttributes.signalName == "add") | .eventId' bin/Counter.history.json)
jq '(.events[] | select(.workflowExecutionSignaledEventAttributes.signalName == "add")
    | .workflowExecutionSignaledEventAttributes.input.payloads[0].data) = ("old" | tojson | @base64)' \
    bin/Counter.history.json >bin/invalid-signal.json
if bin/shop replay bin/invalid-signal.json 2>bin/invalid-signal.error; then exit 1; fi
grep -Fq "signal add at event $signal_id, argument 0 expected i64" bin/invalid-signal.error
echo 'PASS  a malformed signal identifies the event and expected argument type'

blood build --dev teashop.main -o bin/teashop
bin/teashop replay bin/Quote.history.json
ITEM_PRICE=10 bin/teashop "$port" "$queue" &
worker=$!
begin Quote '"tea"' NativeQuote
workflow result | jq -e '.status == "COMPLETED" and .result == "tea costs 10"' >/dev/null
save
jq -e '[.events[].activityTaskScheduledEventAttributes | select(.) |
    [.activityType.name, .startToCloseTimeout, (.input.payloads[0].data | @base64d | fromjson)]] ==
    [["LookupPrice", "15s", "tea"]]' bin/NativeQuote.history.json >/dev/null
bin/shop replay bin/NativeQuote.history.json
begin Quote '"coffee"' UnknownProduct
if workflow result >bin/unknown-product.json 2>bin/unknown-product.error; then exit 1; fi
jq -e '.status == "FAILED"' bin/unknown-product.json >/dev/null
workflow show | jq -e '[.events[].activityTaskFailedEventAttributes | select(.) |
    [.failure.message, .failure.applicationFailureInfo.nonRetryable]] == [["unknown product", true]]' >/dev/null
stop
echo 'PASS  native activity, permanent failure and quote replay in both directions'
