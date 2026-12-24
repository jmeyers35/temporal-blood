#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
command -v nc >/dev/null
mkdir -p bin
blood build --dev localenv.main -o bin/localenv
result=$(bin/localenv 2>bin/local-env-ports) || { cat bin/local-env-ports >&2; exit 1; }
[[ $result == 42 ]]
[[ $(wc -l <bin/local-env-ports) -eq 2 ]]
while read -r port; do
    [[ $port =~ ^[0-9]+$ ]]
    if nc -z 127.0.0.1 "$port"; then
        echo "dev server still listening on $port" >&2
        exit 1
    fi
done <bin/local-env-ports
echo 'PASS  local test server, isolated workflow result, cleanup after success and failure'
