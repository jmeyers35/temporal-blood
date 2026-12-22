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
workflow show | jq -e '
    [.events[].eventType] as $types |
    ([$types[] | select(endswith("NEXUS_OPERATION_SCHEDULED"))] | length) == 4 and
    ($types | index("EVENT_TYPE_NEXUS_OPERATION_FAILED")) != null and
    ([$types[] | select(endswith("NEXUS_OPERATION_COMPLETED"))] | length) == 2 and
    ($types | index("EVENT_TYPE_NEXUS_OPERATION_STARTED")) != null and
    ($types | index("EVENT_TYPE_NEXUS_OPERATION_CANCEL_REQUESTED")) != null and
    ($types | index("EVENT_TYPE_NEXUS_OPERATION_CANCELED")) != null
' >/dev/null
echo 'PASS  Nexus headers, synchronous result, failure, workflow callback and acknowledged cancellation'
