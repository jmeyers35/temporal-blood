---
name: formal-verify-temporal-blood
description: "Use TLC to check temporal-blood changes to workflow replay, event groups, update admission, handler suspension and cancellation, committed queries, sticky history, task completion, or worker shutdown. Review counterexamples and keep the bounded models in sync."
---

# Check temporal-blood state machines

## Run the checks

Run these commands at the repository root. TLC explores every reachable ordering in the finite models. Blood exercises the actual implementation, including encoding and error paths that the models omit.

```bash
export BLOOD_TOOLCHAIN=0.0.22
etc/verify-formal
pkg/sdk-core/tests/integ_tests/properties.sh
blood test pkg/sdk-core/tests/event_groups_tests.blood --engine native
```

Use Java 21 and a `tlc` command that runs `tlc2.TLC`. The tested TLA+ tools jar reports TLC `2026.12.24.201134` at `cc8aa01`. Its SHA-256 is `9b36e67cd0e1200c7c9cb7cb33ee3b23ace9df55d15e90a9a939f04a5a771ea1`. With the local wrapper, set `TLA2TOOLS_JAR` to select that jar. Use Blood 0.0.22 and Clang for the native tests. The property script also runs VM fuzz cases and a saved witness.

[The runner](../../../etc/verify-formal) copies the specs and configs to a fresh directory under `/tmp`. It uses one worker, seed 1, fingerprint polynomial 0, and default deadlock checking. It stops on the first failure. Require three completed searches with no error and empty queues. Only intentional terminal states have a `Done` self-loop.

[The main suite](../../../etc/verify) runs the formal checks when it finds `tlc`. The [CI jobs](../../../.github/workflows/ci.yml) install different tools. The SDK job prints a skip when TLC is absent. The formal job requires TLC and skips only trace validation when Blood is absent. Run with both tools to check the correspondence locally. An installed tool that fails must fail the run.

### Validate Blood traces

Run [etc/verify-formal-traces](../../../etc/verify-formal-traces) alone to repeat the trace checks. The runner disables Blood's verdict cache and captures native test output with `--show-output`. Only the tests have the extra `.Stdio` capability. Each `TRACE` line carries a scenario name and one observed TLA+ tuple.

[CheckTrace](../../../formal/tla/CheckTrace.tla) reads a temporary `Observations` module per scenario. Each scenario pins the model inputs in `Init`. `InitialObservation` compares the first tuple with the initial state. Filtering by the first tuple alone can make TLC pass with zero states. Each later tuple must match one `Next` action that changes the observation. A missing successor deadlocks. `CompleteTrace` requires the last index and the scenario endpoint to coincide. The terminal self-loop consumes no input. Require one distinct state per observation and the final line `Checked 6 Blood traces (16 steps)`.

| Projection | Blood test and scope |
| --- | --- |
| [HandlersTrace](../../../formal/tla/HandlersTrace.tla) | [Admission](../../../pkg/sdk/src/admission_trace_tests.blood) sends real protocol messages through `handle_updates`. It reads the reply, inbox size, writes, workflow command count and balance on an evaluated copy. Three rejections take one step each. A successful `later(4)` takes two steps through `run_handler` and raises the balance to 13. The main workflow has not run on that copy. |
| [ReplayTrace](../../../formal/tla/ReplayTrace.tla) | [Grouped timers](../../../pkg/sdk-core/tests/replay_trace_tests.blood) replays a timer issued by the first decision. Seven steps check the cursor, active groups, fresh command tags, pending continuation and returned command count. The test buffers observations in its workflow details until it can write to stdout. |
| [StickyWorkerTrace](../../../formal/tla/StickyWorkerTrace.tla) | [Replacement checkout](../../../pkg/sdk-core/tests/sticky_trace_tests.blood) checks two checkouts and two resumes for run A. The slot tickets, cache and activation IDs distinguish the task's event 6 from the fetched signal. The trace ends before the response RPC. |

These traces sample the implementation. The bounded searches also cover other orderings, failed matches, reservations, cancellation, publication and shutdown.

Review each bounded search with pstack's `/statechart`. Use its pinned toolchain for charts. The local TLC jar has a different XML format. Follow the shortest failing path or inspect the passing chart. Large graphs can produce a report without a diagram. Keep the report and TLC output outside the checkout.

## Coverage at f25929b

Sync commit for all three models is `f25929b`. Paths below start at the repository root. `pc` names control locations in the cited functions. One-based TLA+ positions correspond to zero-based Blood indices. History IDs and task boundaries preserve order. These are handwritten safety models. Review source changes even when all six sampled traces pass.

### [Replay](../../../formal/tla/Replay.tla) and [bounds](../../../formal/tla/Replay.cfg)

Replay must consume exactly the matching history prefix and preserve the groups active at each command. Drift can repeat work or attach the wrong label to a continued run.

