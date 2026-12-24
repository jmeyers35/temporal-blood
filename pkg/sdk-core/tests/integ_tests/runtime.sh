#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
mkdir -p bin
blood build --dev batchdemo.main -o bin/runtime
port=${1:?expected Temporal server port}
address=127.0.0.1:$port
queue=blood-batch-$(uuidgen)
workflow() { temporal workflow "$@" --address "$address" --workflow-id "$queue" -o json; }
run=$(workflow start --task-queue "$queue" --type Batch --memo 'tenant="acme"' --input "\"$queue\"" --execution-timeout 60s | jq -er '.runId')
bin/runtime "$port" work "$queue" &
worker=$!
trap 'kill "$worker" 2>/dev/null || true; wait "$worker" 2>/dev/null || true' EXIT
bin/runtime "$port" activity "$queue-second"
bin/runtime "$port" activity "$queue-first"
workflow result | jq -e '.status == "COMPLETED" and .result == "approved first second, winner second"' >/dev/null
workflow show | jq -e '.events[0].workflowExecutionStartedEventAttributes.memo.fields.tenant.data | @base64d | fromjson == "acme"' >/dev/null
workflow show --run-id "$run" | jq -e '
    [.events[].eventType] as $types |
    ([$types[] | select(endswith("ACTIVITY_TASK_SCHEDULED"))] | length) == 2 and
    ([$types[] | select(endswith("TIMER_STARTED"))] | length) == 1 and
    ($types | index("EVENT_TYPE_TIMER_CANCELED")) != null and
    ($types | index("EVENT_TYPE_EXTERNAL_WORKFLOW_EXECUTION_SIGNALED")) != null and
    ($types | index("EVENT_TYPE_CHILD_WORKFLOW_EXECUTION_COMPLETED")) != null and
    $types[-1] == "EVENT_TYPE_WORKFLOW_EXECUTION_CONTINUED_AS_NEW"
' >/dev/null
echo 'PASS  reverse activity completion, timer cancellation, child signal, child result and continue-as-new'

temporal workflow start --address "$address" --workflow-id "$queue-other" --task-queue "$queue" \
    --type ReviewBatch --input '"other"' --execution-timeout 30s >/dev/null
temporal workflow start --address "$address" --workflow-id "$queue-stop" --task-queue "$queue" \
    --type StopReview --input "\"$queue-other\"" --execution-timeout 30s >/dev/null
temporal workflow result --address "$address" --workflow-id "$queue-stop" -o json |
    jq -e '.status == "COMPLETED" and .result == "acknowledged"' >/dev/null
temporal workflow show --address "$address" --workflow-id "$queue-other" -o json |
    jq -e --arg caller "$queue-stop" 'any(.events[].workflowExecutionCancelRequestedEventAttributes;
        .externalWorkflowExecution.workflowId == $caller)' >/dev/null
echo 'PASS  cancel an unrelated workflow and resume on the acknowledgment'
