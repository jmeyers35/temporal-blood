# Local activities

Use a local activity for a short operation that needs worker access to a clock, file, or network. Keep the workflow handler pure. The workflow worker calls the local handler and sends a `core_local_activity` marker to Temporal. A new workflow task resumes the workflow from the marker.

```blood
let price = wf.local_activity<str, str>("price", item, temporal.LocalActivityOptions {
    retry_policy: temporal.RetryPolicy { maximum_attempts: 2 }
})?
```

For a batch, call `start_local_activity<I, O>` and use `wait`, `race`, or `cancel` on each handle. The worker runs a batch in submission order. Cancellation before dispatch skips the callback.

## Register a handler

- `Client.work_with_local<T, H, U>(queue, handler, local)` answers one workflow task.
- `Client.work_with_local_activities<T, H, M, U>(queue, handler, messages, local)` also handles messages.
- `WorkerOptions.run_with_local_activities<T, H, M, U, V>(stop, handler, messages, activity, local, observe)` runs a worker pool. Here `U` is the remote result type and `V` is the local result type.

Read `task.name`, `task.id`, `task.attempt`, `task.workflow`, and `task.input<I>()` in the callback. Return `.Complete(value)`, `.Failed(ActivityFailure { ... })`, or `.Unregistered`. An unregistered handler fails the workflow task. A recorded application failure reaches the workflow as `Failure`.

## Execution limits

Keep each batch and its retries within the workflow task timeout. Local callbacks run synchronously in the workflow slot. Timeouts reject late results after the callback returns. The worker cannot interrupt a running callback, extend the workflow task, or move long retry delays to a durable timer.

`LocalActivityOptions` defaults to one attempt and a 100-second schedule-to-close limit. Set `schedule_to_start_ms` to limit queue time and `start_to_close_ms` to limit each attempt. Set `retry_policy` to enable more attempts. Backoff uses the policy intervals or the failure's `next_retry_delay_ms`.

Make effects idempotent. A worker crash before Temporal accepts the marker can repeat an effect. Replay uses the recorded result or failure. It checks the activity type, ID, and sequence. Set `include_arguments_in_marker` to record and compare the input too. Anyone with access to history can then read those arguments.

## Verify restart behavior

Run `scripts/verify-local 7233` against a local Temporal server. The [example](examples/localdemo/main.blood) uses separate processes for the initial retry, the next activity, and the final replay. The last process has no local handler. The script checks both markers and verifies that Temporal scheduled no remote activity.
