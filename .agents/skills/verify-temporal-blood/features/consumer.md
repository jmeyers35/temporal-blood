# External Blood package

A standalone review app imports `temporal` and runs its own typed workflow with explicit dependency grants.

## Sub-features

- `consumer-lock` resolves `pkg` at the local Git revision.
- `consumer-deny` detects missing authority for `schedule`.
- `consumer-run` checks and tests `Approve`.

## How to get to it (user POV)

Create a package outside the workspace. Declare the SDK as a Git dependency with `path: "pkg"`. Use `blood pkg lock`, `blood check`, and `blood test` there.

## Driving it with Blood

Preconditions include a committed SDK revision and a writable Blood package cache. Run `"$v" consumer` once per launch.

- Inspect `$RUN/package.blood` for direct capabilities, transitive grants, and the two FFI approvals. Check the `temporal` entry in `$RUN/package.lock` against `git rev-parse HEAD`.
- Read `$RUN/denied.log`. With the schedule grant removed, Blood must reject the `temporal -> http -> schedule` path and request `.Clock`.
- Check `$RUN/consumer.log` for the restored `ok: check` and one executed, passing test. Read `$RUN/review.blood` to confirm that `temporal.test_workflow` returned true for reviewer `ada`.

## Gotchas

`BLOOD_PKG_ALLOW_LOCAL=1` lets sibling packages resolve through local Git in the child process. Blood still enforces grants. A resolver error or an unrelated compiler failure cannot prove denial. Uncommitted SDK changes need the offline drive until committed.
