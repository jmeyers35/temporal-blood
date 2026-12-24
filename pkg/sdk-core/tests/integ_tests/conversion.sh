#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
mkdir -p bin
port=${1:?expected a Temporal test server port}
id=conversion-$(uuidgen)
blood build --dev conversion.main -o bin/conversion
bin/conversion "$port" "$id"
history() {
    temporal workflow show --address "127.0.0.1:$port" --workflow-id "$1" -o json
}
history "$id" | jq -e '
    [.events[] | (
        .workflowExecutionStartedEventAttributes.input,
        .activityTaskScheduledEventAttributes.input,
        .activityTaskCompletedEventAttributes.result,
        .workflowExecutionCompletedEventAttributes.result
    ) | .payloads[]?] as $payloads |
    ($payloads | length) == 4 and
    all($payloads[]; (.metadata.encoding | @base64d) == "binary/plain" and
        (.data | @base64d | contains("json/plain")) and (.data | @base64d | contains("binary/plain") | not))
' >/dev/null
history "$id-error" | jq -e '
    [.events[].activityTaskFailedEventAttributes.failure | select(.)] | length == 1 and
    .[0].applicationFailureInfo.type == "Wrapped" and .[0].cause.message == "declined" and
    .[0].cause.applicationFailureInfo.type == "Inventory" and
    .[0].cause.applicationFailureInfo.nonRetryable and
    (.[0].cause.applicationFailureInfo.details.payloads[0].data | @base64d | endswith("\"empty\""))
' >/dev/null
history "$id-plain" | jq -e '
    any(.events[].activityTaskFailedEventAttributes.failure;
        .applicationFailureInfo.type == "Inventory" and .cause == null and
        (.applicationFailureInfo.details.payloads[0].data | @base64d) == "\"empty\"")
' >/dev/null
echo 'PASS  custom payload and failure conversion, replay, codec failure and scope restoration'

export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-"$PWD/bin/rust"}
cargo build --manifest-path pkg/sdk-core/tests/integ_tests/rust/Cargo.toml --locked --release --example failures
rust="$CARGO_TARGET_DIR/release/examples/failures"
"$rust" "$port" "$id-rust" write
bin/conversion "$port" "$id" typed
"$rust" "$port" "$id-blood" replay
"$rust" "$port" "$id-blood" corrupt
echo 'PASS  typed failure chains and retry metadata across Rust and Blood replay'
