# Schedule client reference

The [schedule example](examples/schedules/main.blood) creates a paused report schedule, lists it, changes its rules, and tests both pause states. It triggers one report and backfills yesterday's report. A Blood worker completes both workflows before the example deletes the schedule.

Run `scripts/verify-schedule 7233` against a local Temporal server in the `default` namespace. Change the port if needed.

## Create a schedule

`Client.create_schedule(id, options)` returns a `ScheduleHandle`. For an existing schedule, use `Client.get_schedule_handle(id)`. This creates a handle without calling Temporal. Use a client in the same namespace for subsequent calls.

`CreateScheduleOptions` requires an `action` and a `spec`. It accepts `paused`, `note`, `overlap_policy`, `trigger_immediately`, `memo`, and `search_attributes`. The immediate trigger uses `.AllowAll`.

`ScheduleAction.start_workflow(workflow_type, input, task_queue, workflow_id)` encodes one JSON argument. For no input, construct a `ScheduleAction` with just the three string fields. The `raw_args` field holds a serialized Temporal `Payloads` message. The `args<T>()` method decodes one JSON argument and returns `.None` for absent input.

## Choose matching times

`ScheduleSpec.from_interval(seconds)` and `ScheduleSpec.from_calendar(calendar)` create single-rule specs. A `ScheduleSpec` can also combine multiple rules. Temporal takes the union of matching times, then applies the exclusions.

| Field | Meaning |
| --- | --- |
| `intervals` | Each `ScheduleIntervalSpec` repeats every `every_seconds` from the Unix epoch, shifted by `offset_seconds`. The offset defaults to zero. |
| `calendars`, `exclude_calendars` | Each `ScheduleCalendarSpec` accepts string expressions for `second`, `minute`, `hour`, `day_of_month`, `month`, `year`, and `day_of_week`, plus a comment. Empty time fields default to midnight. Empty date fields match every date. |
| `cron_strings` | Temporal cron expressions such as `0 9 * * MON-FRI`. |
| `timezone_name` | An IANA time zone. The server defaults to UTC. |
| `start_time`, `end_time` | Optional inclusive bounds. Each `ExecutionTime` holds Unix seconds and nanoseconds. |
| `jitter_seconds` | Maximum random delay for a matching time. |

## Inspect and change a schedule

`describe_schedule(handle)` returns the action, pause state, note, counters, recent actions, running workflows, future times, creation and update times, memo, search attributes, conflict token, and raw response. Recent actions include a `Run` for `Client.result<T>`.

`list_schedules_page(query, page_size, token)` returns summaries and a next-page token. Pass `b""` on the first call. Stop when the token is empty. `list_schedules(query, page_size)` collects all pages. Visibility can lag changes.

`update_schedule(handle, changes)` reads the current description before applying a `ScheduleUpdate`. If you already have a description, use `send_schedule_update(description, changes)`. Both calls send its conflict token. After a conflict, read the latest description before deciding which changes still apply.

A `ScheduleUpdate` replaces only the fields you set. You can replace the spec or action, change the note or pause state, and set `overlap_policy`, `catchup_window_seconds`, `pause_on_failure`, or `keep_original_workflow_id`. Use `limit: .Remaining(n)` to cap future actions and `limit: .Unlimited` to remove the cap. Unchanged actions and server-compiled calendars retain their original bytes.

| Method | Effect |
| --- | --- |
| `pause_schedule(handle, note)`, `unpause_schedule(handle, note)` | Set the pause state. An empty note uses a Blood SDK default. |
| `trigger_schedule(handle, policy)` | Request one immediate action, even while paused. |
| `backfill_schedule(handle, ranges)` | Request past matches for each `ScheduleBackfill`. The start is exclusive and the end is inclusive. Each range accepts its own overlap policy. |
| `delete_schedule(handle)` | Remove the schedule. Workflows it already started can continue. |

Overlap policies are `.Unspecified`, `.Skip`, `.BufferOne`, `.BufferAll`, `.CancelOther`, `.TerminateOther`, and `.AllowAll`.

## Differences from Rust 1.4.0

Blood uses whole-second durations, explicit pages or a collected list, and a `ScheduleUpdate` value in place of a callback. The schedule client uses `grpc.Status` for failures. It has no per-call RPC options or deferred argument conversion. Each create, update, or patch call generates a fresh request ID.
