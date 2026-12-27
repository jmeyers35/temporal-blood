# Run the upstream Temporal features

Run `just features` with Python 3.9 or later, Blood, Git, and the Temporal CLI.
The driver fetches the [pinned revision](../etc/temporalio-features.pin) into
`.cache/temporalio-features/<sha>` and starts a temporary dev server.
Use `--features-dir PATH` or set `TEMPORALIO_FEATURES_DIR` to reuse a checkout at that revision.
Keep `features/` and `dockerfiles/dynamicconfig/` clean. The driver rejects local changes
and untracked files in either directory, including ignored files.

```sh
just features activity/standalone
just features 'deployment_versioning/*'
just features 'nexus/*' 'nexus/standalone/*'
just features 'activity/*' signal/basic
just features 'data_converter/*' 'client/http_proxy*' worker_shutdown/poll_complete_on_shutdown
just features --server 127.0.0.1:7233 --namespace default 'query/*'
```

Use a disposable test namespace. `deployment_versioning/aa_clean_old_deployments` deletes
**all deployments older than 24 hours** in that namespace, including on `--server`.
It clears current and ramping versions and skips drainage. A fresh dev server has
no old deployments, so the cleanup workflow lists deployments and returns `Cleaned 0 deployments`.

The suite starts real executions, and the continuation test uses
the upstream workflow ID `TestID`. An existing server needs the relevant dynamic
configuration. Features with server configuration variants require the temporary server.

Every run checks the full inventory, even with a filter. The denominator counts all
upstream directories with a `feature.*` file except `bugs/go/*`. The numerator counts
selected ports that passed every variant. A failure or skip fails the run.

## Add a port

1. Create `features-blood/<upstream path>/feature.blood`. The directories mirror upstream
   paths. All ports share one Blood package and the `features` namespace so the binary
   can import them without a manifest per feature. Use distinct workflow and driver names.
2. Write the workflow or activity and a driver that checks the upstream behavior.
   The driver receives [FeatureContext](context.blood) and a client borrowed for the
   duration of `Client.with_profile`.
3. Add the path, driver, worker registration, and minimum history count to
   [registry.blood](../pkg/features-harness/registry.blood). Use zero only when the feature
   starts no workflows. Remove the path from [expected.json](expected.json).
4. Run `just features`. After worker shutdown the harness lists executions by task queue
   and replays each history with the live registry. Use `--no-history-check` to isolate
   live execution while debugging.

The driver runs one selection per process so a crash or missing summary identifies
the affected feature. Combined and client modes accept multiple selections and write
one JSON line per selection. Use `bin/features-harness --list-features` to inspect the registry.

Use the default combined role for drivers that control their local worker.

* `activity/shutdown`, `query/timeout_due_to_no_active_workers`, and `update/worker_restart`
  stop the worker, wait for it to drain, and restart it.
* `signal/prevent_close` holds a polled workflow task until the server accepts a second signal.
* `continue_as_new/updates_do_not_block_continue_as_new` holds the first task until
  a second client confirms that the server admitted the update.
* `nexus/sync_handler_error_non_retryable`, `nexus/sync_unexpected_handler_error`, and
  `nexus/sync_success_codec_retry` check counters shared by the driver and worker.
* `deployment_versioning/routing_*` runs two builds on the same queue. Each registers
  `WaitForSignal`. The driver checks the first completed task before it changes routing
  or signals the workflow. Replay uses the build that completed the workflow.
* `client/http_proxy*` uses one CONNECT tunnel for the client or, for `nativeconn`, the worker.
  The driver checks the tunnel count and authentication.
* `worker_shutdown/poll_complete_on_shutdown` runs both server configurations.
  The driver sets `FEATURE_NAMESPACE_CAPABILITIES` for history assertions.

For Nexus selections and `data_converter/transfer_types`, the driver creates an endpoint targeting the feature queue.
When running the harness directly, pass `name:queue:endpoint`. For standalone Nexus
on an existing server, enable `history.enableChasm` and `nexusoperation.enableStandalone`.

For split roles, start `--role worker` with exactly one selection.
Wait for `FEATURE_WORKER_READY`, which the worker prints once all enabled pollers have connected.
For TLS connections, the worker first calls `GetSystemInfo` with the configured credentials.
If the call fails, the worker exits with a failed result and never prints the marker.
Run `--role client` with the same queue, then send SIGTERM to the worker.
Split roles omit replay.

All roles support server TLS, mutual TLS, and HTTP CONNECT proxies. For mutual TLS,
pass both `--client-cert-path` and `--client-key-path` to each process. Use
`--ca-cert-path` for a private CA and `--tls-server-name` to override the server name.
