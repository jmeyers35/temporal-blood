# SDK reference

The [temporal package](sdk) implements a subset of the [Temporal WorkflowService protocol](https://github.com/temporalio/api/tree/master/temporal/api). The [example package](example/package.blood) shows how to depend on it in a Blood workspace. Keep the [workspace grants](workspace.blood) and [dependency lock](package.lock) with the workspace.

For new workflows, start with the [authoring guide](AUTHORING.md). This page describes the lower-level interfaces. [Runtime](runtime.md), [activities](activity.md), [local activities](local.md), [worker pools](worker.md), [schedules](schedule.md), [Nexus](nexus.md) and the [client reference](client.md) document their respective options.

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

The client propagates `grpc.Status`. Failed, canceled, timed-out and terminated workflows return `FailedPrecondition`, `Cancelled`, `DeadlineExceeded` and `Aborted`, respectively. `result` follows successors. `result_once` stays on the requested run and reports `OutOfRange` with the successor ID after continue-as-new.

`Client.connect(ConnectionOptions)` supports DNS, metadata, timeouts, system TLS roots and custom PEM roots. Authorization requires TLS. Set `allow_private_ips` for a private endpoint. The Blood 0.0.19 [toolchain](https://github.com/anomalyco/blood/tree/v0.0.19) is pre-alpha. Its TLS implementation is unaudited. Use local development services for testing.

## Workflow tasks

Implement [`temporal.WorkflowHandler<T>`](example/main.blood). Its `run` method receives a mutable `Workflow` and returns a JSON-encodable value. Dispatch on `wf.name`. Each `c.work_once<T, Handler>(queue, handler)?` polls one task and sends the resulting command batch. It returns false on an empty poll.

| Workflow call | On replay |
| --- | --- |
| `wf.input<T>()?` | Decode the original input. |
| `wf.activity<I, O>(name, input, timeout_seconds)?` | Check the recorded activity ID, name, task queue, encoded input and start-to-close timeout. Return its recorded result or raise `temporal.Failure`. |
| `wf.sleep(seconds)?` | Check the timer ID and duration. Resume after the timer fires. |
| `wf.signal<T>(name)?` | Consume the next signal with that name in history order. Suspend if none exists. |

Propagate `temporal.Suspended` with `?`. It tells the worker to schedule a command or wait. Returning a value completes the workflow. An uncaught `temporal.Failure` fails it. A replay mismatch fails the task so compatible code can retry. A cancellation request closes the workflow on its next task without running cleanup logic.

## Activity tasks

`c.poll_activity(queue)?` returns `Option<temporal.Activity>`. Read `name`, `id`, `run`, `attempt` and `input<T>()`. Finish with `c.complete_activity(move task, value)?` or `c.fail_activity(move task, message)?`. Explicit activity failures are non-retryable. Temporal can retry timed-out attempts. Use the run ID and activity ID to deduplicate external effects.

## Replay and versioning

`c.history(run)?` fetches all event pages. `temporal.replay_history<T, Handler>(events, handler)?` runs without a server. It checks supported commands, outstanding cancellation requests and the final decision. `temporal.register(Workflows {}).replay(events)?` does the same for generated handlers.

Each task rebuilds a full execution in memory. Keep histories manageable with continue-as-new. The workflow context exposes history-backed time, a deterministic random stream, metadata and `patched` / `deprecate_patch`. Keep the old branch while replaying runs without the marker. See the [audit example](examples/audit/main.blood) and [coverage limits](PARITY.md).

Use dedicated queues for supported workflows. A worker cannot dispatch an arbitrary workflow implementation or recover an incompatible history automatically.
