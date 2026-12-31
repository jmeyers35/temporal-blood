---
name: formal-verify-temporal-blood
description: "Use TLC to check temporal-blood changes to workflow replay, event groups, update admission, handler suspension and cancellation, committed queries, sticky history, task completion, or worker shutdown. Review counterexamples and keep the bounded models in sync."
---

# Check temporal-blood state machines

## Run the checks

Run these commands with [just](../../../justfile) at the repository root. TLC explores every reachable ordering in the finite models. Blood exercises the actual implementation, including encoding and error paths that the models omit.

```bash
just formal
just native-models
just linearizable
just properties
just test pkg/sdk-core/tests/event_groups_tests.blood --engine native
```

Use Java 21 and a `tlc` command that runs `tlc2.TLC`. The TLA+ v1.7.4 jar reports TLC `2.19` at `5a47802`. Its SHA-256 is `936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88`. With the local wrapper, set `TLA2TOOLS_JAR` to select that jar. Use Blood 0.0.28 and Clang for the native tests. The property script also runs VM fuzz cases and a saved witness.

`just formal` copies the specs and configs to a fresh directory under `/tmp`. It uses one worker, seed 1, fingerprint polynomial 0, and default deadlock checking. It stops on the first failure. Require three completed searches with no error and empty queues. Only intentional terminal states have a `Done` self-loop.

`just verify` runs the formal checks when it finds `tlc`. In [CI](../../../.github/workflows/ci.yml), the SDK job prints a skip when TLC is absent. The formal job installs both TLC and Blood 0.0.28, verifies their checksums, and fetches the Blood packages. It runs all three searches and validates the traces. Locally, a missing Blood executable skips only the trace checks. An installed tool that fails must fail the run.

### Check native behavior

`just native-models` compares reachable edges with SDK observations. Require proved conformance and caught mutations. The channel tests supply HTTP/2 plaintext and simulated sockets. The pool tests record intercepted RPCs and handler outcomes before checking each prefix. Shutdown progress assumes authorized polls, running handlers, and responses eventually finish.

`just linearizable` records overlapping activity grants and cache operations. Each recorded history must admit a sequential order that respects completed calls. This check covers only observed schedules.

On Linux, run `just sanitizers` with Clang, its sanitizer runtimes, and the OpenSSL CLI. Run `just guard-underflow` separately. UBSan checks the Unix C companion. The system OpenSSL library remains uninstrumented. Use `MTLS_TEST=1 just live` with Node.js for real TLS and proxy traffic.

### Validate Blood traces

Run `just formal-traces` alone to repeat the trace checks. The runner disables Blood's verdict cache and captures native test output with `--show-output`. Only the tests have the extra `.Stdio` capability. Each `TRACE` line carries a scenario name and one observed TLA+ tuple.

[CheckTrace](../../../formal/tla/CheckTrace.tla) reads a temporary `Observations` module per scenario. Each scenario pins the model inputs in `Init`. `InitialObservation` compares the first tuple with the initial state. Filtering by the first tuple alone can make TLC pass with zero states. Each later tuple must match one `Next` action that changes the observation. A missing successor deadlocks. `CompleteTrace` requires the last index and the scenario endpoint to coincide. The terminal self-loop consumes no input. Require one distinct state per observation and the final line `Checked 10 Blood traces (61 steps)`.

| Projection | Blood test and scope |
| --- | --- |
| [HandlersTrace](../../../formal/tla/HandlersTrace.tla) | [Admission](../../../pkg/sdk/src/admission_trace_tests.blood) sends real protocol messages through `handle_updates`. It reads the reply, inbox size, writes, workflow command count and balance on an evaluated copy. Three rejections take one step each. A successful `later(4)` takes two steps through `run_handler` and raises the balance to 13. The main workflow has not run on that copy. |
| HandlersTrace | [Counter](../../../pkg/sdk/examples/shop/counter_trace_tests.blood) passes `Counter.registry()` to a [test helper](../../../pkg/sdk/src/counter_trace_tests.blood). Two `reserve` updates run with both timers in task 2, in either order across tasks 2 and 3, or with event 20 in task 3. |
| [ReplayTrace](../../../formal/tla/ReplayTrace.tla) | [Grouped timers](../../../pkg/sdk-core/tests/replay_trace_tests.blood) replays a timer issued by the first decision. Seven steps check the cursor, active groups, fresh command tags, pending continuation and returned command count. The test buffers observations in its workflow details until it can write to stdout. |
| [StickyWorkerTrace](../../../formal/tla/StickyWorkerTrace.tla) | [Replacement checkout](../../../pkg/sdk-core/tests/sticky_trace_tests.blood) checks two checkouts and two resumes for run A. The slot tickets, cache and activation IDs distinguish the task's event 6 from the fetched signal. The trace ends before the response RPC. |

