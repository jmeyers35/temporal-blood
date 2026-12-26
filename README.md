# Temporal Blood SDK

Write Temporal workflows and activities in [Blood](https://github.com/anomalyco/blood). This SDK is experimental.

The [Rust SDK 1.4.0 comparison](docs/parity.md) covers 159 behaviors. Blood supports 157 as described. [AWS Lambda](#lambda-shutdown) and [WebAssembly](pkg/wasmtime/README.md) have partial support. Each row links to its end-to-end test.

## Quick start

Run the [tea shop](pkg/sdk/examples/teashop) to get a price quote. Blood builds this worker directly from the activity and workflow definitions.

### Activities

Mark a function with `@derive(temporal.activity)`. The workflow calls `LookupPrice.call`. The worker runs `LookupPrice.invoke` with access to the catalog.

```rust
@derive(temporal.activity)
pub fn LookupPrice(item: str) -> str needs { Catalog } fails { temporal.Failure } {
	let .Some(price) = Catalog.price(item) else { fail temporal.Failure { message: "unknown product" } }
	price
}
```

### Workflows

Mark a function with `@derive(temporal.workflow)`. The `Quote` workflow calls `LookupPrice`, waits one second, and returns the quote.

```rust
@derive(temporal.workflow)
pub fn Quote(mut wf: temporal.WorkflowContext, item: str) -> str fails { temporal.WorkflowError } {
	let price = LookupPrice.call(mut wf, item, 15)?
	wf.sleep(1)?
	"$item costs $price"
}
```

If the worker restarts during the wait, the workflow uses the recorded price even if the catalog has changed. Keep both function names stable across deployments. Temporal uses them to identify the workflow and activity in history.

### Try the typed worker

Install [Blood 0.0.22](https://github.com/anomalyco/blood/releases/tag/v0.0.22), Clang, and the [Temporal CLI](https://github.com/temporalio/cli/releases). Run the commands from the repository root.

Start a local Temporal server in one terminal.

```sh
temporal server start-dev --headless --ip 127.0.0.1 --port 7233
```

In a second terminal, build the [tea shop worker](pkg/sdk/examples/teashop/main.blood) and run it with a tea price of `10`.

```sh
blood pkg fetch
mkdir -p bin
blood build --dev teashop.main -o bin/teashop
ITEM_PRICE=10 bin/teashop 7233 quotes
```

In a third terminal, start a `Quote` workflow on the worker's `quotes` task queue.

```sh
temporal workflow execute --type Quote --task-queue quotes \
  --workflow-id "quote-$(uuidgen)" --input '"tea"'
```

The CLI shows `"tea costs 10"` as the workflow result. Press Ctrl+C in the worker and server terminals when you finish.

### Testing

The [quote test](pkg/sdk/examples/teashop/quote_tests.blood) supplies the activity result and advances the clock without a Temporal server.

```sh
blood test pkg/sdk/examples/teashop/
```

For a real server, [LocalWorkflowEnvironment.with_client](pkg/sdk-core/tests/fixtures/localenv/main.blood) starts the installed Temporal CLI on loopback. The callback receives a client and the server port. Each call has an empty database and uses wall time. The server stops on success or error.

## Upgrading an existing application

- **Clients** send and accept gzip by default. Set `ConnectionOptions.grpc_compression` to `.Identity` if your server or proxy requires uncompressed messages. Blood rejects compressed replies in that mode.
- **Update handlers** that raise an application error after acceptance now return the same outer failure and cause as Rust. If you branch on `UpdateFailure`, check for an empty type and `non_retryable == false` in this case. [Older histories](HANDLERS.md#upgrade) with a non-retryable `BloodError` still replay.
- **Workers** can accept eager activities under a per-worker rate limit. Set `max_eager_activity_reservations_per_workflow_task` to zero to require polling. A queue-wide rate limit already requires polling.

### Registering workflows and activities

Replace the old worker registry with a struct. Give each workflow its own registry field and each activity a metadata field. Keep the wire names identical to the names in existing histories.

```rust
@derive(temporal.registry)
pub struct Workflows {
    @temporal.registry(workflow: "Quote")
    quote: Quote.Registry = Quote.Registry {}
    @temporal.registry(activity: "LookupPrice")
    lookup: LookupPrice.Metadata = LookupPrice.Metadata {}
}
```

Pass `Workflows {}` to `temporal.register`. The derive rejects empty names and duplicates within each category. Metadata selects the result encoding. Supply the activity callbacks separately so only worker code needs the catalog service.

```rust
temporal.register(Workflows {}).worker(options, LookupPrice.remote, LookupPrice.local_outcome)?
```

Use `worker_with_observer` to receive worker events. Call `event.task_error()` for retry and task error messages. The [shop worker](pkg/sdk/examples/shop/main.blood) writes them to stderr. This keeps the `.Stdio` capability in the application.

For a remote activity that records heartbeats, use `@derive(temporal.heartbeat_activity)` and take a `temporal.ActivityContext` first. Call `ctx.info()` for the same [`ActivityInfo`](pkg/sdk/src/activity.blood) that ordinary activities receive. See the [upload worker](pkg/sdk/examples/activity_heartbeating/main.blood).

Every attempt reports `activity_id`, `activity_type`, `workflow_id`, `task_queue`, `attempt`, and `is_local`. Remote attempts also report the workflow type, run IDs, headers, retry policy, priority, scheduling and start times, deadline, and timeouts. Read the workflow namespace as `info.r#namespace` and the worker's polling namespace as `info.ns`. Timestamps use Unix milliseconds. Timeouts, including `heartbeat_timeout`, use milliseconds. The task token stays private.

Local activities use the workflow's task queue. Fields unavailable on `LocalActivity` default to empty strings or headers, zero, `.None`, or the default priority. Pass `temporal.unknown_local_activity` when the worker has no local activities.

### Registering workflow handlers

Implement `temporal.Workflow<Input, Output>` on your workflow state. Register each handler in `handlers`. The [shop's Reminder](pkg/sdk/examples/shop/workflows.blood) starts without input, accepts a signal, and answers a query.

```rust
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

`temporal.register_workflow()` creates a `WorkflowRegistration` for one workflow, and `temporal.register()` wraps the registry for execution. Add the registration to your `@derive(temporal.registry)` struct.

```rust
    @temporal.registry(workflow: "Reminder")
    reminder: temporal.WorkflowRegistration<Reminder, temporal.Arguments, u64> = Reminder.registry()
```

Blood infers the state, input, and output types from the definition. Use `init` with the declared input type or `init0` with `temporal.Arguments`.

`temporal.WorkflowRegistration<S, I, O>` restores state from snapshots and visible messages. State must implement `std.Json`, `Eq`, and `std.Clone`. The output must implement `std.Json`. The internal [message replay adapter](HANDLERS.md#registering-handlers) accepts the same typed workflow definition and can rebuild non-JSON state without snapshots.

Call `h.main_writes()` when the main workflow uses `modify`, as in [Approval](pkg/sdk-core/tests/fixtures/approval/workflows.blood). A deferred signal or update automatically enables concurrent execution. See [handler registration and replay](HANDLERS.md#registering-handlers) for validation and completion rules.

### Starting and calling a workflow

Pass a workflow definition, input, and start options to `start_workflow`. The [approval client](pkg/sdk-core/tests/fixtures/approval/main.blood) uses the [same definitions as the worker](pkg/sdk-core/tests/fixtures/approval/workflows.blood).

```rust
let review = client.start_workflow(Approval.definition(), "release", temporal.WorkflowStartOptions {
    workflow_id: "release-42"
    task_queue: "approvals"
    request_id: temporal.request_id()?
})?
let status = review.query(mut client, Approval.status(), temporal.Arguments.new())?
let reviewer = review.execute_update(mut client, Approval.approve(), "ada",
    temporal.WorkflowUpdateOptions { update_id: "review-42" })?
let result = review.get_result(mut client)?
```

The returned `WorkflowHandle<Approval, Approval>` targets the started run. Use `client.get_workflow_handle(Approval.definition(), "release-42")` to target the current run. Pass a run ID as the third argument to select a specific run. The caller owns the connection and passes it to each operation as `mut client`. Workflow, update, schedule, and async activity handles reject clients in another namespace before sending an RPC.

Starts require a workflow ID, task queue, and request ID. The helper `temporal.request_id()` needs `std.sys.Random`. Choose a request ID once per logical start or signal. Reuse it for retries. Use an update ID to retrieve a result later with `review.get_update_handle(Approval.approve(), "review-42").get_result(mut client)?`. To inspect an application failure separately from an RPC failure, call `get_outcome` on the update handle.

Use `client.create_schedule` or `client.get_schedule_handle` to obtain a [schedule handle](pkg/sdk/examples/schedules/main.blood). Use `client.get_async_activity_handle` with an `ActivityIdentifier` to [complete an activity from another process](pkg/sdk-core/tests/fixtures/activities/main.blood).

### Workflow context

Workflow functions and deferred handlers receive `temporal.WorkflowContext`. Call `wf.info()` to read `temporal.WorkflowInfo`, including the workflow ID, run IDs, and task queue. Use `wf.workflow_id()` for the ID and `wf.workflow_time()` for the deterministic clock. `wf.base()` borrows the low-level `temporal.BaseWorkflowContext` for this activation.

`wf.wait_condition(seconds, predicate)` checks the predicate on each activation through the deadline. It returns false on timeout. Zero seconds checks once.

Use `wf.signal_workflow` and `wf.cancel_external_workflow` to contact another execution. Pass the returned `CancellableFuture<bool>` to `wf.wait` or `wf.race`. Before dispatch, `wf.cancel` replaces the request with a cancellation marker. Canceling a sent request that still awaits acknowledgment fails the workflow task with `external request already sent`. Canceling a completed request has no effect.

### Failure and retry behavior

`WorkflowError.application(message)` fails the workflow without retry. Use `WorkflowError.retryable(message)` to let the workflow retry policy decide. If an accepted update returns either error, only that request fails. `WorkflowError.task(message)` fails the current workflow task even inside an accepted update. Temporal can retry the task with the same input.

Inspect `WorkflowError.child()` for a `ChildWorkflowExecutionError`, including the `StartChildWorkflowExecutionFailedCause` when startup fails.

A derived activity converts a message-only `Failure` to a permanent `ActivityFailure`. Use `ActivityFailure.retryable` to allow retries. Activity failures can carry a retry delay and last heartbeat details. Converters use `ApplicationFailure` to preserve nested causes and unknown wire fields. `ApplicationFailure.new` defaults to retryable.

### Checking history compatibility

Rebuild and [replay](pkg/sdk/examples/shop/replay.blood) representative histories before deploying.

```sh
mkdir -p bin
blood build --dev shop.main -o bin/shop
bin/shop replay path/to/history.json
```

- Derived workflow and activity results declared as `Vec<u8>` or `Option<Vec<u8>>` now use Temporal's binary encoding. An absent value uses `binary/null`. Update consumers that expect JSON arrays. Replay accepts the old JSON encoding for matching byte results.
- The builder checks synchronous update replies during replay. If you implement `temporal.internal.WorkflowDefinition` directly, call `WorkflowMessage.sync_reply` for this check. Keep handlers compatible with the replies in existing histories, even when the final workflow result stays the same.
- A malformed signal fails its workflow task. Use the signal name, history event ID, zero-based argument index and expected type in the error to find the incompatible sender. Deploy a handler that accepts both payload shapes, replay the history and route the workflow to the compatible worker. Sending another signal leaves the original event in history.
- Use `Inspection.start_child_workflow_with_options(mut wf, input, options)` to pass [child timeouts](pkg/sdk/examples/timer_examples/workflows.blood). Use `Inspection.start_child_workflow(mut wf, input, id)` to supply only the child workflow ID.

### Replaying existing workflows

Workflow code and concurrent handlers share the default random stream. Each call to `uuid4()`, `random_u64()` or a child start with an implicit ID advances that stream. A handler that resumes after a wait sees its earlier draws again. User-supplied update IDs do not seed new generators. Named streams advance independently and cleanup has a separate stream. A reset preserves earlier draws and reseeds future ones. Continue-as-new starts fresh.

The worker records the switch on its first successful upgraded task. Already recorded UUIDs, including duplicates, stay unchanged on replay. Runs using the older handler marker format keep separate, typed handler streams because their histories lack the scheduling information needed to share one. Blood and Rust produce different random bytes. Use a durable business key if a repeated operation must be deduplicated across resets or runs.

Overlapping handlers replay memo and search attribute writes in task order. Use `put_search` to specify a search attribute type. Replay also accepts the type the server adds to an untyped value and still checks explicit types and payload bytes.

`WorkflowError.child()` distinguishes a rejected start, application failure, timeout, cancellation and termination. Inspect `kind`, `cause` and `retry_state` before deciding whether to retry. `WorkflowError.external()` identifies failed signals and cancellation requests. A rejected child start advances the workflow clock to the task that delivered the rejection. Already committed decisions retain their original timing.

Continue-as-new inherits the current memo, search attributes and workflow retry policy. Set `ContinueAsNewOptions.memo` or `.search_attributes` to `.Some(fields)` to replace the map. Set `.retry_policy` to override the inherited policy. Headers are opt-in. Pass `headers: ctx.info().header.clone()` to forward them.

Local races follow marker completion order. The worker still waits for its local batch before replying. Local activity failures now expose `ActivityExecutionError` through `WorkflowError.activity()`. A local marker has no server retry state, so `retry_state` is zero. Server failures now populate `non_retryable` too. Runs whose first completed task came from an earlier Blood worker keep the previous failure details so their decisions stay consistent.

## Activity dispatch

For a scheduled remote activity, choose `ActivityOptions.cancellation_type` before starting it. `.WaitCancellationCompleted` keeps Blood's default and waits for the server outcome. `.TryCancel` requests cancellation and immediately resolves the handle as canceled. `.Abandon` resolves it as canceled without sending a request. The activity can continue working in either immediate mode. [Rust defaults to TryCancel](https://github.com/temporalio/sdk-rust/blob/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6/crates/workflow/src/workflow_context/options.rs#L54-L62). Cancellation before dispatch suppresses the start.

Set both limits on `WorkerOptions` when you need a shared queue limit and a lower limit on one worker.

```rust
let options = temporal.WorkerOptions {
    connection: connection.clone()
    task_queue: "orders"
    max_task_queue_activities_per_second: .Some(20.0)
    max_worker_activities_per_second: .Some(2.5)
}
```

- Temporal uses the last queue rate reported by a poller. Set the same queue rate on all workers. A backlog can produce an initial burst.
- Each worker spaces remote activity polls across all its slots. Outstanding polls can return together. Local activities use separate slots.
- Both rates default to `.None` and accept positive finite values. A queue limit disables eager dispatch. With a worker limit, polls and eager reservations share one budget. If no grant is due, the workflow sends a normal activity command without waiting.
- By default, a worker can reserve up to three free slots per workflow task for activities on its own queue. Set `max_eager_activity_reservations_per_workflow_task` to zero to disable this or set `ActivityOptions.do_not_eagerly_execute` for one activity. If the server declines, the worker releases the slot and refunds the grant unless a later dispatch already used the next interval.

## Client profiles

Load a named table from a Temporal TOML file. Omit the name to select `[profile.default]`.

```toml
[profile.staging]
address = "example.org:7233"
namespace = "orders"
tls.disabled = false
grpc_meta.X_Tenant = "green"
```

```rust
let options = temporal.ConnectionOptions.from_profile("temporal.toml", "staging")?
options.namespace_name = "orders-dev"
let client = temporal.Client.connect(options)?
defer { client.close() }
```

Use `ConnectionOptions.from_profile_toml(text, name)` for in-memory TOML. Both explicit loaders ignore the environment. They require `std.sys.Fs` and resolve relative certificate and key paths from the working directory.

`ConnectionOptions.from_env()?` reads `TEMPORAL_CONFIG_FILE` or looks for `temporalio/temporal.toml` in the user configuration directory. On macOS this is `$HOME/Library/Application Support`. On Linux it is an absolute `$XDG_CONFIG_HOME` or `$HOME/.config`. A missing default file leaves the local defaults in place. Set `TEMPORAL_PROFILE` to require a named table.

- `TEMPORAL_ADDRESS`, `TEMPORAL_NAMESPACE`, and `TEMPORAL_API_KEY` override profile values.
- `TEMPORAL_GRPC_META_X_TENANT` overrides the `x-tenant` header. An empty value removes it.
- A TLS table, HTTPS address, or API key enables TLS by default. `TEMPORAL_TLS` accepts `true`, `false`, `1`, or `0`. Blood rejects credentials over cleartext and attempts to disable host verification.
- Set `tls.server_name` or `TEMPORAL_TLS_SERVER_NAME` to verify a different server name while dialing the configured address.
- Use `tls.server_ca_cert_path` for a private CA. For mTLS, set both `tls.client_cert_path` and `tls.client_key_path`. Each field also accepts inline PEM with `_data` in place of `_path`. Environment overrides such as `TEMPORAL_TLS_CLIENT_KEY_PATH` must keep the same source type.

For profiles with client certificates, use [`Client.with_profile`](pkg/sdk-core/tests/fixtures/profiles/main.blood) with `grpcmtls.Native` and OpenSSL. `Client.connect` rejects a configured client identity.

Read `options.codec` for the optional `codec.endpoint` and `codec.auth` settings. `TEMPORAL_CODEC_ENDPOINT` and `TEMPORAL_CODEC_AUTH` override them. The application supplies the codec. Blood never sends codec credentials as Temporal RPC headers. `options.ext` preserves the TOML tables under `[profile.staging.ext.NAME]` for extensions to interpret.

## Client hooks and transport

Use [client plugins and interceptors](pkg/sdk-core/tests/fixtures/roots/main.blood) to configure a client or change individual RPC attempts. `Client.with_plugins` runs all connection hooks, then all client hooks. Requests visit the plugins in registration order and replies return in reverse order. Implement `RpcInterceptor` for raw RPC hooks. A nested `with_interceptor` runs first. Retry attempts run the hooks again.

Register [typed interceptors](pkg/client/src/workflow_operations.blood) once with `client.intercepted<Hook>(move hooks)`. The returned `InterceptedClient<Hook>` takes ownership of the client. Its workflow methods take typed requests. Implement `ClientInterceptor<I, O>` for each input and result pair you use. Call `into_client()` to recover the ordinary client or `close()` to close the connection.

`before_operation` runs in registration order before encoding. It can change arguments and options, return a local result or fail. Each hook that ran receives the decoded result or error in reverse order through `after_operation`. The [counter client](pkg/sdk-core/tests/fixtures/clientdemo/main.blood) checks that retries repeat the RPC hooks and run the typed hooks once.

Use `InterceptedClient.call` for other operations, including schedules, standalone activities and Nexus. To intercept a single operation on an ordinary client, use `Client.intercept`. The [schedule example](pkg/sdk/examples/schedules/main.blood) adds a memo before creation and reads it back from Temporal.

Use [scoped conversion](pkg/sdk-core/tests/fixtures/conversion/main.blood) for custom payloads and failures. Apply the same conversion when reading histories for replay. [Conversion.convert_failure](pkg/sdk-core/tests/fixtures/conversion/failures.blood) passes payloads through and gives the callback a typed `FailureDetail`. Match on `info`, inspect the next cause with `cause()` or replace it with `set_cause()`. Returning a gRPC error stops conversion.

The client sends and accepts gzip by default. Set `ConnectionOptions.grpc_compression` to `.Identity` for uncompressed requests and responses. In this mode, the client omits `grpc-accept-encoding` and rejects gzip replies with `Unimplemented`.

To tunnel through a TCP proxy, set `http_connect_proxy`. Use `Client.connect_unix_proxy` with an absolute socket path on Unix. Basic credentials travel in the CONNECT request before TLS to Temporal starts. Use a trusted proxy connection.

## Lambda shutdown

Use [LambdaWorker.run](pkg/sdk/src/lambda.blood) in a dedicated Lambda process. The worker stops polling before the invocation deadline so in-flight work can drain. If the worker or cleanup is still running when the final 100 ms response window begins, the watchdog attempts to report `DrainTimeout` and exits the process with status 1. For a caller that manages its own process, `handle` requires cooperative cancellation.

[run_with_hooks](pkg/sdk-core/tests/fixtures/lambdadrain/main.blood) takes an ordered list of hooks and a callback. The callback receives the hook and the remaining milliseconds from a shared budget, 500 ms by default. Bound each operation by that time. A failed hook is logged and later hooks can still run. If draining overruns, cleanup starts alongside the worker. The [Runtime API test](pkg/sdk-core/tests/integ_tests/lambda_worker.py) runs locally.

## Examples

- [Approval](pkg/sdk-core/tests/fixtures/approval/main.blood) uses a Blood client to start a review, approve it, and read the result.
- [Counter](pkg/sdk/examples/shop/workflows.blood) handles signals and updates that change the count. Use a query to read it.
- [Workflow interceptors](pkg/sdk-core/tests/fixtures/parity/main.blood) rewrite signal arguments and attach a timer summary. Call `Registered.intercept` in the order you want to process incoming calls. Commands visit the interceptors in reverse order. Use the same chain for live work and replay.
- [Upload](pkg/sdk/examples/activity_heartbeating/main.blood) uses activity heartbeats to save progress between attempts.

Browse [all examples](pkg/sdk/examples) or read about [message handlers and replay compatibility](HANDLERS.md).

## Development

The [tea shop worker](pkg/sdk/examples/teashop/main.blood) registers one workflow with `temporal.register(Quote.Registry {})`. For multiple workflows or message handlers, see the [shop registry](pkg/sdk/examples/shop/main.blood).

Run [`etc/verify`](etc/verify) for type checking, lint, tests and [workflow history comparisons with the Rust SDK](pkg/sdk-core/tests/parity.py) on a local Temporal server.

Run [generated parity checks](docs/parity.md#generated-parity-checks) to explore signal and update ID collisions against real Blood and Rust workers.

Run [`etc/verify-parity`](etc/verify-parity) for the [Testcontainers suite](docs/parity.md#run-the-tests), including rate limits, server-declined eager dispatch, mutual TLS, the local Lambda Runtime API and an old-worker upgrade. Set `WASM_TEST=1` to include the optional WebAssembly guest.
