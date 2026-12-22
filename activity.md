# Activity reference

The [activity example](examples/activities/main.blood) retries a workflow activity, recovers its checkpoint, and completes it from a second client. It also checks standalone activity results, interceptors, cancellation details, permanent failures, termination, and paginated visibility.

`scripts/verify-activity PORT` runs the example in the local server's `default` namespace. Temporal CLI 1.6.0 with Server 1.30.0 needs these development server options for standalone activities.

```sh
temporal server start-dev --headless --port 19333 \
	--dynamic-config-value history.enableChasm=true \
	--dynamic-config-value activity.enableStandalone=true
```

## Worker tasks

`Client.poll_activity(queue)` returns `.None` on an empty long poll. An `Activity` carries its ID, name, attempt, namespace, task queue, headers, priority, retry policy, and timing information. The `run` and `workflow_type` fields identify the scheduling workflow. Their strings are empty for standalone activities. Server 1.30.0 can omit `activity_run_id` on a standalone poll. Keep the handle returned by `start_activity` to identify that run.

`input<T>()` decodes the JSON argument. `heartbeat_details<T>()` returns the previous checkpoint if Temporal supplied one. The `input_payloads` and `heartbeat_payloads` fields contain serialized Temporal `Payloads`. Named headers use `PayloadFields`.

Timestamps use Unix milliseconds. A zero time or timeout means the server supplied no positive value. `deadline_ms()` takes the earlier of the schedule-to-close and start-to-close deadlines when both apply. Retry policy intervals use whole seconds.

`Client.record_heartbeat(task, details)` sends the checkpoint immediately. Its response has `cancel_requested`, `paused`, and `reset` flags. `should_stop()` tests whether any flag is set. Check the response during long-running work. The SDK does not schedule background heartbeats.

## Finishing a task

`Client.execute_activity<T>(move task)` takes a closure that receives a mutable client and a borrowed task. Return an `ActivityOutcome<T>` to choose how Temporal should handle the attempt.

| Outcome | Effect |
| --- | --- |
| `.Complete(value)` | Encodes one JSON result and closes the attempt. |
| `.Failed(error)` | Reports an `ActivityFailure`. The server applies the retry policy unless the error is nonretryable. |
| `.Canceled(details)` | Acknowledges cancellation. Use `temporal.payloads(value)` for details or `[]` to omit them. |
| `.Async` | Leaves the task open for completion by another client. |

A closure error propagated with `?` returns to the caller without reporting an outcome. Use `.Failed` for an application error. `ActivityFailure` accepts a message, an error type, a nonretryable flag, a next retry delay in milliseconds, and serialized `Payloads` for `details` and `last_heartbeat_details`.

`execute_intercepted_activity<T, I>` also accepts an `ActivityInterceptor<T>`. Its `before` method can edit the input or headers. Returning an outcome skips the handler. The `after` method can replace the outcome before the SDK sends it. Both hooks are synchronous.

For manual dispatch, `finish_activity`, `complete_activity`, `fail_activity_with`, and `report_activity_cancellation` consume the task. The original `fail_activity(move task, message)` always reports a nonretryable error.

## Asynchronous completion

Capture `task.async_handle()` before returning `.Async`. The task token identifies one attempt. A client in the same namespace can also use `AsyncActivityHandle.Workflow { run, activity_id }` or `AsyncActivityHandle.Standalone(handle)`. An empty run ID selects the latest run on each call.

`heartbeat_async_activity`, `complete_async_activity`, `fail_async_activity`, and `cancel_async_activity` accept these handles. The last method acknowledges a cancellation. To request cancellation of a standalone activity, call `cancel_activity`.

## Standalone activities

`Client.start_activity(options, input)` returns an `ActivityHandle` with the activity ID and run ID. `StandaloneActivityOptions` requires an ID, name, task queue, request ID, and a positive `start_to_close_ms` or `schedule_to_close_ms`. Reuse the request ID for retries of the same start. Options include schedule-to-start and heartbeat timeouts, start delay, retry policy, priority, ID conflict and reuse policies, headers, search attributes, summary, and static details.

| Client method | Result |
| --- | --- |
| `activity_result<T>(handle)` | Waits for `.Completed(value)`, `.Failed`, `.Canceled(details)`, `.Terminated`, or `.TimedOut(last_heartbeat_details)`. A failure preserves the application error fields, raw Temporal failure, and retry state. |
| `describe_activity(handle, options)` | Returns execution metadata. Set `include_input`, `include_heartbeat_details`, `include_outcome`, or `include_last_failure` in `ActivityDescribeOptions` to request those fields. |
| `cancel_activity(handle, reason, request_id)` | Requests cooperative cancellation. |
| `terminate_activity(handle, reason, request_id)` | Stops the execution without waiting for the worker. |
| `list_activities(query, page_size, token)` | Returns one page. Start with `b""` and pass the returned token until it is empty. |
| `count_activities(query)` | Returns the count and any aggregation groups. Each group value is a serialized `Payload`. |

Visibility can lag execution. The example queries a unique activity type. On Server 1.30.0 the local task queue filter returned no matches even though the unfiltered list included the queue.
