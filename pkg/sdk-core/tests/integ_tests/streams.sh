#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected Temporal server port}
queue=streams-$(uuidgen)
mkdir -p bin
blood build --dev streams.main -o bin/streams
bin/streams "$port" "$queue" &
worker=$!
trap 'kill "$worker" 2>/dev/null || true; wait "$worker" || true' EXIT
workflow() {
    temporal workflow "$@" --address "127.0.0.1:$port" --workflow-id "$queue-$kind" --command-timeout 15s -o json
}
start() {
    workflow start --task-queue "$queue" --type "$kind" --input '""' --execution-timeout 60s | jq -er .runId
}
replay() {
    workflow show "$@" >bin/stream.history.json
    bin/streams replay bin/stream.history.json
}
kind=Interleave
start >/dev/null
control=$(workflow query --type __temporal_workflow_metadata | jq -er '.queryResult[0].currentDetails')
workflow update start --name pause --input 1 --update-id paused --wait-for-stage accepted >/dev/null
workflow signal --name draw --input 1 >/dev/null
workflow query --type __temporal_workflow_metadata >/dev/null
workflow signal --name finish --input 1 >/dev/null
workflow update result --update-id paused >bin/paused.json
workflow result | jq -e --arg draws "$control" --slurpfile update bin/paused.json '
    ($draws | split("/")) as $d |
    ($d | unique | length) == 5 and
    $update[0].result == ([$d[1], $d[3]] | join("/")) and
    .result == ([$d[0], $d[1], $d[3], $d[2], $d[4]] | join("/"))
' >/dev/null
replay
echo 'PASS  a workflow, a suspended update and a later signal share one named stream through replay'

kind=Reset
start >/dev/null
old=$(workflow result | jq -er .result)
replay
workflow reset --type LastWorkflowTask --reason streams >/dev/null
workflow result | jq -e --arg old "$old" '
    (.result | split("/")) as $new | ($old | split("/")) as $before |
    $new[0] == $before[0] and ( ($new[1] | split(":")) as $n | ($before[1] | split(":")) as $b |
       $n[0] != $b[0] and $n[1] != $b[1] )
' >/dev/null
replay
echo 'PASS  reset preserves earlier draws and reseeds the next task'

kind=Continue
first=$(start)
workflow result | jq -e '(.result | split("/") | map(split(":"))) as $d | $d[0][0] != $d[1][0] and $d[0][1] != $d[1][1]' >/dev/null
replay --run-id "$first"
replay
echo 'PASS  a continued run has fresh named and UUID streams'
