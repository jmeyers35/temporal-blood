# Offline SDK checks

Check the same workspace a Blood developer builds before starting a Temporal server.

## Sub-features

- `sdk-check` checks parity links, types, and lint.
- `sdk-test` runs workspace, native property, wire fuzz, and witness tests.
- `sdk-history` checks history comparisons.
- `sdk-derive` checks workflow registration and typed client calls.

## How to get to it (user POV)

After fetching dependencies, run `just checks trybuild` for workspace checks and compile-fail tests. Run `just offline` to include native replay fixtures and formal checks with TLC. The [external consumer](consumer.md) runs separately.

The live suite runs trybuild with an output path to build the changed worker for the replay mismatch test.

## Driving it with Blood and Python

After Doctor passes, run `just skill offline` with writable scratch space. It runs `just checks trybuild` in the snapshot without requiring TLC. Inspect `$RUN/offline.log` in this order.

- `just lint` prints the parity counts, `ok: check` and zero lint findings.
- `just test` reports executed tests and zero failures.
- `just properties` runs eight native test files, a VM fuzz run, and the saved decoder witness. Require all three verdicts to pass.
- `just history` ends in `OK`.
- `just trybuild` prints `PASS` for each case. It checks cross-file registration and verifies that invalid derives, forbidden effects, and mistyped calls produce the expected compiler errors.

## Gotchas

The default `FUZZ_CASES` is 256. Record any override. Blood can label the restored decoder's passing witness `NON-DETERMINISTIC` because the original witness failed. Check the replay verdict and the script exit. The compile-fail checks edit fixtures in a temporary copy.
