# Run the upstream Temporal features

Run `just features` with Python 3.9 or later, Blood, the OpenSSL 3 development libraries, Git, and the Temporal CLI.
It fetches the [pinned revision](../etc/temporalio-features.pin) into
`.cache/temporalio-features/<sha>` and starts a temporary dev server.
To reuse a checkout at that revision, pass `--features-dir PATH` or set
`TEMPORALIO_FEATURES_DIR`. Keep `features/` and `dockerfiles/dynamicconfig/`
clean, including ignored and untracked files.

```sh
just features activity/standalone
just features 'build_id_versioning/*' 'deployment_versioning/*'
just features reset/reset_and_delete telemetry/metrics
just features 'nexus/*' 'nexus/standalone/*'
just features 'activity/*' signal/basic
just features 'data_converter/*' 'client/http_proxy*' worker_shutdown/poll_complete_on_shutdown
just features --server 127.0.0.1:7233 --namespace default 'query/*'
```

Use a disposable test namespace. `deployment_versioning/aa_clean_old_deployments` deletes
**all deployments older than 24 hours** in that namespace, including on `--server`.
It clears current and ramping versions and skips drainage.

The suite starts real executions and the continuation
test uses workflow ID `TestID`. An existing server needs the relevant dynamic
configuration. Omit `--server` for features with configuration variants.

The driver enables `frontend.workerVersioningDataAPIs` alongside the upstream `frontend.workerVersioningWorkflowAPIs` setting on the temporary server. Enable both on an existing server to run the deprecated build ID version set tests. The Blood ports always run when selected, regardless of `ENABLE_VERSIONING_TESTS`.

The reset driver replays the new run before deleting it. It checks the original run's final event and visibility after deletion. The harness then replays the original run.

Filters change which ports run. The total still counts all upstream directories
with a `feature.*` file except `bugs/go/*`. A port must pass every variant.
Any failure or skip fails the run.

## Add a port

1. Create `features-blood/<upstream path>/feature.blood`. Use distinct workflow
   and driver names across the shared `features` namespace.
2. Write the workflow or activity and a driver that checks the upstream behavior.
   The driver receives a [`FeatureContext`](context.blood) and borrows the client
   that [worker.blood](../pkg/features-harness/worker.blood) opens with `Client.connect`.
   The driver leaves cleanup to the caller.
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
- `build_id_versioning/*` starts and stops local workers with distinct build IDs and resets sticky routing between workers. The activity and child workflow port and the continue-as-new port each run two builds and replay three histories. Like Go, the polling port signals immediately after promoting 1.2. For the next two seconds, it queries `counter` every 200 ms and fails only if a query returns `2`.
- `telemetry/metrics` shares a meter across the client and worker and checks the recorded totals after the workflow completes.
- `deployment_versioning/routing_*` runs two builds on the same queue. Each registers `WaitForSignal`. The driver checks the first completed task before it changes routing or signals the workflow. Replay uses the build that completed the workflow.
- `client/http_proxy*` uses one CONNECT tunnel for the client or, for `nativeconn`, the worker. The driver checks the tunnel count and authentication.
- `worker_shutdown/poll_complete_on_shutdown` runs both server configurations. The driver sets `FEATURE_NAMESPACE_CAPABILITIES` for history assertions.

`tracing/encoded_headers` requires uv 0.13.8 and Python 3.11 or later. It runs the Blood client and worker together, then pairs each with the pinned Python participant on a separate queue. The driver uses the upstream lockfile to install Python dependencies in `bin/features-python`.

`system_nexus/signal_with_start` uses the reserved `__temporal_system` endpoint on a dev server with the upstream configuration variant.

For `nexus/*` selections and `data_converter/transfer_types`, the driver creates an endpoint targeting the feature queue.
When running the harness directly, pass `name:queue:endpoint`. The transfer feature
skips only its standalone Nexus check if the endpoint is absent or the server returns
`Unimplemented`. For standalone Nexus on an existing server, enable `history.enableChasm` and `nexusoperation.enableStandalone`.

Split roles skip replay. Give both processes the same `--server`, `--namespace`,
and `feature/path:task-queue` selection.

1. Start `bin/features-harness` with `--role worker` and one selection.
2. Wait for `FEATURE_WORKER_READY`. A failed TLS startup check exits without this marker.
3. Run the client with `--role client`, then send SIGTERM to the worker.

All roles use the same `ConnectionOptions` for `Client.connect` and
`WorkerOptions.connection`. The [executable](../pkg/features-harness/main.blood)
provides `grpcmtls.Native` even for cleartext. Its [manifest](../pkg/features-harness/package.blood)
authorizes `grpcmtls` directly. That package supplies the OpenSSL link flags.

All roles support TLS and HTTP CONNECT proxies. For mutual TLS, pass both
`--client-cert-path` and `--client-key-path` to each process. Use
`--ca-cert-path` for a private CA and `--tls-server-name` to override the server name.
