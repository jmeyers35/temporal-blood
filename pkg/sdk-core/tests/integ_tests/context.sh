#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected a local Temporal server port}
queue=audit-$(uuidgen)
mkdir -p bin
pkg/macros/src/temporal-gen --check -o pkg/sdk/examples/workflow_context/registry.blood pkg/sdk/examples/workflow_context/workflows.blood
blood build --dev audit.main -o bin/audit
result=$(bin/audit "$port" "$queue")
if [[ ${EXPECT_CONTINUE_SUGGESTION:-0} == 1 ]]; then
    jq -e '.suggestions == [false, true]' <<<"$result" >/dev/null
fi
temporal workflow show --address 127.0.0.1:"$port" --workflow-id "$queue" -o json |
    jq -e --argjson result "$result" '
        ($result.memo | test("^acme-v2-[0-9]+$")) and
        ($result.draws | length == 3 and (unique | length) == 3 and all(.[]; test("^[0-9]+$"))) and
        [.events[].workflowTaskStartedEventAttributes | select(.) | .suggestContinueAsNew // false]
            == $result.suggestions and
        [.events[].markerRecordedEventAttributes | select(.markerName == "core_patch") |
            .details["patch-data"].payloads[0].data | @base64d | fromjson] ==
            [{id: "audit-v2", deprecated: false}, {id: "audit-v1", deprecated: true}] and
        [.events[].workflowPropertiesModifiedEventAttributes.upsertedMemo.fields.audit.data //
            empty | @base64d | fromjson] == [$result.memo] and
        [.events[].upsertWorkflowSearchAttributesEventAttributes.searchAttributes.indexedFields.BloodAuditTenant.data //
            empty | @base64d | fromjson] == ["acme"] and
        [.events[].eventType | select(test("MARKER_RECORDED|PROPERTIES_MODIFIED|UPSERT_WORKFLOW_SEARCH_ATTRIBUTES|TIMER_FIRED"))]
        == ["EVENT_TYPE_MARKER_RECORDED","EVENT_TYPE_UPSERT_WORKFLOW_SEARCH_ATTRIBUTES",
            "EVENT_TYPE_MARKER_RECORDED","EVENT_TYPE_UPSERT_WORKFLOW_SEARCH_ATTRIBUTES",
            "EVENT_TYPE_WORKFLOW_PROPERTIES_MODIFIED","EVENT_TYPE_UPSERT_WORKFLOW_SEARCH_ATTRIBUTES",
            "EVENT_TYPE_TIMER_FIRED"]' >/dev/null
echo 'PASS  workflow identity, time, history growth, patch and deprecation, memo, search attributes and replay'
