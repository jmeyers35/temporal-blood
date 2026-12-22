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

queue=local-backoff-$(uuidgen)
[[ $(bin/localdemo "$port" "$queue" backoff) == $'price coffee 1\nprice coffee 2' ]]
[[ $(bin/localdemo "$port" "$queue" resume) == 'price coffee 3' ]]
[[ $(bin/localdemo "$port" "$queue" resume) == 'discount coffee 1' ]]
[[ $(bin/localdemo "$port" "$queue" finish) == 'coffee costs 10, no discount' ]]
temporal workflow show --address 127.0.0.1:"$port" --workflow-id "$queue" -o json |
    jq -e '
        [.events[] | select(.eventType | test("ACTIVITY_TASK|WORKFLOW_TASK_FAILED|WORKFLOW_TASK_TIMED_OUT"))] == [] and
        ([.events[].timerStartedEventAttributes.startToFireTimeout // empty] == ["1s"]) and
        ([.events[].timerFiredEventAttributes // empty] | length) == 1 and
        ([.events[].markerRecordedEventAttributes | select(.markerName == "core_local_activity")] as $m |
            [$m[].details.data.payloads[0].data | @base64d | fromjson] as $data |
            ($m[0].failure.message == "still busy") and ($m[1].details.result != null) and
            ($data[0].backoff.seconds == 1) and ($data[1].backoff == null) and
            ($data[0].original_schedule_time == $data[1].original_schedule_time) and
            ([$data[] | [.seq, .attempt, .activity_type]] ==
                [[1, 2, "price"], [1, 3, "price"], [2, 1, "discount"]]))' >/dev/null
echo 'PASS  local retry survives a worker restart across a server timer and replays offline'