`TestEnvironment.update` rejects deferred answers. The environment has no workflow cancellation method. The Counter helper calls `handle_updates` and builds encoded history with the actual acceptances, timer commands, and update responses. It uses `offline_workflow` and `decide` on each task. To inspect the first turn separately, it calls `reconstruct` and `run_handler(0)` on a copy. Task ranks come from activation IDs. Writes carry task, turn, and balance. Replies carry one-based inbox index, visible task, and value or error. Unfinished timer records supply owner keys `u1` and `u2`.

| Scenario | Observations | Expected result |
| --- | --- | --- |
| Together | 10 | Both timers fire in task 2. The second reservation keeps the initial decrement and returns "reservation declined". The count is 7. |
| Forward and Reverse | 14 each | The first or second reservation settles first. Counts are 22, 23, and 24. |
| Canceled | 11 | The second reservation settles in task 2. The last query returns 23. Task 3 cancels the first timer and preserves the settled reply. |

Each ordinary task ends with a standalone `count` query on the recorded history. For the last ordinary task of a completed pair, the helper appends an undelivered `add(2)` before the query. The cancellation trace ends at cleanup. It checks the timer ID in the cancel command and the workflow close command. It does not query a closed workflow.

Review each bounded search with pstack's `/statechart`. Use its pinned toolchain for charts. Newer TLC builds, such as the previously tested v1.8.0 build, use a different XML format. Follow the shortest failing path or inspect the passing chart. Large graphs can produce a report without a diagram. Keep the report and TLC output outside the checkout.

## Coverage at f25929b

Sync commit for all three models is `f25929b`. Paths below start at the repository root. `pc` names control locations in the cited functions. One-based TLA+ positions correspond to zero-based Blood indices. History IDs and task boundaries preserve order. These are handwritten safety models. Review source changes even when all ten sampled traces pass.

### [Replay](../../../formal/tla/Replay.tla) and [bounds](../../../formal/tla/Replay.cfg)

Replay must consume exactly the matching history prefix and preserve the groups active at each command. Drift can repeat work or attach the wrong label to a continued run.

- `Init` projects `BaseWorkflowContext.records` after `pkg/workflow/src/workflow.blood` (`append_events`, `apply_history`) and `pkg/sdk-core/src/worker/workflow/runtime_replay.blood` (`apply_event` event 17, `remember`). Each `Record` keeps the numeric timer ID and seconds.
- `ExactReplay` covers `StartOperation` and `DecideTask`. `pkg/common/src/timing.blood` (`schedule_timer`) builds the next command. `start_operation` in `workflow.blood` checks `matches_command` and `same_duration` in `runtime_replay.blood` at `cursor`. Only fresh timers append command slots. `decide_task` rejects leftover records before sending.
- `ScopedTimers` covers `EnterInner` and `LeaveGroup` in `pkg/workflow/src/event_groups.blood` (`WorkflowContext.with_event_group`, `group_markers`). `groups` represents `WorkflowContext.event_groups`. `commandGroups` represents `BaseWorkflowContext.command_groups` by fresh command index. Defers fill empty slots and restore the outer scope. `pkg/sdk-core/src/worker/worker.blood` (`respond_workflow`) appends these bytes.
- `GroupedContinue` covers `ContinueAsNew`. `pkg/workflow/src/commands.blood` (`BaseWorkflowContext.continue_as_new`) puts command 10 in `temporal.internal.Suspended.pending`. `pkg/workflow/src/author.blood` (`WorkflowContext.continue_as_new`, `block`) attaches field 302 before unwind. `pending` tracks those markers separately. `innerId` and `closeAt` select nesting and the call site, as in `pkg/sdk-core/tests/event_groups_tests.blood` (`GroupedContinue`, `check_continue_group`).

Bound the history to zero through two timer starts with IDs and seconds in {1, 2}. The workflow schedules a one-second inner timer and optionally a two-second outer timer before continuing. Use two valid groups with repeated or distinct IDs. Assume main workflow ownership and no unfinished handlers. Exclude cancellation, legacy IDs, non-timer matches, renewed local activities, interceptor rewrites, full wire encoding, and server acceptance of the continuation.

### [Handlers](../../../formal/tla/Handlers.tla) and [bounds](../../../formal/tla/Handlers.cfg)

