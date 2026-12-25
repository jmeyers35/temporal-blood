# Offline SDK checks

Check the same workspace a Blood developer builds before starting a Temporal server.

## Sub-features

- `sdk-check` checks parity links, types, and lint.
- `sdk-test` runs workspace, native property, wire fuzz, and witness tests.
- `sdk-generation` checks history comparisons and generated client types.

## How to get to it (user POV)

Run the offline prefix of `etc/verify` from a checkout with fetched dependencies. Run individual commands in the launched workspace to isolate a failure.

## Driving it with Blood and Python

Preconditions include a green Doctor and writable scratch space. Run `"$v" offline`. Inspect `$RUN/offline.log` in this order.

- `python3 pkg/sdk-core/tests/check_parity.py` prints the parity matrix counts. `blood check` reports `ok: check`.
- `find pkg -type f -name '*.blood' ! -name package.blood -print0 | xargs -0 blood lint` reports zero findings. `blood test` reports executed tests and zero failures.
- `pkg/sdk-core/tests/integ_tests/properties.sh` runs eight native test files, a VM fuzz run, and the saved decoder witness. Require all three verdicts to pass.
- `python3 pkg/sdk-core/tests/test_history.py` ends in `OK`. `pkg/sdk-core/tests/integ_tests/generation.sh` prints both PASS lines. It compares regenerated registries, detects stale input, and rejects a mistyped client call.

## Gotchas

The default `FUZZ_CASES` is 256. Record any override. Blood can label the restored decoder's passing witness `NON-DETERMINISTIC` because the original witness failed. Check the replay verdict and the script exit. Generation edits a temporary copy. Confirm the original registry has no new diff.
