#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
mkdir -p bin
if [[ $(uname) == Darwin ]]; then
    prefix=$(brew --prefix openssl@3)
    export LIBRARY_PATH="$prefix/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
    export PATH="$prefix/bin:$PATH"
fi
blood build --dev mtls.main -o bin/mtls
dir=$(mktemp -d bin/mtls.XXXXXXXX)
cleanup() {
    if [[ -n ${server:-} ]]; then
        kill "$server" 2>/dev/null || true
        wait "$server" 2>/dev/null || true
    fi
    rm -rf "$dir"
}
trap cleanup EXIT

root() {
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 \
        -subj "/CN=$1" -keyout "$dir/$1.key" -out "$dir/$1.pem" -addext basicConstraints=critical,CA:TRUE
}
leaf() {
    openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=$2" \
        -keyout "$dir/$1.key" -out "$dir/$1.csr"
    printf '%s\n' "extendedKeyUsage=$4" "subjectAltName=DNS:$2" > "$dir/$1.ext"
    openssl x509 -req -in "$dir/$1.csr" -CA "$dir/$3.pem" -CAkey "$dir/$3.key" -CAcreateserial \
        -extfile "$dir/$1.ext" -days 1 -out "$dir/$1.pem"
}
root root
root other
leaf server temporal.test root serverAuth
leaf client blood-client root clientAuth
leaf untrusted blood-client other clientAuth

node pkg/sdk-core/tests/mtls.mjs "$dir" "$1" &
server=$!
for i in {1..100}; do
    [[ -s "$dir/port" ]] && break
    kill -0 "$server"
    sleep 0.05
done
port=$(cat "$dir/port")
request() {
    TEMPORAL_API_KEY="$1" bin/mtls 127.0.0.1 "$port" "$2" "$dir/$3.pem" "$dir/$4.pem" "$dir/$5.key"
}
reject() {
    local code=$1
    shift
    if request "$@" > "$dir/result" 2>&1 || ! grep -q "^gRPC $code:" "$dir/result"; then
        cat "$dir/result" >&2
        echo "expected gRPC $code for $*" >&2
        exit 1
    fi
}
reject 3 test-token temporal.test root client server
reject 14 test-token wrong.test root client client
reject 14 test-token temporal.test other client client
reject 14 test-token temporal.test root untrusted untrusted
reject 16 invalid temporal.test root client client
counts=$(request test-token temporal.test root client client)
[[ $counts =~ ^[0-9]+\ [0-9]+$ ]]
echo "mTLS CountWorkflowExecutions $counts"
