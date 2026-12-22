#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
mkdir -p bin
blood build --dev nexusdemo.main -o bin/nexus
port=${1:?expected Temporal server port}
address=127.0.0.1:$port
queue=blood-shop-$(uuidgen | tr '[:upper:]' '[:lower:]')
endpoint() { temporal operator nexus endpoint "$@" --address "$address" --name "$queue"; }
workflow() { temporal workflow "$@" --address "$address" --workflow-id "$queue" -o json; }

endpoint create --target-namespace default --target-task-queue "$queue" >/dev/null
bin/nexus "$port" workflow "$queue" &
worker=$!
bin/nexus "$port" nexus "$queue" &
handler=$!
cleanup() {
    kill "$worker" "$handler" 2>/dev/null || true
    wait "$worker" "$handler" 2>/dev/null || true
    endpoint delete >/dev/null
}
trap cleanup EXIT
workflow start --type Order --task-queue "$queue" --input "\"$queue\"" --execution-timeout 50s >/dev/null
workflow result | jq -e '.status == "COMPLETED" and .result == "packed tea in east, hold canceled"' >/dev/null
history=$(workflow show)
jq -e '
    [.events[].eventType] as $types |
    ([$types[] | select(endswith("NEXUS_OPERATION_SCHEDULED"))] | length) == 4 and
    ($types | index("EVENT_TYPE_NEXUS_OPERATION_FAILED")) != null and
    ([$types[] | select(endswith("NEXUS_OPERATION_COMPLETED"))] | length) == 2 and
    ($types | index("EVENT_TYPE_NEXUS_OPERATION_STARTED")) != null and
    ($types | index("EVENT_TYPE_NEXUS_OPERATION_CANCEL_REQUESTED")) != null and
    ($types | index("EVENT_TYPE_NEXUS_OPERATION_CANCELED")) != null
' <<<"$history" >/dev/null
ids=$(jq -er '[.events[].links[]?.workflowEvent |
    select(.eventRef.eventType == "EVENT_TYPE_WORKFLOW_EXECUTION_STARTED") |
    .workflowId] | unique | select(length == 2) | .[]' <<<"$history")
while IFS= read -r id; do
    temporal workflow show --address "$address" --workflow-id "$id" -o json |
        jq -e --arg caller "$queue" '
        .events[0].workflowExecutionStartedEventAttributes.completionCallbacks[0].links[0].workflowEvent |
        .workflowId == $caller and .eventRef.eventType == "EVENT_TYPE_NEXUS_OPERATION_SCHEDULED"
        ' >/dev/null
done <<<"$ids"
echo 'PASS  Nexus typed handlers, headers, failure, workflow links, callback and cancellation'
