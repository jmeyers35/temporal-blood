---
name: formal-verify-temporal-blood
description: "Use TLC to check temporal-blood changes to workflow replay, event groups, suspending handlers, committed queries, sticky history, task completion, or worker shutdown. Review counterexamples and keep the bounded models in sync."
---

# Check temporal-blood state machines

## Run the checks

From the repository root, run all three commands. TLC explores every reachable ordering in the finite models. Blood exercises the actual implementation, including encoding and error paths that the models omit.

```bash
etc/verify-formal
pkg/sdk-core/tests/integ_tests/properties.sh
blood test pkg/sdk-core/tests/event_groups_tests.blood --engine native
```

Use Java 21 and a `tlc` command that runs `tlc2.TLC`. The tested TLA+ tools jar reports TLC `2026.12.24.201134` at `cc8aa01`. Its SHA-256 is `9b36e67cd0e1200c7c9cb7cb33ee3b23ace9df55d15e90a9a939f04a5a771ea1`. With the local wrapper, set `TLA2TOOLS_JAR` to select that jar. Use Blood 0.0.19 and native Clang for the nine native test files, VM fuzz cases, and saved witness.

[The runner](../../../etc/verify-formal) copies the specs and configs to a fresh directory under `/tmp`. It uses one worker, seed 1, fingerprint polynomial 0, and default deadlock checking. It stops on the first failure. Require three completed searches with no error and empty queues. Only intentional terminal states have a `Done` self-loop.

Read every TLC result with pstack's `/statechart`. Use its pinned toolchain for charts. The local TLC jar has a different XML format. Follow the shortest failing path or inspect the passing chart. Large graphs can produce a report without a diagram. Keep the report and TLC output outside the checkout.

## Coverage at f52fa17

Sync commit for all three models is `f52fa17`. Paths below start at the repository root. `pc` names control locations in the cited functions. One-based TLA+ positions correspond to zero-based Blood indices. History IDs and task boundaries preserve order. These are handwritten safety models. A passing run cannot detect source drift on its own.

### [Replay](../../../formal/tla/Replay.tla) and [bounds](../../../formal/tla/Replay.cfg)

Replay must consume exactly the matching history prefix and preserve the groups active at each command. Drift can repeat work or attach the wrong label to a continued run.

- `Init` projects `Workflow.records` after `pkg/workflow/src/workflow.blood` (`append_events`) and `pkg/sdk-core/src/worker/workflow/runtime_replay.blood` (`apply_event` event 17, `remember`). Each `Record` keeps the numeric timer ID and seconds.
- `ExactReplay` covers `StartOperation` and `DecideTask`. `pkg/common/src/timing.blood` (`schedule_timer`) builds the next command. `start_operation` in `workflow.blood` checks `matches_command` and `same_duration` in `runtime_replay.blood` at `cursor`. Only fresh timers append command slots. `decide_task` rejects leftover records before sending.
- `ScopedTimers` covers `EnterInner` and `LeaveGroup` in `pkg/workflow/src/event_groups.blood` (`Context.with_event_group`, `group_markers`). `groups` represents `Context.event_groups`. `commandGroups` represents `Workflow.command_groups` by fresh command index. Defers fill empty slots and restore the outer scope. `pkg/sdk-core/src/worker/worker.blood` (`respond_workflow`) appends these bytes.
- `GroupedContinue` covers `ContinueAsNew`. `pkg/workflow/src/commands.blood` (`Workflow.continue_as_new`) puts command 10 in `Suspended.pending`. `pkg/workflow/src/author.blood` (`Context.continue_as_new`, `block`) attaches field 302 before unwind. `pending` tracks those markers separately. `innerId` and `closeAt` select nesting and the call site, as in `pkg/sdk-core/tests/event_groups_tests.blood` (`GroupedContinue`, `check_continue_group`).

Bound the history to zero through two timer starts with IDs and seconds in {1, 2}. The workflow schedules a one-second inner timer and optionally a two-second outer timer before continuing. Use two valid groups with repeated or distinct IDs. Assume main workflow ownership and no unfinished handlers. Exclude cancellation, legacy IDs, non-timer matches, full wire encoding, and server acceptance of the continuation.

### [Handlers](../../../formal/tla/Handlers.tla) and [bounds](../../../formal/tla/Handlers.cfg)

A handler can see earlier writes and suspend. A failed accepted update keeps its earlier writes. Misordering can change balances, swap replies, or expose an undelivered signal to a query. See [HANDLERS.md](../../../HANDLERS.md).

- `Init` starts after `pkg/workflow/src/messages.blood` (`handle_updates`) accepts two `reserve` messages. `amount` indexes `Workflow.inbox`. `firedAt` assigns timer completions to activations, corresponding to `apply_event` event 18 in `runtime_replay.blood`. `task` ranks `Workflow.tasks`. `NextTask` advances the committed prefix as in `pkg/workflow/src/turns.blood` (`reconstruct`).
- `TurnVisibility` checks `SavedState` for past and current turns. `RunHandler` models the observable writes of one uninterrupted turn in `pkg/sdk/examples/shop/registry.blood` (`Workflows.execute`, `resume_handler`, `Counter.modify`) and `pkg/sdk/examples/shop/workflows.blood` (`Counter.update_reserve`). `pkg/workflow/src/updates.blood` (`Context.run_handler`) sets `turn` to inbox index plus one. `pkg/workflow/src/snapshot.blood` (`Context.store_state`, `Workflow.saved_state`) stores and selects `WorkflowSnapshot` entries in `writes` by task and turn.
- `OrderedReplies` checks `completions` against timer delivery order, then inbox order within a task. `Context.run_handler` and `record_settlement` in `updates.blood` produce `Completion.index`, `visible_at`, and the value or application error. A wait produces no reply. `Balance` independently counts successful resumes.
- `CommittedProjection` checks that `query.view` equals the full `Recorded` prefix and `query.balance` matches `Balance`. `project_registered` in `snapshot.blood` calls `trim_pending_input` and `committed_prefix` in `pkg/sdk/src/replayer.blood`. `TrimPendingInput` keeps task completion and its command events. `Workflows.dispatch`, `Counter.restore`, and `Counter.route` in the shop registry answer `count` through `Workflow.timeline` in `updates.blood`.

