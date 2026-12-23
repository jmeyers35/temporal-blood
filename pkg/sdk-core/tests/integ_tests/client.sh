#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?usage: verify-client PORT}
queue="client-$$-${RANDOM}"
mkdir -p bin
blood build --dev clientdemo.main -o bin/clientdemo
if [[ -z ${COUNTER_BIN:-} ]]; then
    blood build --dev counter.main -o bin/counter
    COUNTER_BIN=bin/counter
fi
"$COUNTER_BIN" "$port" "$queue" &
worker=$!
cleanup() {
    kill "$worker" 2>/dev/null || true
    wait "$worker" 2>/dev/null || true
}
trap cleanup EXIT
bin/clientdemo "$port" "$queue" interact
temporal workflow show --address "127.0.0.1:$port" --workflow-id "$queue-cron" -o json |
    jq -e '.events[0].workflowExecutionStartedEventAttributes |
        .cronSchedule == "0 0 * * *" and .firstWorkflowTaskBackoff != null and
        .priority.priorityKey == 3 and .retryPolicy.maximumAttempts == 2' >/dev/null
echo "PASS  signal and update with start, query, rejection, description, history, termination"
# Visibility can lag the workflow service.
for i in {1..40}; do
    if bin/clientdemo "$port" "$queue" visible; then
        echo "PASS  count and paginated listing of both closed workflows"
        exit 0
    else
        status=$?
        if [[ $status != 3 ]]; then exit "$status"; fi
    fi
    sleep 0.25
done
echo "Timed out waiting for both workflows in visibility" >&2
exit 1