A handler can see earlier writes and suspend. A failed accepted update keeps its earlier writes. Misordering can change balances, swap replies, or expose an undelivered signal to a query. See [Workflow handlers](../../../docs/reference.md#workflow-handlers).

- `Init` starts before admission. `Admit` represents one request in `pkg/workflow/src/messages.blood` (`handle_updates`). The registered handler calls `WorkflowRegistration.dispatch` or `temporal.internal.MessageReplayRegistration.dispatch` in `pkg/sdk/src/workflow_registration.blood`. The `temporal.internal.StateMode` selects the input to restoration. `.Inbox` uses the inbox directly. `.Projected` and `.Concurrent` first project the workflow. Only `.Concurrent` folds the timeline with completions. Both adapters call `temporal.internal.WorkflowDefinition.route` with validation enabled before `admit_answer`. Restoration calls `route` with validation disabled.
- `ValidatorRejection` checks that a negative `add` on `TallyDefinition` in `pkg/sdk/src/workflow_registration_tests.blood` leaves the inbox, writes, timers, and completions empty. The Blood trace reads the balance separately because the model derives it from the inbox and completions. A rejection still sends protocol command 14. It schedules no workflow command. `SyncAdmission` requires one acceptance and the updated balance for `add(4)`.
- `DeferredAdmission` checks the adapter test "state adapters admit only deferred updates with a concurrent handler". A deferred answer requires both `.Concurrent` and a matching `temporal.internal.WorkflowDefinition.deferred`. The invariant specifies both rejection messages independently of `MissingHandler`. It requires one acceptance for concurrent `later` and one per reservation for Counter.
- `TallyResume` requires exactly one completion at index 1, visible in task 1. The value must equal twice the delta. Both adapters fold this result through `BaseWorkflowContext.timeline` to reach 13.
- `TurnVisibility` checks the two accepted `reserve` requests in `pkg/sdk/examples/shop/workflows.blood`. `prepare_definition` scans the inbox in order. `WorkflowContext.run_handler` in `pkg/workflow/src/updates.blood` sets the turn to the inbox index plus one. The `reserve` registration in the `Workflow<i64, i64>` implementation for `Counter` calls `Counter.update_reserve` through `temporal.internal.HandlerPlan.resume` in `pkg/sdk/src/handler_builder.blood`. `RunHandler` models the effective writes of one turn through `WorkflowRegistration.modify`. `SavedState` selects writes by task and turn as in `pkg/workflow/src/snapshot.blood` (`WorkflowContext.store_state`, `BaseWorkflowContext.saved_state`).
- `OrderedReplies` checks `Completion.index`, `visible_at` and value against timer delivery order, then inbox order within a task. `firedAt` ranks event 18 deliveries. A wait produces no reply. A negative reservation fails after acceptance and keeps its first write. `Balance` independently counts successful resumes. `NextTask` advances the prefix as in `pkg/workflow/src/turns.blood` (`reconstruct`).
- `CommittedProjection` checks the entire recorded task suffix and balance. `project_registered` in `snapshot.blood` uses `trim_pending_input` and `committed_prefix` in `pkg/sdk/src/replayer.blood`. `WorkflowRegistration.restore` and `fold` use the timeline for concurrent state. `Counter` registers `Counter.query_count` for `count`.
- `PendingTimers` checks the exact set of timer owners after each turn. The set starts empty. Each first sleep adds an owner. At every recorded task and query, the owners are exactly the reservations whose timers have yet to fire.
- `PendingCancellation` covers workflow cancellation before the second firing. Event 20 selects cleanup in `workflow.blood` (`decide_task`). `Registered.run` in `pkg/sdk/src/registry.blood` skips the settled handler. `cancel_handler` in `pkg/workflow/src/handlers.blood` calls `BaseWorkflowContext.cancel` on the owned timer and appends one "handler canceled" completion. The earlier writes and settled reply survive. Counter uses `.Wait` on ordinary return.

Start at 5. For Tally, use both adapters and all three modes with one `add(-1)`, `add(4)`, `later(4)` or `unrecognized(4)`. Stop synchronous calls at admission. The model treats the two restoration strategies as equivalent for these inputs.

For Counter, use two amounts in {-1, 2, 15}. Each sleeps once. Timers fire together or in either order in tasks 2 and 3. Cancellation can replace the task 3 firing. A final standalone query can have a pending `add(2)`. Use task rank for `through` and turn 3 as the query bound. Assume valid JSON, successful task commits and fresh concurrent metadata. Exclude legacy markers, multi-wait reservations, custom validator logic, local activity renewal, deferred signals, simultaneous cancellation and firing, and other close policies.

### [StickyWorker](../../../formal/tla/StickyWorker.tla) and [bounds](../../../formal/tla/StickyWorker.cfg)

A worker must replay the right task prefix, publish only the current eligible result, and drain slots before closing local jobs. A late reply can otherwise revive stale state or shutdown can strand work.

- `Init` starts inside `pkg/sdk-core/src/worker/pool.blood` (`worker_session`) with two polls already authorized. `run` indexes the run IDs. `stage` tracks each slot through `pooled_workflow` in `pkg/sdk-core/src/worker/slots.blood`.
- `Rehydrated` covers `Checkout` and `ResumeTask`. In `slots.blood`, `checkout` calls `take_history`. `history` represents the claimed `ExecutionState` prefix, then the events reconstructed by `sticky_history` and `resume_task`. The miss path truncates loaded history before appending the task's own delta. Each event retains its run ID for comparison with `Cold(run[s])`, the full task with a distinguishable speculative last event.
- `BoundedCache` covers `HistoryCache.entries` and oldest-entry eviction in `save_history`. `PublishedSafely` checks that `SaveHistory` respects `active` and each slot's `ticket`. `writer` tags the saved state with its source ticket for observation, as in `pkg/sdk-core/tests/slots_tests.blood` (`CacheSdk.observe`). `LatestSaved` requires publication after a successful latest save for the same run. `ReleaseCheckout` represents the deferred `release_checkout`. Each mutex acquisition is separate.
- `RespondWorkflow` models `reply` at the return of `respond_workflow` in `pkg/sdk-core/src/worker/worker.blood`. `complete_workflow_task` must succeed with an open execution, unchanged token, and zero reset field 3. A close command, renewal, reset, or error skips publication. Checkout and save by other slots can intervene across the RPC.
- `Drained` covers `RequestShutdown`, `JoinSlot`, and `CloseJobs` in `pool.blood` (`worker_slot`, `run_pool`). `stop` represents cancellation. `joined` counts joined workflow slots in drain order. `jobsClosed` marks `jobs.close()`. A shutdown request alone does not finish an in-flight poll.

Use one normal and one sticky poll, one task per slot, one or two runs, one warm entry, capacity one, and an idle local worker. History ends at 6, the sticky prefix at 3, and a fetch at 7. Assume matching workflow names, valid contiguous input, sufficient byte budget, and eventual RPC returns. Consider response classes independently. Exclude byte pressure, standalone queries, activity slots, new polls, network retries, and liveness under a hung RPC.

## Diagnose and update

1. Run `git diff f25929b -- pkg/workflow/src pkg/common/src/timing.blood pkg/sdk/src pkg/sdk/examples/shop pkg/sdk-core/src pkg/sdk-core/tests`. Include staged and working changes. Compare changed guards, event fields, and suspension or lock boundaries with the actions above.
2. Save the failing trace. Translate each step to a call and input. Check reachability against the real task metadata, server contract, and lock order. Reproduce with the closest Blood fixture in `pkg/sdk-core/tests/`, especially `event_groups_tests.blood`, `handlers_tests.blood`, `updates_tests.blood`, `close_tests.blood`, and `slots_tests.blood`. Use the live journey for server-dependent behavior.
3. If reachable, report the sequence, user impact, and first conflicting code decision. Preserve the failing invariant and leave product code alone. For an impossible transition, document the missing guard or ordering evidence, correct the model, and rerun. A missing local reproduction alone does not resolve a finding.
4. For an intended behavior change, update the model, config, coverage, and Blood tests together. Check sensitivity on disposable copies. Never edit the checkout for this test.

```bash
(
    set -e
    scratch=$(mktemp -d)
    trap 'rm -rf -- "$scratch"' EXIT
    cp formal/tla/*.{tla,cfg} "$scratch/"
    cd "$scratch"
    sed -i "s/pending' = groups/pending' = <<>>/" Replay.tla
    if tlc -workers 1 -seed 1 -fp 0 Replay.tla >trace 2>&1; then exit 1; fi
    grep 'Invariant GroupedContinue is violated' trace
    grep '^State ' trace
)
```

Repeat on fresh copies for other changes. Bypassing `TrimPendingInput` or returning only `<<7>>` must violate `CommittedProjection`. Removing the run ID comparison from `hit` must violate `Rehydrated`. Setting `owns == TRUE` in `SaveHistory` must violate `PublishedSafely`. Change an acceptance count or a `MissingHandler` message. Change the Tally reply index, value, or visibility. Replace the timer assignment in `RunHandler` with `timers' = timers` to violate `PendingTimers` on the first sleep. Make the same change in `CancelPending` to violate `PendingCancellation`.

For trace sensitivity, change an emitted tuple in a disposable runner copy before TLC reads it. Expect deadlock for a wrong inner label, stale ticket, incorrect resumed balance, swapped timer owners, incorrect count, or altered canceled reply. Check `InitialObservation` for a bad start and `CompleteTrace` for a truncated resume. A parser failure never counts. Run the clean runner and Blood suite again. Move the sync commit and diff baseline only after reviewing all covered code at the new commit. Use `/maintain-formal-verification-skill` for changes that missed this review.
