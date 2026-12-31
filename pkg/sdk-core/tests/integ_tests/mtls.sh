#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
mkdir -p bin
if [[ $(uname) == Darwin ]]; then
    prefix=$(brew --prefix openssl@3)
    export LIBRARY_PATH="$prefix/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
    export PATH="$prefix/bin:$PATH"
fi
blood build --dev roots.main -o bin/roots
blood build --dev mtls.main -o bin/mtls
dir=$(mktemp -d /tmp/temporal-mtls.XXXXXXXX)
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
    printf '%s\n' "extendedKeyUsage=$4" "subjectAltName=DNS:$2${5:+,DNS:$5}" > "$dir/$1.ext"
    openssl x509 -req -in "$dir/$1.csr" -CA "$dir/$3.pem" -CAkey "$dir/$3.key" -CAcreateserial \
        -extfile "$dir/$1.ext" -days 1 -out "$dir/$1.pem"
}
root root
root other
leaf server temporal.test root serverAuth localhost
leaf client blood-client root clientAuth
leaf untrusted blood-client other clientAuth

node pkg/sdk-core/tests/mtls.mjs "$dir" "$1" &
server=$!
for i in {1..100}; do
    [[ -s "$dir/port" ]] && break
    kill -0 "$server"
    sleep 0.05
done
read -r port tls_port proxy_port early_port <"$dir/port"
request() {
    TEMPORAL_API_KEY="$1" bin/mtls 127.0.0.1 "$port" "$2" "$dir/$3.pem" "$dir/$4.pem" "$dir/$5.key"
}
reject() {
    local code=$1
    shift
    if "$@" > "$dir/result" 2>&1 || [[ $? != 1 ]] || ! grep -q "^gRPC $code:" "$dir/result"; then
        cat "$dir/result" >&2
        echo "expected gRPC $code for $*" >&2
        exit 1
    fi
}
reject 3 request test-token temporal.test root client server
reject 14 request test-token wrong.test root client client
reject 14 request test-token temporal.test other client client
reject 14 request test-token temporal.test root untrusted untrusted
reject 16 request invalid temporal.test root client client
counts=$(request test-token temporal.test root client client)
[[ $counts =~ ^[0-9]+\ [0-9]+$ ]]
echo "mTLS CountWorkflowExecutions $counts"

for ca in root other; do
    openssl x509 -in "$dir/$ca.pem" -outform DER -out "$dir/$ca.der"
done
reject 14 bin/roots 127.0.0.1 "$tls_port" "$dir/root.der"
grep -Fq CertError.NameMismatch "$dir/result"
reject 14 bin/roots localhost "$tls_port" "$dir/other.der"
grep -Fq CertError.UnknownIssuer "$dir/result"
count=$(bin/roots localhost "$tls_port" "$dir/root.der")
[[ $count =~ ^[0-9]+$ ]]
echo "TLS system roots CountWorkflowExecutions $count"

mkdir "$dir/empty"
system_request() {
    SSL_CERT_FILE="$dir/$1.pem" SSL_CERT_DIR="$dir/empty" TEMPORAL_API_KEY=test-token \
        bin/mtls 127.0.0.1 "$port" "$2" - "$dir/client.pem" "$dir/client.key"
}
reject 14 system_request root wrong.test
reject 14 system_request other temporal.test
counts=$(system_request root temporal.test)
[[ $counts =~ ^[0-9]+\ [0-9]+$ ]]
echo "mTLS system roots CountWorkflowExecutions $counts"

compressed=$(bin/roots localhost "$tls_port" "$dir/root.der" gzip)
[[ $compressed == "$count" ]]
reject 12 bin/roots localhost "$tls_port" "$dir/root.der" unsupported
echo 'PASS  identity and gzip gRPC messages and rejection of unsupported encoding'

