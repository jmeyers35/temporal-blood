#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected Temporal test server port}
store=${TEMPORAL_CODEC_PORT:-19443}
mkdir -p bin
blood build --dev codec.main -o bin/codec
id=codec-$(uuidgen)
bin/codec store "$store" &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" || true' EXIT
for i in {1..30}; do
    if nc -z 127.0.0.1 "$store"; then break; fi
    sleep .1
done
kill -0 "$pid"
bin/codec "$port" "$store" "$id"
temporal workflow show --address "127.0.0.1:$port" --workflow-id "$id" -o json >bin/codec-history.json
jq -e '
    [.events[] | (
        .workflowExecutionStartedEventAttributes.input,
        .activityTaskScheduledEventAttributes.input,
        .activityTaskCompletedEventAttributes.result,
        .workflowExecutionCompletedEventAttributes.result
    ) | .payloads[]?] as $payloads |
    ($payloads | length) == 6 and all($payloads[];
        .metadata.__temporal_external_storage_reference == "dHJ1ZQ==" and
        .metadata.encoding == "YmluYXJ5L2d6aXA=" and
        (.externalPayloads[0].sizeBytes | tonumber) > 0
    )' bin/codec-history.json >/dev/null
echo 'PASS  external workflow and activity payloads, positional arguments, codec chain'