Start at 5. Each amount is -1, 2, or 15. Both handlers sleep once. They resume together or in either order in tasks 2 and 3. The final standalone query can have a pending `add(2)`. Model the effective writes rebuilt on replay, with `through` as task rank and `turn = 3` as the query's upper bound. Assume valid JSON, successful task commits, and fresh concurrent metadata. Exclude legacy markers, validators, multi-wait reservations, cancellations, and deferred signal settlements.

### [StickyWorker](../../../formal/tla/StickyWorker.tla) and [bounds](../../../formal/tla/StickyWorker.cfg)

A worker must replay the right task prefix, publish only the current eligible result, and drain slots before closing local jobs. A late reply can otherwise revive stale state or shutdown can strand work.

- `Init` starts inside `pkg/sdk-core/src/worker/pool.blood` (`worker_session`) with two polls already authorized. `run` indexes the run IDs. `stage` tracks each slot through `pooled_workflow` in `pkg/sdk-core/src/worker/slots.blood`.
- `Rehydrated` covers `Checkout` and `ResumeTask`. In `slots.blood`, `checkout` calls `take_history`. `history` represents the claimed `ExecutionState` prefix, then the events reconstructed by `sticky_history` and `resume_task`. The miss path truncates loaded history before appending the task's own delta. Each event retains its run ID for comparison with `Cold(run[s])`, the full task with a distinguishable speculative last event.
- `BoundedCache` covers `HistoryCache.entries` and oldest-entry eviction in `save_history`. `PublishedSafely` checks that `SaveHistory` respects `active` and each slot's `ticket`. `writer` tags the saved state with its source ticket for observation, as in `pkg/sdk-core/tests/slots_tests.blood` (`CacheModel.check`). `LatestSaved` requires publication after a successful latest save for the same run. `ReleaseCheckout` represents the deferred `release_checkout`. Each mutex acquisition is separate.
- `RespondWorkflow` models `reply` at the return of `respond_workflow` in `pkg/sdk-core/src/worker/worker.blood`. `complete_workflow_task` must succeed with an open execution, unchanged token, and zero reset field 3. A close command, renewal, reset, or error skips publication. Checkout and save by other slots can intervene across the RPC.
- `Drained` covers `RequestShutdown`, `JoinSlot`, and `CloseJobs` in `pool.blood` (`worker_slot`, `run_pool`). `stop` represents cancellation. `joined` counts joined workflow slots in drain order. `jobsClosed` marks `jobs.close()`. A shutdown request alone does not finish an in-flight poll.

Use one normal and one sticky poll, one task per slot, one or two runs, one warm entry, capacity one, and an idle local worker. History ends at 6, the sticky prefix at 3, and a fetch at 7. Assume matching workflow names, valid contiguous input, sufficient byte budget, and eventual RPC returns. Consider response classes independently. Exclude byte pressure, empty queries, activity slots, new polls, network retries, and liveness under a hung RPC.

## Diagnose and update

1. Run `git diff f52fa17 -- HANDLERS.md pkg/workflow/src pkg/common/src/timing.blood pkg/sdk/src pkg/sdk/examples/shop pkg/sdk-core/src pkg/sdk-core/tests`. Include staged and working changes. Compare changed guards, event fields, and suspension or lock boundaries with the actions above.
2. Save the failing trace. Translate each step to a call and input. Check reachability against the real task metadata, server contract, and lock order. Reproduce with the closest Blood fixture in `pkg/sdk-core/tests/`, especially `event_groups_tests.blood`, `handlers_tests.blood`, `updates_tests.blood`, `close_tests.blood`, and `slots_tests.blood`. Use the live journey for server-dependent behavior.
3. If reachable, report the sequence, user impact, and first conflicting code decision. Preserve the failing invariant and leave product code alone. For an impossible transition, document the missing guard or ordering evidence, correct the model, and rerun. A missing local reproduction alone does not resolve a finding.
4. For an intended behavior change, update the model, config, coverage, and Blood tests together. Check sensitivity on disposable copies. Never edit the checkout for this test.

```bash
(
    set -e
    scratch=$(mktemp -d)
    trap 'rm -rf -- "$scratch"' EXIT
    mkdir -p "$scratch"/{formal,etc}
    cp -R formal/tla "$scratch/formal/"
    cp etc/verify-formal "$scratch/etc/"
    cd "$scratch"
    sed -i "s/pending' = groups/pending' = <<>>/" formal/tla/Replay.tla
    if etc/verify-formal >trace 2>&1; then exit 1; fi
    grep 'Invariant GroupedContinue is violated' trace
    grep '^State ' trace
)
```

Repeat on fresh copies for other changes. Bypassing `TrimPendingInput` or returning only `<<7>>` must violate `CommittedProjection`. Removing the run ID comparison from `hit` must violate `Rehydrated`. Setting `owns == TRUE` in `SaveHistory` must violate `PublishedSafely`. A parser failure never counts. Run the clean runner and Blood suite again. Move the sync commit and diff baseline only after reviewing all covered code at the new commit. Use `/maintain-formal-verification-skill` for changes that missed this review.