reject 7 bin/roots 127.0.0.1 7233 "$dir/root.der" restricted "$proxy_port"
reject 4 bin/roots stall.test 7233 "$dir/root.der" stall "$proxy_port"
reject 14 bin/roots temporal.test 7233 "$dir/root.der" reject "$proxy_port"
reject 14 bin/roots wrong.test 7233 "$dir/root.der" proxy "$proxy_port"
grep -Fq CertError.NameMismatch "$dir/result"
proxied=$(bin/roots temporal.test 7233 "$dir/root.der" proxy "$proxy_port")
[[ $proxied == "$count" ]]
[[ $(bin/roots 127.0.0.1 7234 "$dir" fallback "$proxy_port") == "$count" ]]
[[ -f "$dir/rejected" ]]
echo 'PASS  mTLS tries the next proxy address after a rejected CONNECT'
connections=$(wc -l <"$dir/connections")
reject 14 bin/roots 127.0.0.1 "$port" "$dir" exhausted "$proxy_port"
grep -Fq 'no permitted address connected' "$dir/result"
[[ $(wc -l <"$dir/exhausted") -eq 2 && $(wc -l <"$dir/connections") -eq $connections ]]
echo 'PASS  mTLS refuses direct access after exhausting both proxy addresses'
[[ $(bin/roots 127.0.0.1 "$port" "$dir" mtls fatal) == 0 ]]
[[ -f "$dir/disconnected" ]]
echo 'PASS  mTLS retires a disconnected channel before the next RPC'
mutual=$(TEMPORAL_API_KEY=test-token bin/mtls 127.0.0.1 7234 temporal.test "$dir/root.pem" \
    "$dir/client.pem" "$dir/client.key" localhost "$proxy_port")
[[ $mutual == "$counts" ]]
echo 'PASS  HTTP CONNECT target, Basic authentication, TLS identity, mTLS and proxy rejection'

plugin=$(bin/roots localhost "$tls_port" "$dir/root.der" plugin)
[[ $plugin == "$count" ]]
echo 'PASS  ordered client interceptors, retry, plugin initialization and isolation'

socket="$dir/proxy.sock"
[[ $(bin/roots temporal.test 7233 "$dir/root.der" unix "$socket") == "$count" ]]
reject 14 bin/roots temporal.test 7233 "$dir/root.der" unix "$socket.missing"
[[ $(bin/roots 127.0.0.1 7234 "$dir" mtls unix-mtls) == "$count" ]]
echo 'PASS  authenticated HTTP CONNECT over a Unix socket'

reject 12 bin/roots localhost "$tls_port" "$dir/root.der" unsolicited
for mode in cancel deadline upload; do
    [[ $(bin/roots 127.0.0.1 "$port" "$dir" mtls "$mode") == "$count" ]]
    echo "PASS  mTLS client reuses the connection after an interrupted RPC ($mode)"
done
[[ $(bin/roots 127.0.0.1 "$early_port" "$dir" mtls early) == "$count" ]]
echo 'PASS  mTLS preserves the early gRPC status after a reset and reuses the connection'
[[ $(bin/roots 127.0.0.1 "$port" "$dir" mtls boundary) == 43 ]]
echo 'PASS  mTLS decodes a 4 MiB deflate reply and reuses the connection for zstd'
for encoding in identity gzip; do
    [[ $(bin/roots 127.0.0.1 "$port" "$dir" mtls "$encoding") == "$count" ]]
done
reject 12 bin/roots 127.0.0.1 "$port" "$dir" mtls unsolicited
[[ $(bin/roots 127.0.0.1 "$1" "$dir/root.der" cleartext) == "$count" ]]
[[ $(bin/roots temporal.test 7233 "$dir/root.der" identity "$proxy_port") == "$count" ]]
echo 'PASS  TLS and mTLS negotiate gzip by default and reject unsolicited gzip in identity mode'

blood build --dev profiles.main -o bin/profiles
config_dir="$dir/xdg"
if [[ $(uname) == Darwin ]]; then config_dir="$dir/home/Library/Application Support"; fi
mkdir -p "$config_dir/temporalio"
profile="$config_dir/temporalio/temporal.toml"
cat >"$profile" <<EOF_PROFILE
[profile.default]
address = "127.0.0.1:$tls_port"
tls.server_ca_cert_path = "$dir/root.pem"
tls.server_name = "localhost"
grpc_meta.x_test_compression = "gzip"

