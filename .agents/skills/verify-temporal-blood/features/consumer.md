# External Blood package

A standalone review app imports `temporal` and runs its own typed workflow with explicit dependency grants.

## Sub-features

- `consumer-lock` resolves `pkg` at the local Git revision.
- `consumer-deny` detects missing authority for `schedule`.
- `consumer-run` checks and tests `Approve` and the signal, query, and update handlers on `Review`.

## How to get to it (user POV)

Create a package outside the workspace. Declare the SDK as a Git dependency with `path: "pkg"`. `just skill consumer` locks, checks and tests the external package.

## Driving it with Blood

Preconditions include a committed SDK revision and a writable Blood package cache. Run `just skill consumer` once per launch.

- Inspect `$RUN/package.blood` for direct capabilities, transitive grants, and the two FFI approvals. Check the `temporal` entry in `$RUN/package.lock` against `git rev-parse HEAD`.
- Read `$RUN/denied.log`. With the schedule grant removed, Blood must reject the `temporal -> http -> schedule` path and request `.Clock`.
- Check `$RUN/consumer.log` for the restored `ok: check` and two executed, passing tests. Inspect `$RUN/review.blood` for `impl temporal.Workflow<str, bool> for Review` and `review: temporal.WorkflowRegistration<Review, str, bool> = temporal.register_workflow(Review.definition())`.
- Check that `Approve` returns `true` for `ada`. In `Review`, the `approved` query must return `false` for `bob` and `true` after the `rename` signal sets the reviewer to `ada`. The `approve` update returns `true`. Blood also type-checks the client calls in `drive` with Net, Poll, Clock, and Random.

## Gotchas

`BLOOD_PKG_ALLOW_LOCAL=1` lets sibling packages resolve through local Git in the child process. Blood still enforces grants. A resolver error or an unrelated compiler failure cannot prove denial. Uncommitted SDK changes need the offline drive until committed.
