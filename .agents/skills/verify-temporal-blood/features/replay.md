# Replay and history determinism

Check whether a changed worker still makes the same decisions on recorded input.

## Sub-features

- `history-compare` distinguishes harmless metadata differences from changed outcomes.
- `history-replay` checks timers, external close, handler replies, races, and event groups.

## How to get to it (user POV)

Run the history comparison tests and replay fixtures locally. For exported Blood and Rust histories use the [parity journey](parity.md).

## Driving it with Python and Blood

Preconditions include a green offline Doctor. Run `"$v" replay`. Verify both sections of `$RUN/replay.log`.

- `python3 pkg/sdk-core/tests/test_history.py` must report `OK`, including changes to retry details and failure payloads.
- `blood test pkg/sdk-core/tests/{close,event_groups,handlers,updates,model}_tests.blood --engine native` must execute tests with no failures. The close fixture accepts the original timer and rejects changed seconds. The grouped continuation checks field 302 for the correct inner label.

## Gotchas

Python compares histories. The Blood tests exercise the SDK decision path. Run both. Preserve original metadata and event order when investigating a mismatch. A fresh execution does not prove compatibility with old histories.