- `Init` projects `Workflow.records` after `pkg/workflow/src/workflow.blood` (`append_events`, `apply_history`) and `pkg/sdk-core/src/worker/workflow/runtime_replay.blood` (`apply_event` event 17, `remember`). Each `Record` keeps the numeric timer ID and seconds.
- `ExactReplay` covers `StartOperation` and `DecideTask`. `pkg/common/src/timing.blood` (`schedule_timer`) builds the next command. `start_operation` in `workflow.blood` checks `matches_command` and `same_duration` in `runtime_replay.blood` at `cursor`. Only fresh timers append command slots. `decide_task` rejects leftover records before sending.
- `ScopedTimers` covers `EnterInner` and `LeaveGroup` in `pkg/workflow/src/event_groups.blood` (`Context.with_event_group`, `group_markers`). `groups` represents `Context.event_groups`. `commandGroups` represents `Workflow.command_groups` by fresh command index. Defers fill empty slots and restore the outer scope. `pkg/sdk-core/src/worker/worker.blood` (`respond_workflow`) appends these bytes.
- `GroupedContinue` covers `ContinueAsNew`. `pkg/workflow/src/commands.blood` (`Workflow.continue_as_new`) puts command 10 in `Suspended.pending`. `pkg/workflow/src/author.blood` (`Context.continue_as_new`, `block`) attaches field 302 before unwind. `pending` tracks those markers separately. `innerId` and `closeAt` select nesting and the call site, as in `pkg/sdk-core/tests/event_groups_tests.blood` (`GroupedContinue`, `check_continue_group`).

Bound the history to zero through two timer starts with IDs and seconds in {1, 2}. The workflow schedules a one-second inner timer and optionally a two-second outer timer before continuing. Use two valid groups with repeated or distinct IDs. Assume main workflow ownership and no unfinished handlers. Exclude cancellation, legacy IDs, non-timer matches, renewed local activities, interceptor rewrites, full wire encoding, and server acceptance of the continuation.

### [Handlers](../../../formal/tla/Handlers.tla) and [bounds](../../../formal/tla/Handlers.cfg)

A handler can see earlier writes and suspend. A failed accepted update keeps its earlier writes. Misordering can change balances, swap replies, or expose an undelivered signal to a query. See [HANDLERS.md](../../../HANDLERS.md).

- `Init` starts before admission. `Admit` represents one request in `pkg/workflow/src/messages.blood` (`handle_updates`). The registered handler calls `Stateful.dispatch` or `Uncached.dispatch` in `pkg/sdk/src/stateful.blood`. The `StateMode` selects the input to restoration. `.Inbox` uses the inbox directly. `.Projected` and `.Concurrent` first project the workflow. Only `.Concurrent` folds the timeline with completions. Both adapters call `WorkflowDefinition.route` with validation enabled before `admit_answer`. Restoration calls `route` with validation disabled.
- `ValidatorRejection` checks that a negative `add` on `TallyDefinition` in `pkg/sdk/src/stateful_tests.blood` leaves the balance, inbox, writes, timers and completions untouched. A rejection still sends protocol command 14. It schedules no workflow command.
- `DeferredAdmission` checks the adapter test "state adapters admit only deferred updates with a concurrent handler". A deferred answer requires both `.Concurrent` and a matching `WorkflowDefinition.deferred`. Both adapters support `later` and reject `unrecognized` in concurrent mode. `ResumeTally` models `WorkflowDefinition.resume` returning twice the input. Both adapters fold successful completions through `Workflow.timeline`.
- `TurnVisibility` checks the two accepted `reserve` requests in `pkg/sdk/examples/shop/workflows.blood`. `execute_definition` scans the inbox in order. `Context.run_handler` in `pkg/workflow/src/updates.blood` sets the turn to the inbox index plus one. `CounterDef.resume` calls `Counter.update_reserve`. `RunHandler` models the effective writes of one turn through `Stateful.modify`. `SavedState` selects writes by task and turn as in `pkg/workflow/src/snapshot.blood` (`Context.store_state`, `Workflow.saved_state`).
- `OrderedReplies` checks `Completion.index`, `visible_at` and value against timer delivery order, then inbox order within a task. `firedAt` ranks event 18 deliveries. A wait produces no reply. A negative reservation fails after acceptance and keeps its first write. `Balance` independently counts successful resumes. `NextTask` advances the prefix as in `pkg/workflow/src/turns.blood` (`reconstruct`).
- `CommittedProjection` checks the entire recorded task suffix and balance. `project_registered` in `snapshot.blood` uses `trim_pending_input` and `committed_prefix` in `pkg/sdk/src/replayer.blood`. `Stateful.restore` and `fold` use the timeline for concurrent state. `CounterDef.route` answers `count`.
- `PendingCancellation` covers workflow cancellation before the second firing. Event 20 selects cleanup in `workflow.blood` (`decide_task`). `Registered.run` in `pkg/sdk/src/registry.blood` skips the settled handler. `cancel_handler` in `pkg/workflow/src/handlers.blood` calls `Workflow.cancel` on the owned timer and appends one "handler canceled" completion. The earlier writes and settled reply survive. Counter uses `.Wait` on ordinary return.

