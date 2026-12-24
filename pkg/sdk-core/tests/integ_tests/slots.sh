#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected Temporal server port}
mkdir -p bin
pkg/macros/src/temporal-gen --check -o pkg/sdk/examples/worker_tuning/registry.blood pkg/sdk/examples/worker_tuning/workflows.blood
blood build --dev slots.main -o bin/slots
queue=blood-slots-$(uuidgen)
log=bin/slots.log
traces=bin/slots.traces
: >"$traces"
uv run --script pkg/sdk-core/tests/otlp.py "$queue" >"$traces" &
collector=$!
trap 'kill "$collector" 2>/dev/null || true; wait "$collector" 2>/dev/null || true' EXIT
for i in {1..200}; do
    [[ -s "$traces" ]] && break
    kill -0 "$collector"
    sleep .1
done
read -r endpoint <"$traces"
bin/slots "$port" "$queue" "$endpoint" >"$log" 2>&1 &
worker=$!
trap 'kill -KILL "$worker" 2>/dev/null || true; kill "$collector" 2>/dev/null || true; wait || true; cat "$log"' EXIT
workflow() {
    local id=$1
    shift
    temporal workflow "$@" --address "127.0.0.1:$port" --workflow-id "$queue-$id" --command-timeout 12s -o json
}
await_log() {
    for i in {1..100}; do
        if [[ $(grep -cx "$1" "$log" || true) -ge ${2:-1} ]]; then return; fi
        kill -0 "$worker"
        sleep .05
    done
    echo "missing $1" >&2
    exit 1
}
run=$(workflow A start --type Sum --input 4 --task-queue "$queue" --execution-timeout 45s | jq -er .runId)
await_log finished
workflow A signal --name add --input 6 >/dev/null
await_log finished 2
await_log hit
workflow A query --type value | jq -e '.queryResult == [10]' >/dev/null
workflow B start --type Sum --input 91 --task-queue "$queue" --execution-timeout 45s >/dev/null
await_log 'evicted 1'
workflow A signal --name add --input 5 >/dev/null
await_log finished 5
await_log miss
workflow A query --type value | jq -e '.queryResult == [15]' >/dev/null
workflow A query --type __temporal_workflow_metadata |
    jq -e '.queryResult == [{"currentDetails":"Waiting for finish"}]' >/dev/null
workflow A signal --name finish >/dev/null
workflow A result | jq -e '.status == "COMPLETED" and .result == 15' >/dev/null
workflow A query --type __temporal_workflow_metadata | jq -e '.queryResult == [{}]' >/dev/null
workflow B signal --name finish >/dev/null
workflow B result | jq -e '.status == "COMPLETED" and .result == 91' >/dev/null
for id in A B; do
    workflow "$id" show | jq -e 'all(.events[]; .eventType != "EVENT_TYPE_WORKFLOW_TASK_FAILED" and
        .eventType != "EVENT_TYPE_WORKFLOW_TASK_TIMED_OUT")' >/dev/null
done
await_log 'slots 2'
await_log 'slots 3'
kill -TERM "$worker"
await_log drained
wait "$worker"
wait "$collector"
trap - EXIT
grep -Fxq "$queue-A $run" "$traces"
grep -Fxq "tasks $(awk '/^temporal_workflow_task_finished_total / {print $2}' "$log")" "$traces"
cat "$log"
grep -qx shutdown "$log"
grep -Eq '^temporal_history_hits_total [1-9][0-9]*$' "$log"
grep -Eq '^temporal_history_misses_total [1-9][0-9]*$' "$log"
grep -qx 'temporal_workflow_task_errors_total 0' "$log"
if grep -q 'shutdown RPC failed' "$log"; then exit 1; fi
echo 'PASS  generated workflows, sticky hits, eviction, history recovery, slot limits, shutdown and OTLP trace export'
