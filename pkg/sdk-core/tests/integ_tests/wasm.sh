#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected a local Temporal server port}
queue=wasm-$(uuidgen)
mkdir -p bin
export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-"$PWD/bin/wasm-target"}
host="$CARGO_TARGET_DIR/debug"
guest=pkg/sdk-core/tests/fixtures/wasmdemo/guest/Cargo.toml
target=wasm32-unknown-unknown
cargo build --locked --manifest-path pkg/wasmtime/host/Cargo.toml --features wit-component
build_guest() {
    local variant=$1
    shift
    cargo build --locked --manifest-path "$guest" --target "$target" --release "$@"
    "$host/componentize" "$CARGO_TARGET_DIR/$target/release/workflow_guest.wasm" "bin/$variant.wasm"
}
cargo build --locked --manifest-path pkg/sdk-core/tests/integ_tests/rust/Cargo.toml --features wasm --bin replay-wasm
build_guest original
build_guest changed --features changed
build_guest different --features different-activity
export LIBRARY_PATH="$host${LIBRARY_PATH:+:$LIBRARY_PATH}"
blood build --dev wasmdemo.main -o bin/wasmdemo
DYLD_LIBRARY_PATH="$host" LD_LIBRARY_PATH="$host" bin/wasmdemo "$port" "$queue" bin/original.wasm bin/changed.wasm bin/different.wasm
temporal workflow show --address 127.0.0.1:"$port" --workflow-id "$queue" -o json >bin/wasm.history.json
jq -e --arg queue "$queue" '
    [.events[].eventType | sub("^EVENT_TYPE_"; "") | select(test("WORKFLOW_TASK_(SCHEDULED|STARTED|COMPLETED)$") | not)]
        == ["WORKFLOW_EXECUTION_STARTED","MARKER_RECORDED","UPSERT_WORKFLOW_SEARCH_ATTRIBUTES",
            "ACTIVITY_TASK_SCHEDULED","ACTIVITY_TASK_STARTED","ACTIVITY_TASK_COMPLETED",
            "WORKFLOW_EXECUTION_UPDATE_ACCEPTED","TIMER_STARTED","TIMER_FIRED",
            "WORKFLOW_EXECUTION_UPDATE_COMPLETED","WORKFLOW_EXECUTION_SIGNALED","WORKFLOW_EXECUTION_COMPLETED"]
    and (first(.events[].markerRecordedEventAttributes | select(.)) |
        .markerName == "core_patch" and (.details["patch-data"].payloads[0].data | @base64d | fromjson) == {id:"double-v2", deprecated:false})
    and (first(.events[].activityTaskScheduledEventAttributes | select(.)) |
        .activityId == "1" and .activityType.name == "Double" and .taskQueue.name == $queue and .startToCloseTimeout == "10s")
    and (first(.events[].timerStartedEventAttributes | select(.)) | .timerId == "1" and .startToFireTimeout == "0.250s")
' bin/wasm.history.json >/dev/null
"$host/replay-wasm" "$port" "$queue" bin/original.wasm
echo 'PASS  WebAssembly activity, patch, named stream, async update, queries, signal, Blood and Rust replay, changed activity and result, invalid component'
