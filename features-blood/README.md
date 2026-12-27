# Run the upstream Temporal features

Run `just features` with Python 3.9 or later, Blood, Git, and the Temporal CLI.
It fetches the [pinned revision](../etc/temporalio-features.pin) into
`.cache/temporalio-features/<sha>` and starts a temporary dev server.
To reuse a checkout at that revision, pass `--features-dir PATH` or set
`TEMPORALIO_FEATURES_DIR`. Keep `features/` and `dockerfiles/dynamicconfig/`
clean, including ignored and untracked files.

```sh
just features activity/standalone
just features 'nexus/*' 'nexus/standalone/*'
just features 'activity/*' signal/basic
just features --server 127.0.0.1:7233 --namespace default 'query/*'
```

Use a test namespace. The suite starts real executions and the continuation
test uses workflow ID `TestID`. An existing server needs the relevant dynamic
configuration. Omit `--server` for features with configuration variants.

Filters change which ports run. The total still counts all upstream directories
with a `feature.*` file except `bugs/go/*`. A port must pass every variant.
Any failure or skip fails the run.

## Add a port

1. Create `features-blood/<upstream path>/feature.blood`. Use distinct workflow
   and driver names across the shared `features` namespace.
2. Write the workflow or activity and a driver that checks the upstream behavior.
   The driver receives a [`FeatureContext`](context.blood) and borrows a client
   during `Client.with_profile`.
3. Add the path, driver, worker registration, and minimum history count to
   [registry.blood](../pkg/features-harness/registry.blood). Use zero only when
   the feature starts no workflows. Remove the path from [expected.json](expected.json).
4. Run `just features`. After worker shutdown, the suite replays histories for
   the task queue with the live registry. Use `--no-history-check` to debug
   live execution separately.

## Run the worker and client separately

Use `bin/features-harness --list-features` to list ports. Keep the default
combined role for drivers that stop the worker or hold a workflow task.

- `activity/shutdown`, `query/timeout_due_to_no_active_workers`, and `update/worker_restart` stop the worker, wait for it to drain, and restart it.
- `signal/prevent_close` holds a polled workflow task until the server accepts a second signal.
- `continue_as_new/updates_do_not_block_continue_as_new` holds the first task until a second client confirms that the server admitted the update.
- `nexus/sync_handler_error_non_retryable`, `nexus/sync_unexpected_handler_error`, and `nexus/sync_success_codec_retry` check counters shared by the driver and worker.

For Nexus selections, the driver creates an endpoint targeting the feature queue.
When running the harness directly, pass `name:queue:endpoint`. For standalone Nexus
on an existing server, enable `history.enableChasm` and `nexusoperation.enableStandalone`.

Split roles skip replay. Give both processes the same `--server`, `--namespace`,
and `feature/path:task-queue` selection.

1. Start `bin/features-harness` with `--role worker` and one selection.
2. Wait for `FEATURE_WORKER_READY`. A failed TLS startup check exits without this marker.
3. Run the client with `--role client`, then send SIGTERM to the worker.

All roles support TLS and HTTP CONNECT proxies. For mutual TLS, pass both
`--client-cert-path` and `--client-key-path` to each process. Use
`--ca-cert-path` for a private CA and `--tls-server-name` to override the server name.
