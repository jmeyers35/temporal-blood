# Suspended handlers and history compatibility

## What a caller can rely on

An update can publish a change, wait, observe another handler’s change and then succeed or fail. A validator rejects before acceptance. A failed accepted update has an outcome in history and does **not** undo its earlier writes. Re-read state after every wait if the result depends on the latest value. For exclusive access, enforce a reservation or a queue in workflow code. Overlap alone gives no FIFO completion guarantee.

The original Blood SDK treated a suspended handler as a computation whose only state change was the successful result reducer. Each invocation restarted from its entry point. The runtime needed private markers to identify its commands and to persist a signal result. This hid intermediate state from the caller and made otherwise matching histories incompatible. Both problems require knowing which turn ran, what it saw and what it scheduled.

## Handling errors inside a signal

A signal has no response channel. For an expected business rejection, record the reason in workflow state and return normally. Use an update with a validator when the caller needs a rejection.

An uncaught `WorkflowError.application(message)` in a signal fails the entire execution without retry. `WorkflowError.retryable(message)` allows the workflow retry policy to start another run. An accepted update that returns either error fails its own request. `WorkflowError.task(message)` fails the current workflow task, so Temporal can retry it against the same input. Reserve that for a worker problem that a retry or deployment can resolve.

## Registering handlers

The [shop Counter](pkg/sdk/examples/shop/workflows.blood) implements `temporal.Workflow<i64, i64>` on `Counter`. Its `handlers` method receives a scoped `temporal.Handlers<Counter, i64, i64>`. The SDK calls the method at registration and again for each operation. Keep registrations deterministic. Run workflow logic inside callbacks.

Register the workflow with `temporal.register_workflow(Counter.definition())`. The definition fixes the workflow state, input, and output types. Counter needs snapshots because its `reserve` update calls `modify`.

`temporal.internal.MessageReplayRegistration` rebuilds state from initialization, visible messages, and handler completions. It skips the snapshots that record explicit `modify` writes. This internal adapter supports non-JSON state and has no effect on the worker's sticky cache. The shop Reminder changes state only through its `change` signal, so `temporal.internal.register_message_replay(Reminder.definition())` can rebuild its state without snapshots. Both registration functions require `std.Clone` for state and `std.Json` for output.

Declare each wire name once in a typed definition. The first type parameter is the state type. For example, `Counter.set()` returns a definition that the worker and [client](pkg/sdk-core/tests/fixtures/clientdemo/main.blood) both use.

```rust
pub fn Counter.set() -> temporal.UpdateDefinition<Counter, i64, i64> {
    temporal.UpdateDefinition { name: "set" }
}
```

Use `SignalDefinition<S, I>` for signals and `QueryDefinition<S, I, R>` for queries. For `signal0` and `query`, use `temporal.Arguments` as the input type and pass `temporal.Arguments.new()` from the client. For a deferred signal, the reducer's input stays local to the worker.

This excerpt pairs each validator with its update. Blood checks that both accept the same input type. For a deferred handler, the completion reducer takes the body's successful result type.

```rust
h.validated_update(Counter.set(),
    { s, n => try Counter.validate_set(s, n) },
    Counter.update_set)
h.validated_deferred_update(Counter.deposit(),
    { s, n => try Counter.validate_deposit(s, n) },
    { mut wf, n => try Counter.update_deposit(mut wf, n) },
    Counter.apply_deposit)
h.deferred_update(Counter.reserve(), { mut wf, n => try Counter.update_reserve(mut wf, n) })
```

Register exactly one `init` or `init0` and at most one `run` and `on_cancel` each. If you omit `run`, the workflow folds visible messages on each task and waits indefinitely. Handler names must be nonempty and unique within each message kind. A query and a signal can share a name. The SDK reserves the query name `__temporal_workflow_metadata`. Invalid registrations fail before callbacks run.

