# Temporal for Blood

Write workflows in Blood, run them on Temporal and check access to host services at compile time. This experimental SDK connects to Temporal directly over gRPC.

```rust
pub fn Quote.run(mut wf: temporal.Context, item: str) -> str fails { temporal.WorkflowError } {
    let price = LookupPrice.call(mut wf, item, 15)?
    wf.sleep(1)?
    "$item costs $price"
}
```

In the [shop](pkg/sdk/examples/shop/workflows.blood), a worker reads tea's price from a [catalog](pkg/sdk/examples/shop/activities.blood). The workflow cannot read that catalog directly. A second worker with a different price finishes the original quote using the recorded activity result.

## Try the typed worker

Install [Blood 0.0.19](https://github.com/anomalyco/blood/releases/tag/v0.0.19), a native Clang toolchain and the [Temporal CLI](https://github.com/temporalio/cli/releases). Start a local server in one terminal.

```sh
temporal server start-dev --headless --ip 127.0.0.1 --port 7233
```

Build and run the worker in another terminal.

```sh
blood pkg fetch
mkdir -p bin
blood build --dev shop.main -o bin/shop
ITEM_PRICE=10 bin/shop 7233 quotes
```

Start a quote in a third terminal. Expect `tea costs 10`. Stop the worker and server with Control-C.

```sh
temporal workflow execute --type Quote --task-queue quotes --workflow-id "quote-$(uuidgen)" --input '"tea"'
```

The [generated code](pkg/sdk/examples/shop/registry.blood) is checked in. After changing a public signature, regenerate it with Python 3.9 or newer.

```sh
pkg/macros/src/temporal-gen -o pkg/sdk/examples/shop/registry.blood pkg/sdk/examples/shop/workflows.blood pkg/sdk/examples/shop/activities.blood
```

## Author workflows

Use a struct per workflow. The generator discovers `run`, optional `init`, and methods named `signal_*`, `query_*`, `validate_*` and `update_*`. Register the generated set once with `temporal.register(Workflows {})`. The [shop worker](pkg/sdk/examples/shop/main.blood) wires up activities and local activities.

```rust
pub fn Counter.run(mut wf: temporal.Context) -> i64 fails { temporal.WorkflowError } {
    let _ = Counter.wait_until(mut wf) { c => c.done || c.value >= 100 }?
    wf.wait_for_handlers()?
    Counter.state(wf)?.value
}

pub fn Counter.signal_add(mut counter: Counter, amount: i64) { counter.value += amount }
pub fn Counter.query_count(counter: Counter) -> i64 { counter.value }
```

Read state again after waiting because a handler may have changed it. A validator can reject an update before it is recorded. In the [shop workflows](pkg/sdk/examples/shop/workflows.blood), the deposit update sleeps while other messages can change the balance. It reads the balance when its timer fires. The generated dispatcher applies the result once through `apply_deposit`. Signals can suspend too. See `signal_delayed_add` and `apply_delayed_add`.

Use `unfinished_policy()` to select `.Wait`, `.Cancel` or the default `.Abandon` on return or continue-as-new. Define `on_cancel` for cleanup that can suspend. In `Checkout`, a `wf.scoped` block cancels the outstanding child or timer when the race ends. For remote activities, inspect `WorkflowError.activity()` to distinguish failure, timeout and cancellation, or propagate the error with its original cause.

### Wait for state with a deadline

`wait_for` checks the predicate immediately and again at each workflow task. It returns true when the predicate wins, including a tie with the timer. It cancels an outstanding timer on early success. Zero seconds performs one check. Use `wait_until` for an unbounded wait.

```rust
let decided = Approval.wait_for(mut wf, 30) { s =>
    s.withdrawn || !s.reviewer.is_empty()
}?
```

### Generate an application

The [approval fixture](pkg/sdk-core/tests/fixtures/approval) runs a worker and a typed client from one executable. Its [manifest](pkg/sdk-core/tests/fixtures/approval/package.blood) includes `temporal`, `grpc` and the capabilities needed by the worker. Run the generator from the workspace root.

```sh
pkg/macros/src/temporal-gen --app pkg/sdk-core/tests/fixtures/approval --build bin/approvals
```

With the local server running, start `bin/approvals 7233 worker` in one terminal. Run `bin/approvals 7233 "review-$(uuidgen)"` in another. The client starts a review, approves it and prints `ada`.

Application mode discovers the package’s top-level Blood sources, excluding its manifest, generated registry and `*_tests.blood`. It owns the `Workflows` type and generates typed clients, test constructors, offline replay and worker startup. Pass `--check` in place of `--build bin/approvals` to detect stale output. The explicit `-o` form still supports packages with a hand-written registry type.

At the entry point, provide `std.sys.Host`, `std.tasks.PoolTasks` and any application services. Call `Workflows.worker(options)?` to manage the stop source and log worker errors. Use `Workflows.serve` to supply your own stop source and observer.

```rust
let review = Approval.start(mut client, "review-72", "approvals", "release")?
let current = review.status(mut client)?
let reviewer = review.approve(mut client, "ada")?
let result = review.result(mut client)?
```

The returned handle targets the started run. `Approval.handle("review-72")` targets the current run. Start, update and signal methods generate a fresh ID per call. For retries across calls, reuse a stable ID through `start_with_id`, `approve_with_id` or `withdraw_with_id`. Queries take exactly the arguments declared on the workflow.

### Publish progress from workflows and handlers

For workflows derived with `Eq` and `std.Json`, application mode generates `modify`. The explicit registry mode also generates it for workflows with suspending handlers. It reads the latest state and applies a synchronous change. The workflow reconstructs these changes during replay. Keep the callback deterministic. It adds no commands or extra history payloads.

```rust
Approval.modify(mut wf) { mut s => s.reminded = true }?
```

Queries see these changes alongside signal and update reductions. When a query or validator arrives before normal execution, the SDK can replay a private copy to reconstruct committed writes. This costs extra work on long histories. Use `modify` to publish a change before a wait. Use `apply_*` for a change that depends only on a successful result. Applying the same change with both methods will double it.

```rust
// Inside a handler with mut wf: temporal.Context
Counter.modify(mut wf) { mut state => state.value += amount }?
wf.sleep(1)?
let current = Counter.state(wf)?.value
```

An accepted update can fail after publishing a change. Its failure does not roll the change back. Validate first for input rejection, or write only after the operation succeeds. A mutation closure borrows the state just for that call. The context cannot be borrowed again to suspend inside it. See [handler behavior and migration](HANDLERS.md).

### Configure activities

Accept an optional first `temporal.ActivityInfo` parameter to inspect the activity ID, type, workflow ID, attempt and local flag. For remote heartbeats and cancellation, use `temporal.ActivityContext` instead. Neither parameter goes on the wire.

All three forms can declare `fails { temporal.ActivityFailure }`. Use `ActivityFailure.permanent("bad key")` for invalid input and `ActivityFailure.retryable("Unavailable", "try later")` for transient errors. The heartbeat path preserves the latest checkpoint on failure. The original `temporal.Failure` remains non-retryable. To cap each attempt at five seconds, all attempts at 30 seconds, and the attempt count at four, use `temporal.ActivityOptions.retrying(5, 30, 4, std.time.millis(500))`.

### Test without a server

```rust
let env = Approval.test_start("release")?
env.advance(std.time.millis(30000))?
assert env.activity_count("Remind") == 1
let item: str = env.activity_input(0)?
assert item == "release"
env.complete_activity(0, "sent")?
let status: Approval = env.query("status")?
assert status.reminded
```

The [in-process runner](pkg/sdk/src/testing.blood) executes registered workflow code and replays a synthetic history after every step. It supports virtual timers, synchronous updates, signals, queries and manually completed remote activities. Use zero-based scheduling indexes to supply mock results in any order or inject terminal failures through `fail_activity`. Use `temporal.Arguments` for positional input. See the [approval tests](pkg/sdk-core/tests/fixtures/approval/approval_tests.blood).

Use the live suite for server retries, worker restarts, heartbeat transport, local activities, deferred handlers, children and other commands. Unsupported commands fail explicitly in the runner.

## Worker execution

Sticky workers retain parsed history and append new events. Derive `Eq` and `std.Json` on a generated workflow to reuse reducer snapshots. Eviction and restart rebuild state from service history. Workflow functions still run again and can scan earlier messages. Keep them deterministic.

Start independent local activities with `Validate.start_local(mut wf, item, options)?` and collect each result with `wf.wait(handle)?`. Use `Validate.local` to start and wait in one call. Local activities share a bounded pool (`WorkerOptions.local_activity_slots`, default 4). While a batch runs, the worker renews the workflow task at 80% of its timeout. Results commit in command order. New signals wait for the batch to finish. Cancellation is cooperative. A blocking activity can use `LocalActivity.wait_cancelled`. Provide `std.tasks.PoolTasks` for the `std.tasks.Tasks` effect on `Client.work_with_local`, `Client.work_with_local_activities` and `Registered.start_eager`.

## Find an example

| Example | What to look for |
| --- | --- |
| [Shop](pkg/sdk/examples/shop) | Typed activities, signals, validated updates, queries, cancellation, child races and offline replay |
| [Workflow context](pkg/sdk/examples/workflow_context/workflows.blood) | Workflow time, seeded randomness, patch markers, headers, memo and search attributes |
| [Activity heartbeats](pkg/sdk/examples/activity_heartbeating) | Automatic heartbeats, restoring a checkpoint and cooperative cancellation |
| [Local activities](pkg/sdk/examples/local_activities) | Inline retries and long backoffs that survive worker restarts |
| [Timers](pkg/sdk/examples/timer_examples) | Subsecond deadlines and generated child IDs |
| [Worker tuning](pkg/sdk/examples/worker_tuning) | A bounded sticky cache, adaptive concurrency, Prometheus text and OpenTelemetry spans |
| [Deployment routing](pkg/sdk/examples/deployment) | Stable and canary versions, traffic ramping and a pinned override |
| [Eager start](pkg/sdk/examples/eager_start) | Scoped RPC settings, links and inline dispatch |
| [Data converter](pkg/sdk/examples/data_converter) | Binary data, null, positional input, compression and external references |
| [mTLS](pkg/sdk/examples/mtls) | Scoped client calls with OpenSSL 3 and a client identity |
| [Schedules](pkg/sdk/examples/schedules) and [Nexus](pkg/sdk/examples/hello_nexus) | Calendar changes, typed operations and workflow-backed callbacks |

## Compare Blood with Rust

The [history harness](pkg/sdk-core/tests/parity.py) uses the official [Rust SDK 1.4.0](https://github.com/temporalio/sdk-rust/tree/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6). Install Python 3.9+, Cargo with Rust 2024 support, and protoc. Run all 31 scenarios or select a subset.

```sh
python3 pkg/sdk-core/tests/parity.py
python3 pkg/sdk-core/tests/parity.py approval approval-tie approval-retry approval-inflight heartbeat-retry
python3 pkg/sdk-core/tests/parity.py overlap heartbeat parallel continue
python3 pkg/sdk-core/tests/parity.py --port 7233 quote child timeout
```

By default the harness builds both workers, starts a disposable loopback server on port 19473, uses distinct queues and stops the processes it started. Pass `--port` to use a running local server. Raw histories, normalized traces, worker logs and client observations stay in `bin/parity/<run>/`.

The [Blood client](pkg/sdk-core/tests/fixtures/approval/main.blood) drives both the [Blood workflow](pkg/sdk-core/tests/fixtures/approval/workflows.blood) and its [Rust counterpart](pkg/sdk-core/tests/integ_tests/rust/src/approval.rs). Both return the same status object. The harness also checks the expected events and observations independently for each worker.

| Scenario | Required behavior |
| --- | --- |
| `approval` | A repeated start returns the same run. A rejected update leaves the deadline armed. A valid approval cancels it. |
| `approval-tie` | The worker stops before expiry. Withdrawal arrives after the timer fires but before the next task starts. Neither worker schedules a reminder. |
| `approval-retry` | A retryable reminder failure reaches attempt two. The status query retains the reminder after restart. |
| `approval-inflight` | An approval accepted during delivery survives the workflow's subsequent state change. |
| `heartbeat-retry` | The second attempt restores the checkpoint saved before a typed failure. |
| `deposit`, `overlap`, `async-signal` | Timers, interleaved state changes and results replay without private markers. |
| `reserve` | A cold query sees a pending write. Two updates finish in reverse order across three timers. |
| `decline` | Failure after acceptance preserves the write. The harness checks each SDK's exact failure structure. |
| `patch` | A patch marker precedes its visibility upsert and the first completed task carries Core flag 2. |

For the tie, the Rust fixture places the decision branch first in its ordered `select!` and disables sticky routing on that queue. This tests an explicit workflow choice. Other SDKs can choose a different order. The virtual runner also checks the three non-tie approval results using mocked activity completions. Only live workers exercise server retries and events delivered together in one task.

The comparator checks ordered application events, payloads, durations, causal references and terminal outcomes. Client assertions cover queries and rejected updates. It ignores successful workflow-task bookkeeping, worker identity, the Blood failure source label and wall time, and maps generated identifiers by role. Only the deliberate heartbeat crash allows a sticky schedule-to-start timeout followed by normal requeue. Use `--strict-markers` to include Blood's private handler markers. A task failure, truncated run or semantic difference fails the check.

Each scenario requires both workers to replay both original histories. Handler cases always compare markers strictly. The old `--cross-replay` flag is accepted for compatibility. See [the optional Python and Go checks](HANDLERS.md#reproduce). The Nexus case compares callers against one Blood endpoint. Deployment tests compare stable, canary and pinned routing.

Compare existing CLI exports without starting a server, or replay a Blood history against the shop implementation.

```sh
python3 pkg/sdk-core/tests/parity.py --compare blood.json rust.json
bin/shop replay blood.json
```

### Replay in both directions

The replayers use the exported events without renumbering IDs or inserting metadata. To repeat the cross-SDK checks offline, use the binaries from the live run and replace `RUN_ID` with its directory name.

```sh
python3 pkg/sdk-core/tests/parity.py --replay-pairs bin/parity/RUN_ID \
    approval approval-tie approval-retry approval-inflight heartbeat-retry
```

New Blood runs number workflow timers from 1 independently of activities. The first successful workflow task records the SDK name, Core’s `MoveTerminalCommands` flag and `UpsertSearchAttributeOnPatch`. They preserve timer cancellation before workflow closure and the visibility upsert after a patch. Older Blood histories missing these flags may still fail Rust replay.

Blood preserves the original `timer-0` naming scheme when replaying or continuing older runs whose first completed task lacked SDK metadata. Rust 1.4.0 can still reject those historical exports. Omitting the scenario names checks every pair in a complete recording and exits nonzero on incompatibilities. Versionless Blood runs keep their original handler markers. Rust cannot consume those markers. Test recorded histories before moving a deployment.

## Verify the SDK

```sh
blood pkg fetch
etc/verify
BLOOD_NO_VERDICT_CACHE=1 FUZZ_CASES=1024 MTLS_TEST=1 etc/verify
```

`etc/verify` requires the paired Rust history comparison and exits unsuccessfully if a pair fails. Install Bash, Python 3.9+, jq, uuidgen, netcat, the Temporal CLI, Cargo with Rust 2024 support and protoc. It starts an in-memory server on port 18233. Override it with `TEMPORAL_TEST_PORT`. The optional mTLS test uses Node.js and OpenSSL 3, with Homebrew on macOS. The tested environment used Apple Silicon, Blood 0.0.19, Temporal CLI 1.6.0 and Server 1.30.0.

- [Compiler checks](pkg/sdk-core/tests/workflows_trybuild/check) reject host reads and sleeps in workflows, direct catalog access, mutable queries, bad activity arguments and reuse of a consumed activity task.
- [Blood verification](pkg/sdk-core/tests/integ_tests/properties.sh) exercises race safety, fair progress, update visibility, linearizability and fuzzing. The saved decoder witness is expected to pass against the repaired decoder.
- [Live tests](pkg/sdk-core/tests/integ_tests) restart workers, replay saved histories and ensure changed decisions fail.

## Package layout and scope

The [workspace](workspace.blood) uses the Blood `pkg/` convention. [Client](pkg/client/src), [workflow](pkg/workflow/src), [SDK](pkg/sdk/src), [core](pkg/sdk-core/src), [common](pkg/common/src) and [protocol](pkg/protos/src) sources share the [temporal package](pkg/package.blood). The [generator](pkg/macros/src/temporal-gen) reads compiler signatures. Generic [ProtoJSON](pkg/protojson), [well-known types](pkg/wellknown) and [mTLS](pkg/grpcmtls) have separate manifests.

This is an experimental SDK. Blood checks declared effects and ownership. Replay is still required to catch changes in workflow decisions. Generated results use JSON. The external storage example uses a loopback store. Scoped mTLS clients do not configure the worker pool. The suite covers selected Rust behavior and does not certify production or Temporal Cloud compatibility.
