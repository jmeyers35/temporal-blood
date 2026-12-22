#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected a local Temporal server port}
queue=local-$(uuidgen)
mkdir -p bin
blood build --dev localdemo.main -o bin/localdemo
first=$(bin/localdemo "$port" "$queue" start)
[[ $first == $'price tea 1\nprice tea 2' ]]
second=$(bin/localdemo "$port" "$queue" resume)
[[ $second == 'discount tea 1' ]]
result=$(bin/localdemo "$port" "$queue" finish)
[[ $result == 'tea costs 10, no discount' ]]
temporal workflow show --address 127.0.0.1:"$port" --workflow-id "$queue" -o json |
    jq -e '
        [.events[] | select(.eventType | test("ACTIVITY_TASK|WORKFLOW_TASK_FAILED"))] == [] and
        ([.events[].markerRecordedEventAttributes | select(.markerName == "core_local_activity")] as $m |
            ($m | length) == 2 and
            (all($m[].details.data.payloads[0].data | @base64d | fromjson;
                has("backoff") and .backoff == null and .complete_time.seconds > 0 and .original_schedule_time.seconds > 0)) and
            ($m[0].details.input != null) and ($m[0].details.result != null) and
            ($m[1].details.input == null) and ($m[1].failure.message == "no discount") and
            ([$m[].details.data.payloads[0].data | @base64d | fromjson | [.seq, .attempt, .activity_type]] ==
                [[1, 2, "price"], [2, 1, "discount"]]))' >/dev/null
echo 'PASS  local retry, recorded success and failure, fresh workers, offline replay, no activity tasks'
