# Replay and history determinism

Check whether a changed worker still makes the same decisions on recorded input.

## Sub-features

- `history-compare` distinguishes harmless metadata differences from changed outcomes.
- `history-replay` checks timers, external close, handler replies, races, and event groups.

## How to get to it (user POV)

Run `just replay` locally. For exported Blood and Rust histories use the [parity journey](parity.md).

## Driving it with Python and Blood

Preconditions include a green offline Doctor. Run `just skill replay`. Verify both sections of `$RUN/replay.log`.

- `just history` must report `OK`, including changes to retry details and failure payloads.
- The native close, event group, handler, update and model tests must run without failures. The close fixture accepts the original timer and rejects changed seconds. The grouped continuation checks field 302 for the correct inner label.

## Gotchas

Python compares histories. The Blood tests exercise the SDK decision path. Run both. Preserve original metadata and event order when investigating a mismatch. A fresh execution does not prove compatibility with old histories.
