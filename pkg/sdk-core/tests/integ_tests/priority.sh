#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected a single-partition Temporal test server port}
address=127.0.0.1:$port
mkdir -p bin
blood build --dev priority.main -o bin/priority

step() { bin/priority "$port" "$queue" "$1"; }
backlog() {
    for _ in {1..50}; do
        if temporal task-queue describe --address "$address" --task-queue "$queue" --task-queue-type "$1" \
            --command-timeout 2s -o json | jq -e 'any(.stats[]?; .approximateBacklogCount == 2)' >/dev/null; then
            return
        fi
        sleep .1
    done
    echo "expected two queued $1 tasks on $queue" >&2
    exit 1
}

for first in 4 1; do
    queue=priority-$(uuidgen)
    step "$first"
    step "$((5 - first))"
    backlog workflow
    step workflow
    temporal workflow show --address "$address" --workflow-id "$queue-1" -o json |
        jq -e 'any(.events[]; .activityTaskScheduledEventAttributes.priority.priorityKey == 4)' >/dev/null
    step workflow
    backlog activity
    [[ $(step activity) == 1 ]]
    [[ $(step activity) == 4 ]]
    step workflow
    step workflow
done
echo 'PASS  workflow and activity priority override insertion order on a single partition'
