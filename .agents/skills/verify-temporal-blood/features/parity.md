# Cross-SDK parity

Compare real Blood and Rust executions and check an old handler history against a new worker.

## Sub-features

- `parity-server` tests server settings, eager work, and standalone operations.
- `parity-pairs` checks observations, event order, and replay across SDKs.
- `parity-upgrade` resumes a versionless handler run on the new worker.

## How to get to it (user POV)

Run `etc/verify-parity` in a full Git checkout. Use `pkg/sdk-core/tests/parity.py` for a focused comparison or replay of existing exports.

## Driving it with uv and Temporal

Preconditions include the integration clone and `record_integration` from the skill. Install uv, Python 3.10+, Temporal CLI, Docker, nc, jq, uuidgen, Cargo, Node, and OpenSSL. Require access to the testcontainers dependency and the Temporal image.

- Run `record_integration legacy git cat-file -e 18b11d305461a2fd81b0a0e9353be53ce04eb66d` and `record_integration docker docker info`. Both must exit zero.
- Run `record_integration parity etc/verify-parity`. Require the full exit status, Blood and Rust client PASS lines, paired observations, and the old-to-new worker replay PASS. The upgrade asserts result 18 and checks the retained marker order.
- In this fresh clone run `pairs=$(ls -td "$RUN"/work/integration/bin/parity/* | head -1)` and `record_integration pairs python3 pkg/sdk-core/tests/parity.py --replay-pairs "$pairs"`. Require both directions to pass for the saved exports. Inspect the original JSON and worker logs. Cleanup copies `bin/parity` and `bin/upgrade` to `$RUN`.

## Gotchas

`etc/verify-parity` uses two disposable `temporalio/temporal:1.11.0` containers on dynamically assigned loopback ports. Missing Docker, Temporal CLI, or the legacy Git object blocks the full journey. Use the directory printed by the current run if several exports exist. `check_parity.py` checks documentation links only. Never edit exported histories to make replay pass.
