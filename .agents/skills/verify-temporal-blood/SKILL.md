---
name: verify-temporal-blood
description: "Verify the temporal-blood SDK after changes to Blood packages, workflows, replay, workers, or interop. Run the offline suite, check a real external package, or drive disposable Temporal servers and retain evidence."
---

# Verify temporal-blood

## Launch

Use Bash at the repository root with Blood 0.0.22, native Clang, Python 3, and Git. On a cold machine run `blood pkg fetch` first. The SDK is a library. It needs no credentials, database, or server for the offline drives.

```bash
set -eo pipefail
export RUN=$(mktemp -d /tmp/temporal-blood-verify.XXXXXXXX)
echo "$RUN"
v=.agents/skills/verify-temporal-blood/scripts/verify.sh
trap '"$v" cleanup' EXIT
"$v" launch
```

Require `ok: check` and `exit=0`. Launch copies the workspace, tests, docs, and scripts into `$RUN/work/sdk`. Use a fresh run after edits. Each run owns its build outputs. Clear any `BLOOD_DB` override before launch to avoid sharing a store.

## Doctor

Run `"$v" doctor` after launch and whenever a drive looks wrong. It reads the launch marker, compares the revision with HEAD, checks that the property and compile-fail scripts are executable, and prints tool versions. A missing Temporal CLI blocks live and parity. The offline and consumer checks can proceed.

## Drive

Read the [feature index](features/README.md). Run all entry points affected by the change. The following sequence covers the three serverless paths.

```bash
"$v" offline
"$v" consumer
"$v" replay
```

The consumer tests both `@derive(temporal.workflow)` and `impl temporal.Workflow<str, bool> for Review`. It resolves committed HEAD through local Git. Its lock step can fetch Blood packages and write the package cache. Run it only on a trusted checkout. The offline and replay drives include working tree changes present at launch.

For live or parity runs use a fresh run per feature so the fixed `bin/` paths and test IDs cannot collide. After Doctor, run these commands from the root. The integration action keeps Git history for upgrade tests and replaces `pkg`, `etc`, `docs`, `workspace.blood`, and `package.lock` with the working tree snapshot taken at launch.

```bash
"$v" integration
record_integration() (
    cd "$RUN/work/integration"
    log=$RUN/$1.log
    shift
    exec >>"$log" 2>&1
    trap 'echo "exit=$?"' EXIT
    set -x
    "$@"
)
```

## Evidence

Keep the action, stdout, stderr, exit code, and revision for each drive. Inspect the resulting workflow value, generated files, lockfile, or exported histories specified in the map. Use the public SDK and CLI paths. Allow simulated activity results only at the SDK test environment boundary. Never substitute a mock for a live server.

Inspect `git status --short` before and after. Verify file changes and network or cache access independently for any dry run. Record an unmet precondition and the blocked entry point. A different passing entry point cannot establish that result.

## Cleanup

Cleanup preserves the integration clone’s parity and upgrade exports under `$RUN`. It also saves logs, JSON, histories, errors, and traces from `bin/` in `$RUN/live/`, including on failure. The repo scripts stop their own child processes and containers. Stop any manually launched server by its recorded PID and wait for it. Never kill by name.

```bash
"$v" cleanup
trap - EXIT
test ! -e "$RUN/work"
grep -H '^exit=' "$RUN"/*.log
ls -l "$RUN"
```

Run cleanup after failed attempts too. It removes only `work`. Logs, the consumer manifest, lockfile, source, and any copied exports remain under `$RUN` until the host clears `/tmp`.

## Helpers

The executable [verify.sh](scripts/verify.sh) takes one action per invocation. Use `"$v" launch`, `"$v" doctor`, `"$v" offline`, `"$v" consumer`, `"$v" replay`, `"$v" integration`, and `"$v" cleanup` as above. Each appends to its own action log. Use one drive at a time per run. Use `/maintain-verification-skill` when the entry points change.