| Registration | Behavior |
| --- | --- |
| `signal`, `signal0` | Mutate state synchronously. Supply the expected type name to `signal` for malformed payload errors. |
| `query`, `query_with` | Read immutable state. Use `query_with` for a query with an argument. |
| `update`, `validated_update` | Return a synchronous reply. Validators read immutable state before admission. |
| `deferred_signal`, `deferred_update_apply`, `validated_deferred_update` | Run with a workflow context. Apply the reducer only on success. |
| `deferred_update` | Return the result without a reducer. Use `modify` for explicit writes. |
| `on_cancel` | Run cleanup with the workflow context on cancellation. |

Synchronous handlers use inbox state by default. Call `h.main_writes()` to project main workflow writes, as in Approval. Any deferred handler selects concurrent execution regardless of registration order. Counter sets `h.policy(.Wait)` and calls `wf.wait_for_handlers()?`. The default policy is `.Abandon`.

The builder runs validators only on admission. Restoration decodes accepted messages again without validation and checks synchronous replies against history. The SDK resumes deferred handlers in inbox order and folds successful completions into the timeline. With `WorkflowRegistration`, queries and validators see committed `modify` writes.

The SDK infers `temporal.internal.StateMode` from registered callbacks. Both adapters default to `temporal.internal.HandlerPlan<S, I, O>`. To select the mode and route messages yourself, implement the internal trait `temporal.internal.WorkflowDefinition<S, O>` on a type `D`. Supply it as the last type parameter in `WorkflowRegistration<S, I, O, D>` or `temporal.internal.MessageReplayRegistration<S, I, O, D>`.

## Writing state before a wait

`Counter.registry()` returns the workflow registration. Call `modify` before a wait to make a change visible to other handlers.

```rust
pub fn Counter.update_reserve(mut wf: temporal.WorkflowContext, amount: i64) -> i64 fails { temporal.WorkflowError } {
    Counter.registry().modify(mut wf) { mut state => state.value += amount }?
    wf.sleep(if amount == 10 { 4 } else { 1 })?
    if amount < 0 { fail temporal.WorkflowError.application("reservation declined") }
    Counter.registry().modify(mut wf) { mut state => state.value += 1 }?
    Counter.registry().state(wf)?.value
}
```

The [checked-in version](pkg/sdk/examples/shop/workflows.blood) adds a second one-second wait for amount 10 to distinguish interleavings. The mutation closure has a short mutable borrow, no service capabilities and no suspension point. The registration reads the latest typed state, applies the closure and checkpoints it with the current timeline position in memory. State must round-trip through JSON and compare equal. A query borrows immutable state. Compile-fail tests reject query mutation and environment access inside the closure.

Keep `apply_*` for success-only changes, as in `apply_deposit`. Adding both a pre-wait increment and a reducer for that increment will double it.

## Experiments

| Probe | Before | After |
| --- | --- | --- |
| Start 5, reserve 10 | Blood and Rust both ended at 16. During the wait Blood reported 5 and Rust 15. | A pending query and a query on a fresh worker both report 15. |
| Reserve −1, then fail | Blood stayed at 5. Rust published 4 and retained it. | Blood, Rust and Python retain 4 after failure and restart. Go’s virtual test observes 4 while pending and at exit. |
| Two updates and a signal | A prototype assigning one command per handler passed the three original Rust cases but failed the multi-wait history at step 0. | Accept +10 then +15, signal +2. Timer IDs start 1, 2, 3 with delays 4, 1, 1 seconds and fire 2, 1, 3. The second update returns 33, then the first returns 34. The final query and result are 34. |
| Deposit, overlap, delayed signal | All three passed the original trace comparison. All six opposite-SDK replays failed. Rust saw a private marker where it expected a timer. Blood rejected step 0. | The handler cases require zero markers, raw timer IDs, observations, ordered traces and replay of untouched exports in both directions. |
| Remove a recorded response after its workflow task committed | The old replayer accepted this open prefix. | Blood reports `missing recorded handler completion`. Separate tests change timer order, update payloads and a legacy signal result. |
| Patch and visibility upsert | Even with a matching trace Rust rejected the upsert in the Blood export, the sole failure in a 68-export replay sweep after the handler fix. | First-task Core flag 2 enables the existing upsert on Core replay. The harness checks both metadata and adjacency to the patch marker. |