[profile.secure]
address = "127.0.0.1:$port"
api_key = "test-token"
grpc_meta.x_blood_client = "example"
tls.server_name = "temporal.test"
tls.server_ca_cert_path = "$dir/root.pem"
tls.client_cert_path = "$dir/client.pem"
tls.client_key_path = "$dir/client.key"
codec.endpoint = "https://codec.test"
codec.auth = "codec-only"
ext.billing.team = "green"
ext.billing.retries = 7
EOF_PROFILE
discover() {
    env -i HOME="$dir/home" XDG_CONFIG_HOME="$dir/xdg" TEMPORAL_CODEC_ENDPOINT=https://override.test \
        TEMPORAL_EXT_BILLING_TEAM=red "$@" bin/profiles
}
[[ $(discover) == "$count" ]]
reject 14 discover TEMPORAL_TLS_SERVER_NAME=wrong.test
grep -Fq CertError.NameMismatch "$dir/result"
[[ $(discover TEMPORAL_PROFILE=secure) == "$count" ]]
[[ $(discover TEMPORAL_PROFILE=secure TEMPORAL_GRPC_META_X_TEST_RESET=yes) == "$count" ]]
[[ -f "$dir/retried" ]]
echo 'PASS  mTLS retry and follow-up share the connection after REFUSED_STREAM'
reject 3 discover TEMPORAL_PROFILE=secure TEMPORAL_TLS_CLIENT_KEY_PATH="$dir/server.key"
reject 14 discover TEMPORAL_PROFILE=secure TEMPORAL_TLS_SERVER_NAME=wrong.test
reject 14 discover TEMPORAL_PROFILE=secure TEMPORAL_TLS_SERVER_CA_CERT_PATH="$dir/other.pem"
reject 3 discover TEMPORAL_PROFILE=secure TEMPORAL_TLS_DISABLE_HOST_VERIFICATION=true
[[ $(env -i TEMPORAL_CONFIG_FILE="$dir/absent" TEMPORAL_TLS_SERVER_NAME=wrong.test \
    TEMPORAL_CODEC_ENDPOINT=https://override.test bin/profiles "$profile") == "$count" ]]
sed '/^tls.client_.*_path =/d' "$profile" >"$dir/inline.toml"
[[ $(discover TEMPORAL_CONFIG_FILE="$dir/inline.toml" TEMPORAL_PROFILE=secure \
    TEMPORAL_TLS_CLIENT_CERT_DATA="$(cat "$dir/client.pem")" \
    TEMPORAL_TLS_CLIENT_KEY_DATA="$(cat "$dir/client.key")") == "$count" ]]
[[ $(discover TEMPORAL_GRPC_META_X_TEST_COMPRESSION=identity) == "$count" ]]
echo 'PASS  default profile discovery, SNI, verified client certificates, codec, extensions and explicit isolation'

blood build --dev mtlsworker.main -o bin/mtlsworker
queue=blood-mtls-$(uuidgen)
worker() {
    python3 -c 'import os, signal, sys; signal.alarm(20); os.execv(sys.argv[1], sys.argv[1:])' \
        bin/mtlsworker "$1" "$queue" "${@:2}"
}
sed 's|/client\.pem|/untrusted.pem|;s|/client\.key|/untrusted.key|' "$profile" >"$dir/untrusted.toml"
reject 14 worker "$dir/untrusted.toml"
sed '/^tls.client_.*_path =/d' "$profile" >"$dir/missing.toml"
reject 14 worker "$dir/missing.toml"
[[ ! -e "$dir/worker-rpcs" ]]
address=127.0.0.1:$1
check_worker() {
    : > "$dir/worker-rpcs"
    temporal workflow start --address "$address" --workflow-id "$queue" --task-queue "$queue" \
        --type Greeting --input '"Ada"' --execution-timeout 20s >/dev/null
    worker "$profile" "$@"
    temporal workflow result --address "$address" --workflow-id "$queue" --command-timeout 5s -o json |
        jq -e '.status == "COMPLETED" and .result == "Hello, Ada!"' >/dev/null
    for rpc in PollWorkflowTaskQueue PollActivityTaskQueue RespondWorkflowTaskCompleted \
        RecordActivityTaskHeartbeat RespondActivityTaskCompleted ShutdownWorker; do
        grep -qx "$rpc" "$dir/worker-rpcs" || { echo "missing mTLS RPC $rpc" >&2; exit 1; }
    done
}
check_worker
echo 'PASS  mTLS worker rejects missing and untrusted certificates, runs a sticky workflow and heartbeating activity, and shuts down'
queue="$queue-unix"
check_worker "$socket"
echo 'PASS  mTLS worker polls, completes tasks and shuts down through a Unix CONNECT proxy'

leaf harness blood-harness root clientAuth
blood build --dev features_harness.main -o bin/features-harness
python3 pkg/sdk-core/tests/integ_tests/mtls_harness.py "$dir" "$port"
