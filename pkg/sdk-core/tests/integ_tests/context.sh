#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected a local Temporal server port}
queue=audit-$(uuidgen)
mkdir -p bin
pkg/macros/src/temporal-gen --check -o pkg/sdk/examples/workflow_context/registry.blood pkg/sdk/examples/workflow_context/workflows.blood
blood build --dev audit.main -o bin/audit
result=$(bin/audit "$port" "$queue")
[[ $result =~ ^acme-v2-[0-9]+$ ]]
temporal workflow show --address 127.0.0.1:"$port" --workflow-id "$queue" -o json |
    jq -e '[.events[].eventType | select(test("MARKER_RECORDED|PROPERTIES_MODIFIED|UPSERT_WORKFLOW_SEARCH_ATTRIBUTES|TIMER_FIRED"))]
        == ["EVENT_TYPE_MARKER_RECORDED","EVENT_TYPE_UPSERT_WORKFLOW_SEARCH_ATTRIBUTES","EVENT_TYPE_WORKFLOW_PROPERTIES_MODIFIED","EVENT_TYPE_UPSERT_WORKFLOW_SEARCH_ATTRIBUTES","EVENT_TYPE_TIMER_FIRED"]' >/dev/null
echo 'PASS  workflow time, seeded randomness, patch marker, memo, search attributes and offline replay'
