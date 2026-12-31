# Temporal Blood SDK reference

## Worker registration

The [hello worker](../pkg/sdk/examples/hello/main.blood) registers one workflow with `temporal.register(GreetingWorkflow.Registry {})`. The [shop registry](../pkg/sdk/examples/shop/main.blood) combines several workflows and message handlers.

Use `@derive(temporal.workflow)` for a registry and the `start_child_workflow` and `start_child_workflow_with_options` helpers. To [start the workflow](../README.md#start-a-workflow), pass a `temporal.WorkflowDefinition` to `client.start_workflow`. Use the function name as the definition's `name`.

Temporal records derived workflow and activity function names in history. Keep those names and the matching registry strings stable across deployments.

```blood
@derive(temporal.registry)
pub struct Workflows {
	@temporal.registry(workflow: "GreetingWorkflow")
	greeting: GreetingWorkflow.Registry = GreetingWorkflow.Registry {}
	@temporal.registry(activity: "greet")
	greet: greet.Metadata = greet.Metadata {}
}
```

Activity metadata selects the [result encoding](#results-and-messages). Pass the remote and local activity callbacks to `worker`.

```blood
temporal.register(Workflows {}).worker(options, greet.remote, greet.local_outcome)?
```

Use `worker_with_observer` to receive worker events. The [shop worker](../pkg/sdk/examples/shop/main.blood) writes retry and task errors from `event.task_error()` to stderr.

The [workflow interceptor example](../pkg/sdk-core/tests/fixtures/parity/main.blood) rewrites signal arguments and attaches a timer summary. Call `Registered.intercept` in the order you want to process incoming calls. Commands visit the interceptors in reverse order. Use the same chain for live work and replay.

## Workflow handlers

Implement `temporal.Workflow<Input, Output>` on your workflow state. Workflow state must satisfy `std.Storable` so the worker can update it during replay. Register the same callbacks on every call to `handlers`. Put workflow logic in the callbacks. The [Reminder workflow](../pkg/sdk/examples/shop/workflows.blood) starts without input, accepts a signal, and answers a query.

```blood
@derive(Copy, Eq, std.Json)
pub struct Reminder {
	seconds: u64 = 2
}

pub fn Reminder.definition() -> temporal.WorkflowDefinition<Reminder, temporal.Arguments, u64> {
	temporal.WorkflowDefinition { name: "Reminder" }
}

pub fn Reminder.change() -> temporal.SignalDefinition<Reminder, u64> {
	temporal.SignalDefinition { name: "change" }
}

pub fn Reminder.delay() -> temporal.QueryDefinition<Reminder, temporal.Arguments, u64> {
	temporal.QueryDefinition { name: "delay" }
}

impl temporal.Workflow<temporal.Arguments, u64> for Reminder {
	fn handlers(mut h: temporal.Handlers<Reminder, temporal.Arguments, u64>) {
		h.init0 { => Reminder {} }
		h.run { mut wf => try Reminder.run(mut wf) }
		h.signal(Reminder.change(), "u64", Reminder.signal_change)
		h.query(Reminder.delay(), Reminder.query_delay)
	}
}

pub fn Reminder.registry() -> temporal.WorkflowRegistration<Reminder, temporal.Arguments, u64> {
	temporal.register_workflow(Reminder.definition())
}
```

Add the registration to your `@derive(temporal.registry)` struct.

```blood
	@temporal.registry(workflow: "Reminder")
	reminder: temporal.WorkflowRegistration<Reminder, temporal.Arguments, u64> = Reminder.registry()
```

Use `init` for a workflow with input or `init0` for one without input. Omit `run` to process messages indefinitely.

Signals have no reply. Record business rejections in workflow state and return normally. To reject a request before acceptance and notify the caller, use an update validator.

Call `h.main_writes()` when the main workflow uses `modify`, as in [Approval](../pkg/sdk-core/tests/fixtures/approval/workflows.blood). Deferred signals and updates enable concurrent execution automatically.

Overlapping handlers can finish out of order. For exclusive access, enforce a reservation or a queue in workflow code. Call `modify` before a wait to make a change visible to other handlers. Re-read state after each wait.

If an accepted update fails, its earlier writes persist. Use the completion reducer for changes that require success. An increment in both `modify` and the reducer counts twice.

The default policy, `.Abandon`, leaves handlers unfinished on return or continue-as-new. Set `h.policy(.Wait)` to wait before closing. If the result depends on handler writes, call `wf.wait_for_handlers()?` in `run` before reading state, as in [Counter](../pkg/sdk/examples/shop/workflows.blood).

## Workflow context

Workflow functions and deferred handlers receive `temporal.WorkflowContext`. Call `wf.info()` to read `temporal.WorkflowInfo`, including the workflow ID, run IDs, and task queue. Use `wf.workflow_id()` for the ID and `wf.workflow_time()` for the deterministic clock. `wf.base()` borrows the low-level `temporal.BaseWorkflowContext` for this activation.

`wf.wait_condition(seconds, predicate)` checks the predicate on each activation through the deadline. It returns false on timeout. Zero seconds checks once.

Read `wf.cancellation_reason()` in a cancellation handler. It returns `.None` if no reason was supplied or the request has yet to arrive. Use [`Handlers.complete_on_cancel`](../features-blood/workflow_cancellation/reason/feature.blood) to return a successful workflow result on cancellation.

### Child and external workflows

Use `Inspection.start_child_workflow_with_options(mut wf, input, options)` to pass [child timeouts](../pkg/sdk/examples/timer_examples/workflows.blood). Use `Inspection.start_child_workflow(mut wf, input, id)` to supply only the child workflow ID.

To [signal a child](../features-blood/child_workflow/signal/feature.blood), call `definition.start_child_workflow(mut wf, input, options)`. The returned `StartedChildWorkflow` exposes the initial `run_id`. Wait for `child.signal(mut wf, signal, input)?` and then for `child.result()`. The signal follows the child across continue-as-new.

Call `child.cancel(mut wf, reason)` to cancel a started child. `ChildWorkflowOptions.cancel_type` defaults to `.WaitCancellationCompleted`. Use `.WaitCancellationRequested` to wait for acknowledgment or `.TryCancel` to return immediately. `.Abandon` resolves the handle as canceled without sending a request. Set `parent_close_policy` separately to control what happens when the parent closes.

`wf.side_effect<T>` records the callback result in a `SideEffect` marker. Replay reads that value without running the callback. A task retry can rerun it before the marker commits. State projection for update validation and partial replay both suspend at an unavailable value. Low-level workflow handlers must propagate `temporal.internal.Suspended` from `BaseWorkflowContext.side_effect`.

Use `wf.signal_workflow` and `wf.cancel_external_workflow` to contact another execution. Pass the returned `CancellableFuture<bool>` to `wf.wait` or `wf.race`. Before dispatch, `wf.cancel` replaces the request with a cancellation marker. Canceling a sent request that still awaits acknowledgment fails the workflow task with `external request already sent`. Canceling a completed request has no effect.

[`wf.signal_with_start_workflow`](../features-blood/system_nexus/signal_with_start/feature.blood) returns the target execution in the same namespace. Set `id_conflict_policy: .UseExisting` to signal a running workflow. Leave `request_id` empty for System Nexus. The server must enable `history.enableSignalWithStartFromWorkflow`.

### Continue-as-new

Continue-as-new inherits the current memo, search attributes, and workflow retry policy. Set `ContinueAsNewOptions.memo` or `.search_attributes` to `.Some(fields)` to replace the map. Set `.retry_policy` to override the inherited policy. To forward headers, pass `headers: wf.info().header.clone()`. Otherwise, the new run has no headers.

## Failures and retries

### Workflows and updates

`WorkflowError.application(message)` fails the workflow without retry. Use `WorkflowError.retryable(message)` to let the workflow retry policy decide. If an accepted update returns either error, only that request fails. `WorkflowError.task(message)` fails the current workflow task even inside an accepted update. Temporal can retry the task with the same input.

After acceptance, `WorkflowError.application` or `WorkflowError.retryable` produces an `UpdateFailure` with an empty `error_type` and `non_retryable == false`. Replay checks the failure and its cause but ignores the outer Python traceback.

### Child failures and external requests

`WorkflowError.child()` returns an `Option<ChildWorkflowExecutionError>`. Check `kind`, `cause`, and `retry_state` to distinguish a rejected start, application failure, timeout, cancellation, or termination. A rejected start includes the `StartChildWorkflowExecutionFailedCause`.

A rejected child start advances the workflow clock to the task that delivered the rejection. Rust histories use the initial child run ID for failures. Blood and Python histories use the terminal run ID. `WorkflowError.external()` identifies failed signals and cancellation requests.

### Activities

A derived activity converts a message-only `Failure` to a permanent `ActivityFailure`. Use `ActivityFailure.retryable` to allow retries. Activity failures can carry a retry delay and last heartbeat details. Converters use `ApplicationFailure` to preserve nested causes and unknown wire fields. `ApplicationFailure.new` defaults to retryable.

`WorkflowError.activity()` returns an `Option<ActivityExecutionError>` for both local and remote activities. A local marker has no server retry state, so `retry_state` is zero. Server failures populate `non_retryable`.

## Activity information

For a remote activity that records heartbeats, use `@derive(temporal.heartbeat_activity)` and take a `temporal.ActivityContext` first. Call `ctx.info()` for the same [`ActivityInfo`](../pkg/sdk/src/activity.blood) that ordinary activities receive.

In the [upload worker](../pkg/sdk/examples/activity_heartbeating/main.blood), the activity callback passes the task to `with_heartbeat_failure`. The client creates the context, runs `Transfer.invoke_heartbeat`, and preserves the last checkpoint on failure.

```blood
registered.run(options, stop, { mut client, task =>
	client.with_heartbeat_failure(task, Transfer.invoke_heartbeat)
}, { _ => {} })?
```

Read the workflow namespace as `info.r#namespace` and the worker's polling namespace as `info.ns`. Timestamps use Unix milliseconds. Timeouts, including `heartbeat_timeout`, use milliseconds. `ActivityInfo` excludes the task token.

Local activities use the workflow's task queue. Fields unavailable on `LocalActivity` default to empty strings or headers, zero, `.None`, or the default priority. Pass `temporal.unknown_local_activity` when the worker has no local activities.

## Activity dispatch

`Client.execute_intercepted_activity` requires the result type to implement both `std.Json` and `std.Storable`. The interceptor takes ownership of the outcome.

### Cancellation

Set `ActivityOptions.cancellation_type` before scheduling a remote activity. Cancellation before dispatch suppresses the start.

| Mode | Behavior after dispatch |
| --- | --- |
| `.WaitCancellationCompleted` | Wait for the server outcome. This is the Blood default. |
| `.TryCancel` | Request cancellation and immediately resolve the handle as canceled. |
| `.Abandon` | Resolve the handle as canceled without sending a request. |

The activity can continue in either immediate mode. [Rust defaults to TryCancel](https://github.com/temporalio/sdk-rust/blob/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6/crates/workflow/src/workflow_context/options.rs#L54-L62).

### Worker shutdown

`ActivityContext.is_worker_shutdown()` becomes true when shutdown starts. After `WorkerOptions.graceful_shutdown_period` expires, `cancellation_reason()` returns `.Some(.WorkerShutdown)`. A server cancellation returns `.Some(.Cancelled)`. The default grace period is zero. Set `.None` to disable cancellation on shutdown. The worker waits for running handlers to return and reports their results.

### Rate limits

Set both limits on `WorkerOptions` when you need a shared queue limit and a lower limit on one worker.

```blood
let options = temporal.WorkerOptions {
	connection: connection.clone()
	task_queue: "orders"
	max_task_queue_activities_per_second: .Some(20.0)
	max_worker_activities_per_second: .Some(2.5)
}
```

Both rates default to `.None` and accept positive finite values. Temporal uses the last queue rate a poller reports. Set the same queue rate on all workers. A backlog can produce an initial burst.

Each worker spaces remote activity polls across all its slots. Outstanding polls can return together. Local activities use separate slots.

### Eager dispatch

A queue limit disables eager dispatch. With a worker limit, polls and eager reservations share one budget. If no grant is due, the workflow sends a normal activity command without waiting.

By default, a worker can reserve up to three free slots per workflow task for activities on its own queue. Set `max_eager_activity_reservations_per_workflow_task` to zero to require polling. Set `ActivityOptions.do_not_eagerly_execute` for one activity.

If the server declines eager dispatch, the worker releases the slot. It refunds the grant unless a later dispatch already used the next interval.

## History compatibility

Before deployment, replay representative histories with your application's registry. To replay a [shop workflow](../pkg/sdk/examples/shop/replay.blood), run these commands at the repository root.

```sh
mkdir -p bin
blood build --dev shop.main -o bin/shop
bin/shop replay path/to/history.json
```

### Results and messages

Derived workflows use Temporal's binary encoding for `Vec<u8>` and `Option<Vec<u8>>` results. Derived activities use the same encoding only if the [worker registry](#worker-registration) includes the activity's `Metadata`. An absent value uses `binary/null`. Update consumers that expect JSON arrays.

The builder checks synchronous update replies during replay. If you implement `temporal.internal.WorkflowDefinition` directly, call `WorkflowMessage.sync_reply` for this check. Keep handlers compatible with the replies in existing histories, even when the final workflow result stays the same.

The worker ignores unknown signals. If a registered signal handler cannot decode an argument, the workflow task fails. Use the signal name, history event ID, zero-based argument index, and expected type in the error to find the incompatible sender. Deploy a handler that accepts both payload shapes, replay the history, and route the workflow to the compatible worker. Sending another signal leaves the original event in history.

Run `just replay` to check history comparisons and native replay fixtures without a server. Use [generated parity checks](parity.md#generated-parity-checks) to explore signal and update ID collisions against real Blood and Rust workers.

### Random streams

Workflow code and concurrent handlers share the default random stream. Calling `uuid4()` or `random_u64()` advances the stream. Starting a child workflow with an implicit ID also advances it. A handler that resumes after a wait sees its earlier draws again. User-supplied update IDs do not seed new generators.

Named streams advance independently. Cleanup uses separate default and named streams. A reset preserves earlier draws and reseeds future ones. Continue-as-new starts a fresh stream.

Blood and Rust produce different random bytes. Use a durable business key to deduplicate operations across resets or runs.

### Concurrent writes and local activities

Overlapping handlers replay memo and search attribute writes in task order. Use `put_search` to specify a search attribute type. Replay also accepts the type the server adds to an untyped value and still checks explicit types and payload bytes.

Local activity races follow marker completion order. The worker may renew the workflow task while a batch of local activities runs. It records the results together after the batch finishes.

## Client handles

The [approval client](../pkg/sdk-core/tests/fixtures/approval/main.blood) uses the [same definitions as the worker](../pkg/sdk-core/tests/fixtures/approval/workflows.blood).

```blood
let review = client.start_workflow(Approval.definition(), "release", temporal.WorkflowStartOptions {
	workflow_id: "release-42"
	task_queue: "approvals"
})?
let status = review.query(mut client, Approval.status(), temporal.Arguments.new())?
let reviewer = review.execute_update(mut client, Approval.approve(), "ada",
	temporal.WorkflowUpdateOptions { update_id: "review-42" })?
let result = review.get_result(mut client)?
```

The returned `WorkflowHandle<Approval, Approval>` targets the started run. Use `client.get_workflow_handle(Approval.definition(), "release-42")` to target the current run. Pass a run ID as the third argument to select a specific run.

Use `client.reset_workflow_execution(run.info, finish_event_id, reason)?` to reset to a workflow task finish event. The returned `WorkflowExecutionInfo` identifies the new run. Use its run ID for subsequent calls. The original handle still targets the old run. The SDK preserves random draws before the reset and uses the new run ID after the reset event.

`client.delete_workflow_execution(info)?` requests asynchronous deletion. Pass an explicit run ID to delete a particular execution. The [reset and delete example](../features-blood/reset/reset_and_delete/feature.blood) waits for `describe` to return `NotFound` and checks visibility separately.

Set `WorkflowQueryOptions.rpc_options` to override the deadline, retry policy, or headers for one query. The [query timeout example](../features-blood/query/timeout_due_to_no_active_workers/feature.blood) sets a one-second deadline.

The caller owns the connection and passes it to each operation as `mut client`. Workflow, update, schedule, and async activity handles reject clients in another namespace before sending an RPC.

Starts require a workflow ID and a task queue. The client generates a UUID v4 when you omit `request_id` or pass `""`. It reuses that ID for gRPC retries. This applies to workflow starts, signals, and cancellations, and to standalone activity and Nexus starts, cancellations, and terminations. These calls need `std.sys.Random`.

To retry the same operation across separate client calls, pass the same nonempty ID each time. You can generate it once with `temporal.request_id()`.

Use `handle.signal_with_header(mut client, signal, input, header)` or `handle.cancel_with_reason(mut client, reason)` to supply a header or reason without a request ID. On `Client`, pass `""` before the header or reason to generate the ID.

With an explicit run ID, `start_update` and `execute_update` retry transient submission errors on that run with the same update ID. Without a run ID, they retry by default only when Temporal reports that the workflow is closing before accepting the update. This lets the update follow a continue-as-new. Other errors, including a lost response, leave acceptance uncertain. Temporal deduplicates update IDs within a run, so an explicit retry policy set through `Client.with_rpc` can cause an update to execute again on a successor run.

Use an update ID to retrieve a result later with `review.get_update_handle(Approval.approve(), "review-42").get_result(mut client)?`. To inspect an application failure separately from an RPC failure, call `get_outcome` on the update handle.

Call `handle.poll_stage(mut client)?` to read the current `WorkflowUpdateStage` without waiting for the update to advance. The stages are `.Admitted`, `.Accepted`, and `.Completed`. If the server has no record of the update ID, the RPC returns `NotFound`. A completed update can still have a failed outcome.

Use `client.create_schedule` or `client.get_schedule_handle` to obtain a [schedule handle](../pkg/sdk/examples/schedules/main.blood). Use `client.get_async_activity_handle` with an `ActivityIdentifier` to [complete an activity from another process](../pkg/sdk-core/tests/fixtures/activities/main.blood).

## Client connections

[`Client.connect(options)`](../pkg/client/src/connection.blood) returns a client you own. Reuse it across RPCs and close it once. Set `ConnectionOptions.security` and `client_tls` to choose the transport.

| Transport | `security` | `client_tls` |
| --- | --- | --- |
| Cleartext | `.Cleartext` | `.None` |
| Server TLS | `.SystemRoots` (default) or `.Pem(roots)` | `.None` |
| Mutual TLS | `.SystemRoots` or `.Pem(roots)` | `.Some(grpcmtls.Identity { certificate, private_key })` |

Supply the roots, certificate, and private key as PEM bytes. The [mTLS example](../pkg/sdk/examples/mtls/main.blood) reads them from files.

```blood
let options = temporal.ConnectionOptions {
	host: "example.org"
	namespace_name: "orders"
	client_tls: .Some(grpcmtls.Identity {
		certificate: std.sys.Fs.read("client.pem")?
		private_key: std.sys.Fs.read("client.key")?
	})
}
let client = temporal.Client.connect(options)?
defer { client.close() }
client.check_connection()?
```

For cleartext on loopback, use `Client.connect_local(port, ns, identity)`. With `Client.connect`, set `allow_private_ips: true` to dial a local or private address.

All clients require [OpenSSL 3 and a direct `grpcmtls` dependency](../README.md#use-the-sdk-in-another-project) for RPCs and cleanup. Provide `grpcmtls.Native` and a `tls.Tls` layer at the application or test root. Keep the layer alive until the client closes. [Workflow definition packages](../README.md#workflow-definition-packages) can register and replay workflows without a native provider.

In helpers, `needs { temporal.ClientIo }` covers `grpcmtls.Native`, `tls.Tls`, `std.sys.Net`, `std.sys.Poll`, and `std.sys.Clock`. `Client.connect` also needs `std.sys.Random`, `std.sys.Dns`, and `std.sys.TlsRoots`.

## Client profiles

`ConnectionOptions.from_profile`, `from_profile_toml`, and `from_env` return options without opening a connection. Pass the result to [`Client.connect`](../pkg/sdk-core/tests/fixtures/profiles/main.blood) or set `WorkerOptions.connection`.

Load a named table from a Temporal TOML file. Omit the name to select `[profile.default]`.

```toml
[profile.staging]
address = "example.org:7233"
namespace = "orders"
tls.client_cert_path = "client.pem"
tls.client_key_path = "client.key"
grpc_meta.X_Tenant = "green"
```

```blood
let options = temporal.ConnectionOptions.from_profile("temporal.toml", "staging")?
options.namespace_name = "orders-dev"
let client = temporal.Client.connect(options)?
defer { client.close() }
```

Use `ConnectionOptions.from_profile_toml(text, name)` for in-memory TOML. Both explicit loaders ignore the environment. They require `std.sys.Fs` and resolve relative certificate and key paths from the working directory.

### Environment overrides

`ConnectionOptions.from_env()?` reads the file named by `TEMPORAL_CONFIG_FILE`. Otherwise, it looks for `temporalio/temporal.toml` in the user configuration directory. On macOS this is `$HOME/Library/Application Support`. On Linux it is an absolute `$XDG_CONFIG_HOME` or `$HOME/.config`.

A missing default file leaves the local defaults in place. Set `TEMPORAL_PROFILE` to require a named table. `TEMPORAL_ADDRESS`, `TEMPORAL_NAMESPACE`, and `TEMPORAL_API_KEY` override profile values.

For gRPC headers, the loader strips `TEMPORAL_GRPC_META_`, converts the name to lowercase, and replaces underscores with hyphens. For example, `TEMPORAL_GRPC_META_X_TENANT` overrides the `x-tenant` header. An empty value removes it.

### TLS and client certificates

In a profile, a TLS table, an HTTPS address, or an API key enables TLS by default. `TEMPORAL_TLS` accepts `true`, `false`, `1`, or `0`. The SDK rejects API keys, `authorization` headers, and client certificates over cleartext. It also rejects attempts to disable host verification.

Set `tls.server_name` or `TEMPORAL_TLS_SERVER_NAME` to verify a different server name while dialing the configured address.

Use `tls.server_ca_cert_path` for a private CA. For mTLS, set both `tls.client_cert_path` and `tls.client_key_path`. Each of these three fields also accepts inline PEM with `_data` in place of `_path`. Environment overrides such as `TEMPORAL_TLS_CLIENT_KEY_PATH` must keep the same source type.

## Worker connections

All worker run methods use `WorkerOptions.connection`. To [run a worker with mTLS](../pkg/sdk-core/tests/fixtures/mtlsworker/main.blood), set `client_tls` directly or load a profile with both certificate and key.

```blood
let options = temporal.WorkerOptions {
	connection: temporal.ConnectionOptions.from_profile("temporal.toml", "staging")?
	task_queue: "greetings"
}
let stop = std.tasks.CancelSource.new()
defer { stop.close() }
let registered = temporal.register(GreetingWorkflow.Registry {})
registered.run(options, stop, greet.remote, { _ => {} })?
```

Use `registered.run_with_local` for local activities or `registered.run_tuned` for a resource tuner. Provide a concurrent task layer such as `std.tasks.PoolTasks` alongside `std.sys.Host`, `grpcmtls.Native`, and a `tls.Tls` layer. For `run_tuned`, also provide `std.Log.Null` or a configured `std.Log` provider.

The Rust SDK can clone a connected client. Blood's `Client` cannot be cloned and supports one RPC at a time, so workers take connection options. Each active poller slot opens its own client and reuses it for polls, history, heartbeats, and task responses. A separate client sends `ShutdownWorker` with the same credentials while polls are outstanding.

TLS transport failures reported as `Unavailable` follow the worker's retry policy. Observe `WorkerEvent.Retrying` and cancel `stop` to end retries.

Workers read `workerPollCompleteOnShutdown` from `DescribeNamespace` at startup. When enabled, the server ends outstanding polls and the worker finishes tasks already matched. Otherwise the worker interrupts outstanding poll waits on shutdown, including mTLS polls and polls through RPC interceptors. It leaves task completion RPCs running.

Use [`Registered.run_with_services`](../pkg/sdk/src/registry.blood) to run Nexus handlers on the worker's task queue. Pass distinct service names and a handler that dispatches on `task.service` and `task.operation`. The worker starts one Nexus poller when the list is nonempty. To poll just once, call `client.work_nexus_once`.

`Registered.run_with_services_and_local` accepts an `around_session` callback after the service names. It receives a connected client and a session body. Call the body once with the client, optionally inside a [scoped converter](../pkg/features-harness/worker.blood). The worker closes the client.

A workflow can await `wf.nexus_execution(handle)` for the optional operation token and `wf.nexus_outcome(handle)` for the result. Both return typed failures. Use `FailureDetail.cause()` to inspect each level and `NexusHandlerFailureInfo.effective_retry_behavior()` to resolve the protocol default. For codec diagnostics, `client.fetch_raw_history(run)` returns the history before payload and failure conversion.

Async activity handles also take a client. If you complete an activity after the handler returns, pass a client for the same namespace to the handle.

### Worker deployments

Set `WorkerOptions.versioning_strategy` to `.WorkerDeploymentBased(options)`. Supply a `WorkerDeploymentOptions` with `version`, `use_worker_versioning: true`, and an optional `default_versioning_behavior` of `.Some(.Pinned)` or `.Some(.AutoUpgrade)`. Polls register the deployment name and build ID with Temporal. To override the default behavior for one workflow type, call `options.workflow_versioning_behaviors.insert("WaitForSignal", .Pinned)`. Use the registered workflow name.

Use `WorkflowStartOptions.versioning_override` to route a single start. For example, `.Some(.Pinned(version))` selects a specific build even when another build is current. See the [deployment example](../pkg/sdk/examples/deployment/main.blood).

[Deployment client methods](../pkg/client/src/deployment_client.blood) include `list_worker_deployments` and `list_worker_deployments_page`. Use the conflict token from `describe_worker_deployment` for `set_worker_deployment_current_version` or `set_worker_deployment_ramping_version`. Check `routing_update_complete` before relying on the new route.

Clear routing before you call `delete_worker_deployment_version`. Its `skip_drainage` argument defaults to false. Skipping drainage can strand pinned workflows. After you delete all versions, call `delete_worker_deployment`.

### Build ID version sets

For the deprecated version set API, set `WorkerOptions.versioning_strategy` to `.LegacyBuildIdBased { build_id: "1.0" }`. Use `.None { build_id: "1.0" }` to identify an unversioned worker. For manual polling, call `client.set_worker_versioning_strategy(strategy)?`.

Use [`update_worker_build_id_compatibility`](../pkg/client/src/build_id.blood) to add, promote, or merge versions. In the result of `get_worker_build_id_compatibility(queue)?`, the last set is the queue default. The last ID in each set is its default. Call `reset_sticky_task_queue(run.info)?` to clear a run's sticky assignment after stopping a worker.

Activities, child workflows, and continue-as-new inherit the compatible set on the same task queue by default. On another queue they use that queue's default. Set `versioning_intent` to `.Some(.Compatible)` or `.Some(.Default)` to choose explicitly.

### Metrics

Create a meter with `let meter = temporal.MetricsMeter.new()` and set `connection.metrics_meter = .Some(meter)` before opening clients and workers. Keep the meter alive for their lifetime and call `meter.close()` when done.

Each RPC attempt includes `namespace` and `operation` tags. Task queue polls, Nexus operation polls, blocking history reads, `UpdateWorkflowExecution`, and `ExecuteMultiOperation` increment `temporal_long_request`. Other attempts increment `temporal_request`.

Workflow starts, task polls, and Build ID compatibility calls include the `task_queue` tag. Sticky polls use the normal queue name. Activity responses include the workflow type when the activity supplies it.

Use `client.metrics_handler()` on a client or `ctx.metrics_handler()` on an activity context. Workflow code uses a scoped handler that suppresses increments during replay. The worker publishes workflow counters only after the server accepts the task completion.

```blood
wf.with_metrics_handler { metrics =>
	let tagged = metrics.with_tags([("region", "west")])
	tagged.counter("processed").add(2)
}
```

Read tagged totals with `meter.snapshot()`. Pass `.Some(meter)` to `WorkerMetrics.prometheus` to include the counters alongside the worker observer's metrics. The exporter omits custom counters that reuse a worker counter name. The [metrics example](../features-blood/telemetry/metrics/feature.blood) checks both custom and RPC counters.

### Codecs and extensions

Read `options.codec` for the optional `codec.endpoint` and `codec.auth` settings. `TEMPORAL_CODEC_ENDPOINT` and `TEMPORAL_CODEC_AUTH` override them. The application supplies the codec. Blood never sends codec credentials as Temporal RPC headers. `options.ext` preserves the TOML tables under `[profile.staging.ext.NAME]` for extensions to interpret.

## Client hooks and transport

Use [client plugins and interceptors](../pkg/sdk-core/tests/fixtures/roots/main.blood) to configure a client or change individual RPC attempts. `Client.with_plugins` runs all connection hooks, then all client hooks. Requests visit the plugins in registration order and replies return in reverse order. Implement `RpcInterceptor` for raw RPC hooks. A nested `with_interceptor` runs first. Retry attempts run the hooks again.

### Typed interceptors

Register [typed interceptors](../pkg/client/src/workflow_operations.blood) once with `client.intercepted<Hook>(move hooks)`. The returned `InterceptedClient<Hook>` takes ownership of the client. Its workflow methods take typed requests. Implement `ClientInterceptor<I, O>` for each input and result pair you use. The output type `O` must satisfy `std.Storable` because `after_operation` can change the result. Call `into_client()` to recover the ordinary client or `close()` to close the connection.

`before_operation` runs in registration order before encoding. It can change arguments and options, return a local result, or fail. Each hook that ran receives the decoded result or error in reverse order through `after_operation`. The [counter client](../pkg/sdk-core/tests/fixtures/clientdemo/main.blood) checks that retries repeat the RPC hooks and run the typed hooks once.

Use `InterceptedClient.call` for other operations, including schedules, standalone activities, and Nexus. To intercept a single operation on an ordinary client, use `Client.intercept`. The [schedule example](../pkg/sdk/examples/schedules/main.blood) adds a memo before creation and reads it back from Temporal.

Pass `span.context()` as the parent of a [`TracingInterceptor<W, I, O>`](../features-blood/tracing/encoded_headers/feature.blood) when starting a workflow. It writes a W3C `traceparent` to `_tracer-data`. By default, this header follows the same conversion as other headers. Set `DataConverter.encode_tracing_headers = false` on both client and worker only for peers that expect an unencoded carrier. This bypasses conversion on reads and writes, including reads of existing histories. `Registered.run_with_services_logged` emits child spans through `std.Log`. `wf.trace_id()` returns the inherited trace ID, including on replay.

### Payloads and failures

Use `Client.with_payload_converter` when all payloads in the scope share a model type. Implement `PayloadConverter<T>` to map values to and from `Payload`. For protobuf, `Payload.protobuf` records the encoding and message type. `Payload.message` checks both before returning the bytes.

For [mixed arguments](../features-blood/data_converter/transfer_types/feature.blood), implement `TransferType<T>` on the model and `TransferPayload<P>` on its wire type `T`. The latter selects a `PayloadConverter<T>` named `P`.

Declare the encoding on each custom model used directly as an argument or result of a derived function. Primitive types and nested fields need no marker. Types defined in `std` or `temporal` use ordinary serialization unless they declare a marker for the relevant derive family.

| Function derive | Transfer model | Ordinary serialization |
| --- | --- | --- |
| `workflow` | `@temporal.workflow(transfer: true)` | `@temporal.workflow(transfer: false)` |
| `activity` or `heartbeat_activity` | `@temporal.activity(transfer: true)` | `@temporal.activity(transfer: false)` |

A custom model used in both workflows and activities needs both rows' markers. Each derive rejects a missing marker for its row. Blood 0.0.28 does not expose `TransferType` implementations to function derives. The generated conversions require those implementations when the marker is `true`. An explicit `false` selects ordinary serialization even if the model implements `TransferType`.

If the workflow input and result share a model type, [start the workflow and read its result](../pkg/sdk-core/tests/transfer_tests.blood) inside the same `Client.with_payload_converter` scope. Pass the model to `start_workflow` and use the model as the result type in `WorkflowDefinition`.

For mixed arguments, the converter sees serialized payloads without their Blood types. One scope applies the same converter to every payload. Push each argument into `temporal.Arguments` in declaration order. Convert only the transfer models. For a transfer result, request a `temporal.Payload` and decode it once.

```blood
let workflow = temporal.WorkflowDefinition<TransferWorkflow.Registry, temporal.Arguments, temporal.Payload> {
	name: "TransferWorkflow"
}
let args = temporal.Arguments.new()
args.push(temporal.transfer_payload(first)?)
args.push(temporal.transfer_payload(box)?)
args.push(plain)
args.push(temporal.transfer_payload(derived)?)
let run = client.start_workflow(workflow, args, options)?
let result: TransferValue = temporal.transfer_model(run.get_result(mut client)?)?
```

Generated activity calls convert inputs and results. For asynchronous calls, use `wf.wait_transfer` with a typed result. Use `NexusTask.sync_transfer` for typed Nexus handlers.

`DataConverter.payload_converter<P, T, M>()` returns a [TransferConverter](../pkg/common/src/transfer.blood) for model `M`. Use it directly or pass it to `Client.with_payload_converter` for standalone operations. Transfer conversion runs once per top-level value. Memos and failure envelopes bypass it but still use codecs and external storage. Use `ActivityFailure.with_transfer_detail` to serialize a model once, or `with_detail` to supply the wire value directly. `decode_failure_detail` returns the wire type in both cases.

Set `DataConverter.encode_failure_attributes` on the worker and client to move each failure's message and stack trace into a `json/plain` payload before codecs run. The client restores both fields after decoding. `ActivityFailure.cause` accepts a nested `FailureDetail`.

`Client.with_context_conversion` passes a [serialization context](../pkg/common/src/custom_converter.blood) with each payload or failure. Workflow context includes the namespace and workflow ID. Activity context adds the activity ID and `is_local`. For async completion, by-ID handles infer the context. Set `AsyncActivityHandle.token_context` when constructing a handle from an opaque token. See the [signing codec](../features-blood/serialization_context/sercontext.blood).

Scheduled inputs use the workflow ID in the schedule action. When Temporal appends a timestamp, the SDK checks `TemporalScheduledById` and `TemporalScheduledStartTime` before removing that suffix for input decoding. Results and new inputs from continue-as-new use the execution's full workflow ID.

With context conversion enabled, `Client.fetch_history_page` remembers pending activities across consecutive pages. Supply the original run ID when resuming a saved page token or interleaving histories. If a page needs an earlier schedule and the client has neither the schedule nor a run ID, it returns `DataLoss`.

Use [scoped conversion](../pkg/sdk-core/tests/fixtures/conversion/main.blood) for custom payloads and failures. Apply the same conversion when reading histories for replay. [Conversion.convert_failure](../pkg/sdk-core/tests/fixtures/conversion/failures.blood) passes payloads through and gives the callback a typed `FailureDetail`. Match on `info` to identify the failure type.

In Blood 0.0.28, [`Registered.replay_with_converter`](../pkg/sdk/src/replayer.blood) requires `tls.Tls`. Use `tls.Disabled` if the converter runs locally or uses only plaintext connections.

`FailureDetail.cause()` returns an `Option<FailureDetail>`. If the SDK cannot decode the cause, the call fails with `grpc.Status`. Pass a `FailureDetail` to `set_cause` to replace the cause. If the callback returns a gRPC error, conversion stops.

### Compression and proxies

The client sends gzip by default and accepts identity, gzip, deflate, and zstd. Set `ConnectionOptions.grpc_compression` to `.Identity` for uncompressed requests and responses. In this mode, the client omits `grpc-accept-encoding` and rejects compressed replies with `Unimplemented`.

Set `ConnectionOptions.http_connect_proxy` for TCP or `ConnectionOptions.unix_http_connect_proxy` for a Unix socket. Set `UnixHttpConnectProxyOptions.path` to an absolute socket path. `Client.connect` rejects configurations that specify both proxies. Workers use the same options in `WorkerOptions.connection` for polling, reconnects, and shutdown.

Both proxies support cleartext, TLS, and mTLS. Use `basic_auth` only with a trusted proxy. The CONNECT request carries the credentials before TLS to Temporal starts.

## Lambda shutdown

Use [`LambdaWorker.run`](../pkg/sdk/src/lambda.blood) in a dedicated Lambda process. The worker stops polling before the invocation deadline so in-flight work can finish. If you manage the process yourself, `LambdaWorker.handle` requires cooperative cancellation.

In Blood 0.0.28, `LambdaWorker.run` and `LambdaWorker.run_with_hooks` require `tls.Tls`. For plaintext connections only, `tls.Disabled` suffices. If the worker connects to Temporal over server TLS, keep an active provider such as `tls.awslc.Sys, tls.awslc.Live` in scope for the entire run.

The watchdog reserves the final 100 ms for a response. If work or cleanup is still running when that window starts, the watchdog attempts to report `DrainTimeout` and exits the process with status 1.

[`run_with_hooks`](../pkg/sdk-core/tests/fixtures/lambdadrain/main.blood) takes an ordered list of hooks and a callback. The hooks share a budget of 500 ms by default. The callback receives each hook and the remaining time in milliseconds. Limit each operation to that time.

If the worker is still draining when cleanup is due, cleanup runs alongside it. The worker logs hook failures and runs the remaining hooks while time permits. The [Runtime API test](../pkg/sdk-core/tests/integ_tests/lambda_worker.py) runs locally.

## Local workflow tests

`temporal.test_workflow` supports synchronous updates only. Use a local server to test deferred updates.

[`LocalWorkflowEnvironment.with_client`](../pkg/sdk-core/tests/fixtures/localenv/main.blood) starts the installed Temporal CLI on loopback. The callback receives a client and the server port. Each call uses an empty database and wall time. The server stops on success or error.
