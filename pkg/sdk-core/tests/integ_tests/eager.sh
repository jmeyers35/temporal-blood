#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected a Temporal test server port}
address=127.0.0.1:$port
mkdir -p bin
blood build --dev pooldemo.main -o bin/pooldemo
modes=(worker-limited pair spent limited disabled opt-out)
if [[ ${2:-} == declined ]]; then modes=(worker-limited pair); fi
for mode in "${modes[@]}"; do
    queue=eager-$(uuidgen)
    log=bin/eager-$mode.log
    bin/pooldemo "$port" "$queue" "$mode" >"$log" 2>&1 &
    worker=$!
    trap 'kill -KILL "$worker" 2>/dev/null || true; wait "$worker" 2>/dev/null || true; cat "$log"' EXIT
    for i in {1..100}; do
        if grep -q '^polling ' "$log"; then break; fi
        sleep .05
    done
    grep -q '^polling ' "$log"
    rounds=2
    if [[ $mode == spent ]]; then rounds=1; fi
    for ((round=1; round<=rounds; round++)); do
        if [[ $mode == worker-limited ]]; then
            polls=$round
            if [[ ${2:-} == declined ]]; then polls=$((2 * round - 1)); fi
            for i in {1..100}; do
                if (( $(grep -c '^polling ' "$log") >= polls )); then break; fi
                sleep .05
            done
            (( $(grep -c '^polling ' "$log") >= polls ))
            sleep .6
        fi
        id=$queue-$round
        input=pair
        if [[ $mode == opt-out ]]; then input=opt-out; fi
        temporal workflow start --address "$address" --workflow-id "$id" --task-queue "$queue" \
            --type Greet --input "\"$input\"" --execution-timeout 12s >/dev/null
        temporal workflow result --address "$address" --workflow-id "$id" -o json |
            jq -e '.status == "COMPLETED" and .result == "Hello, one and Hello, two"' >/dev/null
        temporal workflow show --address "$address" --workflow-id "$id" -o json |
            jq -e '[.events[].activityTaskStartedEventAttributes | select(.) | .attempt] == [1, 1]' >/dev/null
    done
    kill -TERM "$worker"
    wait "$worker"
    cat "$log"
    trap - EXIT
    [[ $(grep -cx 'activity finished' "$log") == $((2 * rounds)) ]]
    if [[ $mode == pair || $mode == worker-limited ]]; then
        [[ $(grep -c "^${2:-eager}" "$log") == 2 ]]
        [[ $(grep -Ec '^(eager |declined)' "$log") == 2 ]]
    elif grep -Eq '^(eager |declined)' "$log"; then exit 1; fi
    if [[ $mode == worker-limited && ${2:-} != declined ]]; then
        awk -v interval_ns=500000000 -v rpc_allowance_ns=125000000 '
             /^(polling|eager) / { if (n++ && $2 - last < interval_ns - rpc_allowance_ns) exit 1; last=$2 }
             END { if (n < 4) exit 1 }' "$log"
    fi
    echo "PASS  $mode activity dispatch"
done
