#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
mkdir -p bin
blood build --dev pooldemo.main -o bin/pooldemo
port=${1:?expected Temporal server port}
address=127.0.0.1:$port
queue=blood-pool-$(uuidgen)
for name in Ada Bea; do
    temporal workflow start --address "$address" --workflow-id "$queue-$name" --task-queue "$queue" --type Greet --input "\"$name\"" --execution-timeout 12s >/dev/null
done
start_worker() {
    bin/pooldemo "$port" "$queue" >"$1" 2>&1 &
    worker=$!
    trap 'kill -KILL "$worker" 2>/dev/null || true; wait "$worker" 2>/dev/null || true' EXIT
}
shutdown_worker() {
    kill -TERM "$worker"
    for i in {1..80}; do
        if ! kill -0 "$worker" 2>/dev/null; then break; fi
        sleep 0.1
    done
    cat "$1"
    if kill -0 "$worker" 2>/dev/null; then exit 1; fi
    wait "$worker"
    trap - EXIT
    grep -q '^drained$' "$1"
}

start_worker bin/pool.log
for i in {1..100}; do
    if [[ $(grep -c '^activity received$' bin/pool.log || true) == 2 ]]; then break; fi
    sleep 0.1
done
shutdown_worker bin/pool.log
awk '
    /^activity received$/ { received++ }
    /^shutdown requested$/ { if (received == 2 && finished == 0) draining = 1 }
    /^activity finished$/ { finished++ }
    /^drained$/ { if (draining && finished == 2) pass = 1 }
    END { exit !pass }
' bin/pool.log

start_worker bin/resume.log
for name in Ada Bea; do
    temporal workflow result --address "$address" --workflow-id "$queue-$name" -o json |
        jq -e --arg name "$name" '.status == "COMPLETED" and .result == ("Hello, " + $name)' >/dev/null
done
shutdown_worker bin/resume.log
echo "PASS  two concurrent activities, SIGTERM drain and workflow completion after restart"
