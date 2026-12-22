#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
mkdir -p bin
pkg/macros/src/temporal-gen --check -o pkg/sdk/examples/eager_start/registry.blood pkg/sdk/examples/eager_start/workflow.blood
blood build --dev calls.main -o bin/calls
id="calls-$$-$RANDOM"
bin/calls "$1" "$id"
temporal workflow show --address "127.0.0.1:$1" --workflow-id "$id" -o json > bin/calls.json
jq -e --arg source "$id-source" '
    .events[0].links[0].workflowEvent as $link |
    $link.workflowId == $source and ($link.eventRef.eventId | tonumber) == 1 and
    ([.events[].eventType] == ["EVENT_TYPE_WORKFLOW_EXECUTION_STARTED",
        "EVENT_TYPE_WORKFLOW_TASK_SCHEDULED", "EVENT_TYPE_WORKFLOW_TASK_STARTED",
        "EVENT_TYPE_WORKFLOW_TASK_COMPLETED", "EVENT_TYPE_WORKFLOW_EXECUTION_COMPLETED"])
' bin/calls.json >/dev/null
echo 'PASS  per-call deadline, eager generated workflow, event link and one completed task'