The [runtime](pkg/workflow/src/turns.blood) replays committed task prefixes on isolated copies. It carries forward operation ownership, completion order and writes visible to later turns. Each turn must match the next available operation in its own scheduling task. Searching for a matching payload would conceal reordered commands. A signal has no wire response, so its local result is inserted among that task’s update responses at its actual turn. Appending it at the end broke a cold query after three timers fired in a batch, even though the workflow had already returned 38. A standalone query excludes inputs awaiting their workflow task.

This trades CPU and memory for replayability. The worker retains event bytes for concurrent workflow types and reconstructs only when a deferred message exists. On one Mac, seven fresh-process replays per variant, median including startup, 80 ordinary signals took 181 ms with unconditional reconstruction and 10 ms with the selected path. With one delayed signal and 80 ordinary signals (333 events), rebuilding the main predicate state at every wait took 179 ms. Scanning the main timeline once took 20 ms. Handler waits still reconstruct their own prefix. Long histories with many handler turns can incur superlinear work. These figures describe these fixtures only.

## Upstream evidence and choices

* Rust 1.4.0 exposes a scoped [state mutation closure](https://github.com/temporalio/sdk-rust/blob/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6/crates/workflow/src/workflow_context.rs#L2887) and explicitly [waits for a handler chain](https://github.com/temporalio/sdk-rust/blob/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6/crates/sdk-core/tests/integ_tests/workflow_tests/interceptors.rs#L330-L447). Core’s [flags](https://github.com/temporalio/sdk-rust/blob/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6/crates/sdk-core/src/internal_flags.rs#L32-L47), [patch machine](https://github.com/temporalio/sdk-rust/blob/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6/crates/sdk-core/src/worker/workflow/machines/patch_state_machine.rs#L120-L163) and [order test](https://github.com/temporalio/sdk-rust/blob/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6/crates/sdk-core/src/core_tests/updates.rs#L715-L747) explain the extra upsert. Core flags are replay inputs for Core-based workers.
* Go [validates in read-only mode on initial delivery, accepts, then executes](https://github.com/temporalio/sdk-go/blob/3ae8992c1694dac097f7f7b7abbf474bf8cf8aa7/internal/internal_update.go#L298-L341). Its [order](https://github.com/temporalio/sdk-go/blob/3ae8992c1694dac097f7f7b7abbf474bf8cf8aa7/internal/workflow_testsuite_test.go#L597) and [overlap tests](https://github.com/temporalio/sdk-go/blob/3ae8992c1694dac097f7f7b7abbf474bf8cf8aa7/internal/workflow_testsuite_test.go#L766-L850) distinguish acceptance from completion. Go receives signals over channels. Application code must account for work it starts after receiving a signal.
* Python [validates and accepts before awaiting](https://github.com/temporalio/sdk-python/blob/93fc7628e7dffbc14f5e97157a7af50a7bada570/temporalio/worker/_workflow_instance.py#L764-L859). Its tests distinguish [task failure](https://github.com/temporalio/sdk-python/blob/93fc7628e7dffbc14f5e97157a7af50a7bada570/tests/worker/test_workflow.py#L6495), [abandonment and explicit draining](https://github.com/temporalio/sdk-python/blob/93fc7628e7dffbc14f5e97157a7af50a7bada570/tests/worker/test_workflow.py#L7636) and [application locking](https://github.com/temporalio/sdk-python/blob/93fc7628e7dffbc14f5e97157a7af50a7bada570/tests/worker/test_workflow.py#L9098). Python and Rust share Core, so Go’s independent scheduler is a useful check on semantics.
* All three allow progress by other work at a wait. Exact scheduling ties, exception conversion and how to drain signal work differ. Blood keeps explicit `wf.wait_for_handlers()?` and `.Wait` for workflows needing delivery guarantees. I recommend retaining the current `.Abandon` default for compatibility and considering a warning on unfinished close. Implicit waiting could keep a workflow open indefinitely.
* The decline fixture raises an application failure after acceptance. Blood matches Rust's [boxed execution error conversion](https://github.com/temporalio/sdk-rust/blob/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6/crates/workflow/src/runtime/instance.rs#L484-L492). The failure and its cause both carry the message `reservation declined` and empty application failure information. Clients that inspect `UpdateFailure` now see an empty type and a false `non_retryable` flag for these errors. Earlier histories with a non-retryable `BloodError` still replay. Validation rejections and handler cancellation keep their existing error types.

## Upgrade

Keep the wire names, modes and handler definitions stable when upgrading workers. Rebuild and replay saved histories. A concurrent workflow stamps its first successful task with SDK name `temporal-blood` and internal version `0.0.0+handlers.1`. Versionless Blood runs stay on the marker path even if their first deferred message comes later. Runs without SDK metadata retain legacy timer naming. Rust and Python histories use Core’s numeric timer IDs. Do not edit history to manufacture these distinctions.

The upgrade test stops an old worker after `delayed_add(3)` has scheduled its timer with balance 5. The new worker replays that open prefix, answers 8, processes `deposit(10)` and closes at 18. The export must contain exactly `blood-signal-owner`, `blood-signal`, `blood-update` in that order and replay on both workers. Keep old definitions for these runs. Introduce pre-wait mutations on new executions or a separately versioned workflow type. Avoid routing new histories back to old workers. Older private markers and missing Core flags can still block Rust replay.

Scope is the tested workflows and command sequences. Go was checked using its virtual scheduler, without a live Go worker or Go history interchange. The Blood virtual runner still handles synchronous updates only. The suite exercises restart, cancellation, early finish and overlapping waits on a live server. It does not establish universal portability of arbitrary application histories, cancellation orders or every SDK failure payload.

## Reproduce

Use Blood 0.0.22, native Clang, the Temporal CLI (tested 1.6.0 with server 1.30.0), Rust, jq and Python. Start in the SDK checkout with the changes applied. The commands below use Bash. The dev servers are disposable and local.

```bash
blood pkg fetch
etc/verify
D=$(ls -td bin/parity/* | head -1)
python3 pkg/sdk-core/tests/parity.py --replay-pairs "$D"
# Standalone focused rerun on a fresh server
python3 pkg/sdk-core/tests/parity.py --strict-markers --cross-replay deposit overlap async-signal reserve decline patch
```

To reproduce the original six replay failures, build the archived worker from `18b11d3` with Blood 0.0.19. The original harness reports success on the live comparisons and fails the offline command. Keep the original binary for the upgrade test.

```bash
OLD=$(mktemp -d)
git archive 18b11d3 | tar -x -C "$OLD"
(
  cd "$OLD"
  export BLOOD_TOOLCHAIN=0.0.19
  blood pkg fetch
  python3 pkg/sdk-core/tests/parity.py deposit overlap async-signal
  python3 pkg/sdk-core/tests/parity.py --replay-pairs "$(ls -td bin/parity/* | head -1)" deposit overlap async-signal
)
python3 pkg/sdk-core/tests/upgrade_handlers.py "$OLD/bin/shop"
```

Optional Python interop, using the complete run saved in `D`.

```bash
python3 -m venv bin/py-sdk
PY=bin/py-sdk/bin/python
"$PY" -m pip install temporalio==1.38.0
"$PY" pkg/sdk-core/tests/python_handlers.py --live "$D"
P=$(ls -td bin/python/* | head -1)
"$PY" pkg/sdk-core/tests/python_handlers.py "$D"/{deposit,overlap,async-signal,reserve,decline}.{rust,blood}.json "$P"/*.python.json
for f in "$P"/*.python.json; do
  q=$(jq -r '.events[0].workflowExecutionStartedEventAttributes.taskQueue.name' "$f")
  bin/lifecycle protobuf "$f" | bin/rust/release/counter-interop replay "$q" || exit 1
done
```

For Go, run these commands with a local upstream checkout at `3ae8992c1694dac097f7f7b7abbf474bf8cf8aa7` and Go 1.26. Set `GO_SDK` to its path.

```bash
TEST="$PWD/pkg/sdk-core/tests/integ_tests/reserve_test.go"
(
  cd "$GO_SDK"
  go test -v ./internal -run '^Test(UpdateValidatorFnValidation|WorkflowUpdateOrderAcceptReject|AllHandlersFinished|WorkflowAllHandlersFinished)$'
  go test -v -timeout 30s "$TEST"
)
```
