# Nexus operations

Run `scripts/verify-nexus 7233` against a local Temporal development server on port 7233.
The script creates a temporary endpoint in the default namespace, runs the [shop workers](examples/nexus/main.blood), checks the workflow result and history, and deletes the endpoint.

## Call an operation

`Workflow.start_nexus<I, O>` takes the operation name, input, and `NexusOptions`. The endpoint and service are required. Each input and output uses one JSON payload.

```blood
let options = temporal.NexusOptions {
    endpoint: "shop"
    service: "Shop"
    schedule_to_close_seconds: 30
}
let item = wf.start_nexus<str, str>("Select", "tea", options)?
let selected = wf.wait(item)?
```

Use `wf.race` to wait for the first of two handles. Use `wf.nexus_token` to wait for the start. An asynchronous start returns the operation token. A synchronous success returns `.None`. Use `wf.nexus_result` to distinguish `.Completed`, `.Failed`, `.Canceled`, and `.TimedOut`. The last three carry a message.

`schedule_to_close_seconds` covers server retries. The optional `schedule_to_start_seconds` and `start_to_close_seconds` require Temporal Server 1.31 or later. Zero omits the timeout. Temporal records `headers` in history and sends them to the handler. Keep secrets out of these headers.

`wf.cancel(handle)` follows the selected `NexusOptions.cancellation` mode.

| Mode | When the caller resumes |
| --- | --- |
| `WaitCancellationCompleted` | The operation finishes. This is the default. |
| `WaitCancellationRequested` | The server acknowledges the request or the operation finishes. |
| `TryCancel` | The caller sends the cancellation request. |
| `Abandon` | The caller stops waiting without sending a request. |

## Serve a queue

`Client.poll_nexus` returns a `NexusTask` or `.None` after an empty poll. Route by `service`, `operation`, and `request`. Validate the service and operation for cancellation requests too.

- On `.Start`, decode input with `task.input<T>()`. Use `complete_nexus` for success and `fail_nexus` for a failed or canceled operation.
- Use `start_nexus_workflow` for a workflow-backed operation. The SDK reuses the request ID for idempotent starts, adds the callback and token, and returns the backing run. Use a unique workflow ID per operation. A delayed cancellation targets that ID across runs.
- On `.Cancel`, use `cancel_nexus_workflow` to cancel the backing workflow and acknowledge the task. The SDK validates the token type, version, and namespace.
- For an external asynchronous implementation, use `accept_nexus` with your own token. Deliver completion through the supplied callback and headers. After processing cancellation, call `acknowledge_nexus_cancel`.
- Use `reject_nexus` for a handler error such as `NOT_FOUND`. The retry flag controls whether Temporal may retry the request.

The worker uses explicit polling and dispatch. It does not forward Nexus links, run a deadline watcher, or deliver external HTTP callbacks for you.
