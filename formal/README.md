# TLA+ models

Run [`just formal`](../justfile) at the repository root with `tlc` on your
`PATH`. If `blood` is also on your `PATH`, the recipe checks native Blood
traces against the [models](tla/).

## Replay

[`Replay.tla`](tla/Replay.tla) checks that replay consumes the recorded timers
and preserves scope tags on new timers and continue-as-new. The inner scope
can reuse the outer scope's ID. Histories contain up to two timers, each
lasting [one or two seconds](tla/Replay.cfg).

The chart omits scope IDs, group tags, and terminal self-loops.

```mermaid
---
title: "Replay of nested scopes with continue-as-new"
---
stateDiagram-v2
  state "Legend" as legend {
    lg0: Starting
    lg1: Replaying timers
    lg2: Continue-as-new
    lg3: Closing scopes
    lg4: Accepted
    lg5: Rejected
  }
  class lg0 blue
  class lg1 teal
  class lg2 orange
  class lg3 purple
  class lg4 tan
  class lg5 pink
  s0: Replay starts in the outer scope
  s1: First timer about to start
  s2: Continue-as-new reached at the first timer
  s3: Leaving the inner scope
  s4: Replay rejected as nondeterministic
  s5: Second timer about to start
  s6: Continue-as-new reached at the second timer
  s7: Leaving the outer scope
  s8: All scopes closed, checking the history is used up
  s9: Replay accepted, commands sent
  [*] --> s0
  s0 --> s1: the workflow enters the inner scope
  s1 --> s2: the timer starts and matches the history, and it is the continue-as-new point
  s1 --> s4: the timer does not match the recorded history
  s1 --> s3: the first timer starts and matches the history [continue-as-new comes at the second timer]
  s2 --> s3: continue-as-new records the scopes that are open
  s3 --> s5: the inner scope closes and tags its new timer commands [second timer next]
  s3 --> s7: the inner scope closes and tags its new timer commands [continue-as-new was at the first timer]
  s5 --> s6: the timer starts and matches the history, and it is the continue-as-new point
  s5 --> s4: the timer does not match the recorded history
  s6 --> s7: continue-as-new records the scopes that are open
  s7 --> s8: the outer scope closes and tags its new timer commands
  s8 --> s9: no recorded events remain, so the workflow task is completed
  s8 --> s4: recorded events remain unused, so replay fails
  class s0 blue
  class s1 teal
  class s2 orange
  class s3 purple
  class s4 pink
  class s5 teal
  class s6 orange
  class s7 purple
  class s8 purple
  class s9 tan
```

## StickyWorker

[`StickyWorker.tla`](tla/StickyWorker.tla) checks history reconstruction,
cache ownership, and shutdown with a [one-entry cache](tla/StickyWorker.cfg).
The normal slot handles run A. The sticky slot can handle run A or B.

The chart shows both slots on run A. It groups `closed`, `renewed`, and
`reset` replies under `failed` and omits cache contents and ownership tickets.

```mermaid
---
title: "Sticky cache checkout by two poll slots, with shutdown"
---
stateDiagram-v2
  direction LR
  state "Legend" as legend {
    lg0: Shutting down
    lg1: Serving tasks
  }
  class lg0 purple
  class lg1 blue
  state "At the same time" as all {
    state "Normal queue slot" as r0 {
      s0: polling
      s1: history checked out
      s2: history loaded
      s3: workflow failed, releasing without saving
      s4: workflow succeeded, saving history
      s5: finished
      s6: saved, releasing checkout
      [*] --> s0
      s0 --> s1: the slot takes the cached history, or finds no match
      s1 --> s2: the slot rebuilds the full history for the task
      s2 --> s3: the workflow task fails
      s2 --> s4: the workflow task succeeds
      s3 --> s5: the checkout is released
      s4 --> s6: the history is cached only if no newer checkout owns the run
      s6 --> s5: the checkout is released
    }
    --
    state "Sticky queue slot" as r1 {
      s7: polling
      s8: history checked out
      s9: history loaded
      s10: workflow failed, releasing without saving
      s11: workflow succeeded, saving history
      s12: finished
      s13: saved, releasing checkout
      [*] --> s7
      s7 --> s8: the slot takes the cached history, or finds no match
      s8 --> s9: the slot rebuilds the full history for the task
      s9 --> s10: the workflow task fails
      s9 --> s11: the workflow task succeeds
      s10 --> s12: the checkout is released
      s11 --> s13: the history is cached only if no newer checkout owns the run
      s13 --> s12: the checkout is released
    }
    --
    state "Shutdown" as r2 {
      s14: running
      s15: shutdown requested
      s16: normal slot joined
      s17: both slots joined
      s18: background jobs closed
      [*] --> s14
      s14 --> s15: shutdown is requested
      s15 --> s16: the finished slot is joined [when Normal queue slot is finished]
      s16 --> s17: the finished slot is joined [when Sticky queue slot is finished]
      s17 --> s18: background jobs are closed
    }
  }
  class s14 blue
  class s15 purple
  class s16 purple
  class s17 purple
  class s18 purple
```

