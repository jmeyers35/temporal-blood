#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected Temporal server port}
mkdir -p bin
pkg/macros/src/temporal-gen --check -o pkg/sdk/examples/activity_heartbeating/registry.blood pkg/sdk/examples/activity_heartbeating/main.blood
blood build --dev activityext.main -o bin/activityext
queue=blood-heartbeat-$(uuidgen)
log=bin/activityext.log
bin/activityext "$port" "$queue" >"$log" 2>&1 &
worker=$!
trap 'kill "$worker" 2>/dev/null || true; wait "$worker" 2>/dev/null || true; cat "$log"' EXIT
workflow() {
    local id=$1
    shift
    temporal workflow "$@" --address "127.0.0.1:$port" --workflow-id "$queue-$id" --command-timeout 12s -o json
}
workflow retry start --type Upload --input '"retry"' --task-queue "$queue" --execution-timeout 20s >/dev/null
for i in {1..40}; do
    workflow retry describe >bin/activityext-description.json
    if jq -e '.pendingActivities[0].lastHeartbeatTime != null' bin/activityext-description.json >/dev/null; then
        break
    fi
    sleep .05
done
jq -e '.pendingActivities[0].lastHeartbeatTime != null' bin/activityext-description.json >/dev/null
kill "$worker"
wait "$worker" || true
bin/activityext "$port" "$queue" >>"$log" 2>&1 &
worker=$!
for item in keep cancel transient; do
    workflow "$item" start --type Upload --input "\"$item\"" --task-queue "$queue" --execution-timeout 15s >/dev/null
done
workflow keep result | jq -e '.status == "COMPLETED" and .result == "keep on attempt 1"' >/dev/null
workflow cancel result | jq -e '.status == "COMPLETED" and .result == "cancelled"' >/dev/null
workflow cancel show | jq -e 'any(.events[]; .eventType == "EVENT_TYPE_ACTIVITY_TASK_CANCELED")' >/dev/null
workflow retry result | jq -e '.status == "COMPLETED" and .result == "retry on attempt 2"' >/dev/null
workflow transient result | jq -e '.result == "transient on attempt 2"' >/dev/null
workflow transient show | jq -e 'any(.events[]; .activityTaskStartedEventAttributes.lastFailure.applicationFailureInfo.type == "Transient")' >/dev/null
grep -qx 'stopped cancel' "$log"
echo 'PASS  generated remote activities recover a checkpoint, heartbeat past timeout and acknowledge cancellation'
