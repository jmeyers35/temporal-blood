#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected Temporal dev server port}
export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-"$PWD/bin/rust"}
cargo build --manifest-path pkg/sdk-core/tests/integ_tests/rust/Cargo.toml --locked --release
rust="$CARGO_TARGET_DIR/release/counter-interop"
COUNTER_BIN="$rust" pkg/sdk-core/tests/integ_tests/client.sh "$port"
echo 'PASS  Blood client against Rust worker'
blood build --dev shop.main -o bin/shop
queue=rust-$(uuidgen)
bin/shop "$port" "$queue" &
worker=$!
trap 'kill "$worker" 2>/dev/null || true; wait "$worker" 2>/dev/null || true' EXIT
"$rust" "$port" "$queue" start
echo 'PASS  Rust client against generated Blood worker'
pkg/macros/src/temporal-gen --app pkg/sdk-core/tests/fixtures/approval --check
blood build --dev approvals.main -o bin/approvals
fixture=pkg/sdk-core/tests/fixtures/parity
pkg/macros/src/temporal-gen --check -o "$fixture/registry.blood" "$fixture/workflows.blood"
blood build --dev parity.main -o bin/lifecycle
blood build --dev deployment.main -o bin/deployment
blood build --dev nexusdemo.main -o bin/nexus
python3 pkg/sdk-core/tests/parity.py --skip-build --port "$port"
