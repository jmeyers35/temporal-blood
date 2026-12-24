#!/usr/bin/env bash
# Start a Temporal dev server separately. Each trial uses new queues and IDs.
set -euo pipefail
cd "$(dirname "$0")/../../../.."
export TEMPORAL_PORT=${1:?expected Temporal dev server port}
temporal operator cluster health --address "127.0.0.1:$TEMPORAL_PORT" --command-timeout 5s
mkdir -p bin
blood build --dev streams.main -o bin/streams
blood build --dev parity.main -o bin/lifecycle
base=pkg/sdk-core/tests/integ_tests
cargo build --locked --release --manifest-path "$base/rust/Cargo.toml" --target-dir bin/rust
cargo run --locked --manifest-path "$base/ephyra/Cargo.toml" --target-dir bin/ephyra
# Always exercise the minimal alias, even on a short run with a random seed.
python3 pkg/sdk-core/tests/generated_parity.py 0 0 0 false
echo "PASS  generated signal and update IDs, matched outcomes and replay in both SDKs"
