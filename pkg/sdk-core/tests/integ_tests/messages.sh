#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected Temporal server port}
queue=counter-$(uuidgen)
mkdir -p bin
blood build --dev counter.main -o bin/counter
bin/counter "$port" "$queue" &
worker=$!
trap 'kill "$worker" 2>/dev/null || true; wait "$worker" 2>/dev/null || true' EXIT
workflow() {
    temporal workflow "$@" --address "127.0.0.1:$port" --workflow-id "$queue" --command-timeout 10s -o json
}
workflow start --type Counter --task-queue "$queue" --input 5 --execution-timeout 60s >/dev/null
workflow query --type count | jq -e '.queryResult == [5]' >/dev/null
workflow update execute --name set --input 11 | jq -e '.result == 11' >/dev/null
if rejection=$(workflow update execute --name set --input=-1 2>&1); then
    echo "invalid update succeeded" >&2
    exit 1
fi
grep -Fq 'the counter cannot be negative' <<<"$rejection" || { echo "$rejection" >&2; exit 1; }
kill "$worker"
wait "$worker" 2>/dev/null || true
bin/counter "$port" "$queue" &
worker=$!
workflow query --type count | jq -e '.queryResult == [11]' >/dev/null
workflow signal --name add --input 3 >/dev/null
workflow query --type count | jq -e '.queryResult == [14]' >/dev/null
workflow signal --name finish --input '"done"' >/dev/null
workflow result | jq -e '.status == "COMPLETED" and .result == 14' >/dev/null
workflow query --type count | jq -e '.queryResult == [14]' >/dev/null
echo 'PASS  query, accepted and rejected updates, worker restart, signal and closed-workflow query'
