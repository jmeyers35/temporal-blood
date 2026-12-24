#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
mkdir -p bin
blood build --dev nexusdemo.main -o bin/nexus
port=${1:?expected a standalone Nexus server port}
address=127.0.0.1:$port
queue=direct-$(uuidgen | tr '[:upper:]' '[:lower:]')
endpoint() { temporal operator nexus endpoint "$@" --address "$address" --name "$queue"; }

endpoint create --target-namespace default --target-task-queue "$queue" >/dev/null
trap 'endpoint delete >/dev/null' EXIT
bin/nexus "$port" terminate "$queue"
bin/nexus "$port" workflow "$queue" &
worker=$!
bin/nexus "$port" nexus "$queue" &
handler=$!
cleanup() {
    kill "$worker" "$handler" 2>/dev/null || true
    wait "$worker" "$handler" 2>/dev/null || true
    endpoint delete >/dev/null
}
trap cleanup EXIT
bin/nexus "$port" standalone "$queue"
echo 'PASS  standalone Nexus result, typed failure, cancellation, termination and paginated visibility'