Start at 5. For Tally, use both adapters and all three modes with one `add(-1)`, `add(4)`, `later(4)` or `unrecognized(4)`. Stop synchronous calls at admission. The model treats the two restoration strategies as equivalent for these inputs.

For Counter, use two amounts in {-1, 2, 15}. Each sleeps once. Timers fire together or in either order in tasks 2 and 3. Cancellation can replace the task 3 firing. A final standalone query can have a pending `add(2)`. Use task rank for `through` and turn 3 as the query bound. Assume valid JSON, successful task commits and fresh concurrent metadata. Exclude legacy markers, multi-wait reservations, custom validator logic, local activity renewal, deferred signals, simultaneous cancellation and firing, and other close policies.

### [StickyWorker](../../../formal/tla/StickyWorker.tla) and [bounds](../../../formal/tla/StickyWorker.cfg)

A worker must replay the right task prefix, publish only the current eligible result, and drain slots before closing local jobs. A late reply can otherwise revive stale state or shutdown can strand work.

- `Init` starts inside `pkg/sdk-core/src/worker/pool.blood` (`worker_session`) with two polls already authorized. `run` indexes the run IDs. `stage` tracks each slot through `pooled_workflow` in `pkg/sdk-core/src/worker/slots.blood`.
- `Rehydrated` covers `Checkout` and `ResumeTask`. In `slots.blood`, `checkout` calls `take_history`. `history` represents the claimed `ExecutionState` prefix, then the events reconstructed by `sticky_history` and `resume_task`. The miss path truncates loaded history before appending the task's own delta. Each event retains its run ID for comparison with `Cold(run[s])`, the full task with a distinguishable speculative last event.
- `BoundedCache` covers `HistoryCache.entries` and oldest-entry eviction in `save_history`. `PublishedSafely` checks that `SaveHistory` respects `active` and each slot's `ticket`. `writer` tags the saved state with its source ticket for observation, as in `pkg/sdk-core/tests/slots_tests.blood` (`CacheModel.check`). `LatestSaved` requires publication after a successful latest save for the same run. `ReleaseCheckout` represents the deferred `release_checkout`. Each mutex acquisition is separate.
- `RespondWorkflow` models `reply` at the return of `respond_workflow` in `pkg/sdk-core/src/worker/worker.blood`. `complete_workflow_task` must succeed with an open execution, unchanged token, and zero reset field 3. A close command, renewal, reset, or error skips publication. Checkout and save by other slots can intervene across the RPC.
- `Drained` covers `RequestShutdown`, `JoinSlot`, and `CloseJobs` in `pool.blood` (`worker_slot`, `run_pool`). `stop` represents cancellation. `joined` counts joined workflow slots in drain order. `jobsClosed` marks `jobs.close()`. A shutdown request alone does not finish an in-flight poll.

Use one normal and one sticky poll, one task per slot, one or two runs, one warm entry, capacity one, and an idle local worker. History ends at 6, the sticky prefix at 3, and a fetch at 7. Assume matching workflow names, valid contiguous input, sufficient byte budget, and eventual RPC returns. Consider response classes independently. Exclude byte pressure, standalone queries, activity slots, new polls, network retries, and liveness under a hung RPC.

## Diagnose and update

1. Run `git diff f25929b -- HANDLERS.md pkg/workflow/src pkg/common/src/timing.blood pkg/sdk/src pkg/sdk/examples/shop pkg/sdk-core/src pkg/sdk-core/tests`. Include staged and working changes. Compare changed guards, event fields, and suspension or lock boundaries with the actions above.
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

Repeat on fresh copies for other changes. Bypassing `TrimPendingInput` or returning only `<<7>>` must violate `CommittedProjection`. Removing the run ID comparison from `hit` must violate `Rehydrated`. Setting `owns == TRUE` in `SaveHistory` must violate `PublishedSafely`. Bypass the validator, drop either deferred guard, or leave a canceled timer pending to check the admission and cancellation rules.

For trace sensitivity, change an emitted tuple in a disposable runner copy before TLC reads it. Expect deadlock for a wrong inner label, stale ticket or incorrect resumed balance. Check `InitialObservation` for a bad start and `CompleteTrace` for a truncated resume. A parser failure never counts. Run the clean runner and Blood suite again. Move the sync commit and diff baseline only after reviewing all covered code at the new commit. Use `/maintain-formal-verification-skill` for changes that missed this review.
