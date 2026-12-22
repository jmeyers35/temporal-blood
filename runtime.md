# Workflow operations

`Workflow.start_activity<I, O>` and `Workflow.start_child<I, O>` schedule work and return a `Handle<O>`. `Workflow.timer(seconds)` returns a `Handle<bool>`. The worker submits all new commands together when the workflow suspends or returns.

```blood
let options = temporal.ActivityOptions { start_to_close_seconds: 15 }
let a = wf.start_activity<str, str>("Lookup", "tea", options)?
let b = wf.start_activity<str, str>("Lookup", "coffee", options)?
let tea = wf.wait(a)?
let coffee = wf.wait(b)?
```

## Waiting and cancellation

- `wf.wait(handle)?` decodes the result, raises `temporal.Failure` on failure, or suspends while the operation is pending. A fired timer returns `true`.
- `wf.race(a, b)?` returns `.First` or `.Second` according to the first completion in history. Failures and cancellations also count. Wait on the winning handle to read the outcome. The other operation stays active.
- `wf.cancel(handle)?` cancels a timer immediately. For an activity or child, it requests cancellation. Wait for the result to observe whether the operation completed before cancellation. Repeated requests have no effect.
- Canceling an operation in the task that scheduled it replaces the start with a `blood-canceled-before-start` marker. The marker records the original command for replay. A wait on that handle fails.
- `wf.sleep(seconds)?` and `wf.activity<I, O>(name, input, timeout_seconds)?` schedule one operation and wait for it.

Use each handle within the workflow invocation that created it. Replay calls the handler again with the full history. It assigns default IDs by start order and matches each completion to its scheduled or initiated event ID. Keep the start order, inputs, and explicit options deterministic. Server defaults can fill omitted timeouts and retry fields.

## Activity options

Supply a positive `start_to_close_seconds` or `schedule_to_close_seconds`. The former limits one attempt. The latter limits the whole activity, including retries. Use `schedule_to_start_seconds` to limit time in the queue and `heartbeat_seconds` to bound the interval between heartbeats. An empty `task_queue` uses the workflow queue. An empty `activity_id` uses the stable ID `activity-N`, where N is the zero-based operation index.

Set `retry_policy` to `.Some(temporal.RetryPolicy { maximum_attempts: 3 })` to allow three attempts including the initial one. The policy also accepts `initial_interval_seconds`, `backoff_coefficient`, `maximum_interval_seconds`, and `non_retryable_error_types`. Zero attempts means unlimited attempts within the overall timeout. Temporal applies its own activity defaults when the policy is absent.

## Child and external workflows

`wf.start_child<I, O>(name, input, options)?` requires a `ChildWorkflowOptions.workflow_id`. The options accept a task queue, execution, run and task timeouts in seconds, a retry policy, a cron schedule, and a parent close policy. The policy defaults to `.Terminate`. Other choices are `.Abandon` and `.RequestCancel`.

`wf.child_run(child)?` waits for the child's run ID. Pass the resulting `Run` to `wf.signal_external(target, name, input)?` or `wf.cancel_external(target, reason)?`. Both return a `Handle<bool>` that resolves when Temporal acknowledges delivery. An empty target run ID selects the current run of the named workflow in the same namespace. Once sent, external requests cannot be withdrawn.

## Continuing as new

`wf.continue_as_new(input, temporal.ContinueAsNewOptions {})?` ends the current run and starts a fresh history with the supplied input. Options can override the workflow type, queue, run timeout, task timeout, backoff, and retry policy. Propagate `Suspended` to the worker. Wait for any child whose result you need before continuing.

## Example

[The batch workflow](examples/runtime/main.blood) starts two activities, cancels its deadline, signals a child, and continues as a new workflow type. Run `scripts/verify-runtime 7233` against a local Temporal development server on port 7233. The script checks the final result and the first run's event history.
