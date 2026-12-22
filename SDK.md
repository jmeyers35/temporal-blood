# SDK reference

The [temporal package](sdk) implements a subset of the [Temporal WorkflowService protocol](https://github.com/temporalio/api/tree/master/temporal/api). The [example package](example/package.blood) shows how to depend on it in a Blood workspace. Keep the [workspace grants](workspace.blood) and [dependency lock](package.lock) with the workspace.

## Client

`temporal.Client.connect_local(port, namespace, identity)` opens a plaintext connection to 127.0.0.1. Use `defer { c.close() }` after connecting. Each RPC has a 75-second deadline. A result wait can span multiple RPCs. Each client processes one call at a time.

| Operation | Contract |
| --- | --- |
| `c.start(options, input)?` | `temporal.Start` takes a workflow ID, workflow type, task queue and request ID. The returned `temporal.Run` identifies one execution by workflow ID and run ID. |
| `c.signal(run, name, input, request_id)?` | Send one named signal to that execution. |
| `c.cancel(run, request_id)?` | Request cancellation. A worker must still process the request. |
| `c.result<T>(run)?` | Wait for the execution to close and decode the result as `T`. |

Reuse a request ID only when retrying the same logical operation. The demo sends one review per run. Use distinct IDs for distinct signals.

A value must implement `std.Json`. Use `@derive(std.Json)` for a record. Each argument or result occupies one inline `json/plain` payload. Multiple arguments, external payloads, custom codecs and binary data are unsupported.

The client propagates `grpc.Status`. Failed, canceled, timed-out and terminated workflows return `FailedPrecondition`, `Cancelled`, `DeadlineExceeded` and `Aborted`, respectively. A continued run returns `OutOfRange` with its successor ID in the message. The client stays on the requested run.

## Workflow tasks

Implement [`temporal.WorkflowHandler<T>`](example/main.blood). Its `run` method receives a mutable `Workflow` and returns a JSON-encodable value. Dispatch on `wf.name`. Each `c.work_once<T, Handler>(queue, handler)?` polls one task and sends the resulting command. It returns false on an empty poll.

| Workflow call | On replay |
| --- | --- |
| `wf.input<T>()?` | Decode the original input. |
| `wf.activity<I, O>(name, input, timeout_seconds)?` | Check the recorded activity ID, name, task queue, encoded input and start-to-close timeout. Return its recorded result or raise `temporal.Failure`. |
| `wf.sleep(seconds)?` | Check the timer ID and duration. Resume after the timer fires. |
| `wf.signal<T>(name)?` | Consume the next signal with that name in history order. Suspend if none exists. |

Propagate `temporal.Suspended` with `?`. It tells the worker to schedule a command or wait. Returning a value completes the workflow. An uncaught `temporal.Failure` fails it. A replay mismatch fails the task so compatible code can retry. A cancellation request closes the workflow on its next task without running cleanup logic.

## Activity tasks

`c.poll_activity(queue)?` returns `Option<temporal.Activity>`. Read `name`, `id`, `run`, `attempt` and `input<T>()`. Finish with `c.complete_activity(move task, value)?` or `c.fail_activity(move task, message)?`. Explicit activity failures are non-retryable. Temporal can retry timed-out attempts. Use the run ID and activity ID to deduplicate external effects.

## Current limits

- Each workflow task loads its full history into memory. Use short histories and one outstanding activity or timer at a time.
- Replay checks sequential commands produced by this SDK. It does not validate arbitrary workflow histories or guarantee determinism.
- There is no TLS, authentication, connection recovery, background worker pool, heartbeating, query handling, update handling, child workflow support or worker versioning.
- Use dedicated queues for supported workflows. Unknown task types and unsupported protocol messages can leave a run waiting for another worker.