## Handlers

[`Handlers.tla`](tla/Handlers.tla) checks admission, visible writes, reply
order, committed queries, and cancellation across workflow tasks.
Each case uses two reservations or one tally request.

- Each reservation uses a [configured amount](tla/Handlers.cfg) of `2` or `15`, or `-1` for failure.
  The pairs `<<2,2>>`, `<<2,3>>`, and `<<3,2>>` identify the task when each timer fires.
- The tally requests are `add(-1)`, `add(4)`, `later(4)`, and `unrecognized(4)`.

Each reservation step shows both handlers in inbox order. The chart omits
amounts, balances, replies, adapter mode, and terminal self-loops.

```mermaid
---
title: "Update admission and reservation handlers across workflow tasks"
---
stateDiagram-v2
  state "Legend" as legend {
    lg0: Admission
    lg1: Rejected
    lg2: Tally updates
    lg3: Running handlers
    lg4: Query
    lg5: Canceled
  }
  class lg0 blue
  class lg1 pink
  class lg2 teal
  class lg3 orange
  class lg4 purple
  class lg5 yellow
  s0: Update request waiting for admission
  s1: Update rejected, no side effects
  s2: Add applied synchronously
  s3: Deferred update accepted, waiting to resume
  s4: First reservation accepted, second still pending
  s5: Deferred update resumed and completed
  s6: Task 1: running the reservation handlers
  s7: Task 1: handler results recorded
  s8: Task 1: committed state queried
  s9: Task 2: running the reservation handlers
  s10: Task 2: handler results recorded
  s11: Task 2: committed state queried
  s12: Task 3: running the reservation handlers
  s13: Workflow canceled, unfinished reservation canceled
  s14: Task 3: handler results recorded
  s15: Task 3: committed state queried
  [*] --> s0
  s0 --> s1: the request is rejected [negative add, unknown update, or deferred update outside concurrent mode]
  s0 --> s2: a valid add is accepted and applied
  s0 --> s3: a deferred update is accepted [concurrent mode]
  s0 --> s4: the first reservation is accepted
  s3 --> s5: the deferred update resumes and completes
  s4 --> s6: the second reservation is accepted
  s6 --> s7: both reservation handlers run in inbox order
  s7 --> s8: a query reads the committed state
  s8 --> s9: the next workflow task starts
  s9 --> s10: both reservation handlers run in inbox order
  s10 --> s11: a query reads the committed state
  s11 --> s12: the next workflow task starts
  s11 --> s13: the workflow is canceled, so the unfinished reservation is canceled
  s12 --> s14: both reservation handlers run in inbox order
  s14 --> s15: a query reads the committed state
  class s0 blue
  class s1 pink
  class s2 teal
  class s3 teal
  class s4 blue
  class s5 teal
  class s6 orange
  class s7 orange
  class s8 purple
  class s9 orange
  class s10 orange
  class s11 purple
  class s12 orange
  class s13 yellow
  class s14 orange
  class s15 purple
```
