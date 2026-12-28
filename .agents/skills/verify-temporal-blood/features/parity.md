# Cross-SDK parity

Compare Blood and Rust executions and replay each SDK's histories on the other SDK.

## Sub-features

- `parity-server` tests server settings, eager work, and standalone operations.
- `parity-pairs` checks observations, event order, and replay across SDKs.

## How to get to it (user POV)

Run `just parity` at the repository root. Use `just pairs` for a focused comparison or replay of existing exports.

## Driving it with uv and Temporal

Preconditions include the integration clone and `record_integration` from the skill. Install uv, Python 3.10+, Temporal CLI, Docker, nc, jq, uuidgen, stable Rust with Cargo, Node, and OpenSSL. Require access to the testcontainers dependency and the Temporal image.

1. Run `record_integration docker docker info`. Require exit zero.
2. Run `record_integration parity just parity`. Require exit zero and a PASS for each client against the other SDK's worker. Check the paired cases for matching history events, observations, and `replayed both ways`.
3. Read the export directory with `pairs=$(sed -n 's/^Histories and worker logs: //p' "$RUN/parity.log")`. Run `record_integration pairs just pairs --replay-pairs "$pairs"`. Require exit zero and a PASS for each saved Blood and Rust history. Inspect the original JSON and worker logs before cleanup.

## Gotchas

`just parity` uses two disposable `temporalio/temporal:1.11.0` containers on dynamically assigned loopback ports. Missing Docker or Temporal CLI blocks the full journey. `just lint` checks parity links and case names without running a server. Never edit exported histories to make replay pass.
