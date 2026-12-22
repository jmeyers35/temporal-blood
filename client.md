# Workflow client reference

The [client example](examples/clientdemo/main.blood) starts two counters and checks their results and histories. `scripts/verify-client PORT` runs it against an existing local Temporal server in the `default` namespace. The script starts and stops its own counter worker.

## Workflow IDs and runs

`Client.start(start, input)` and `Client.start_with_options(start, input, options)` return a `Run` with both IDs. Pass that run to target one execution. `Run.current(workflow_id)` leaves the run ID empty so Temporal selects the execution. A later call with the same empty run ID can target a different execution.

`Start` requires a workflow ID, workflow type, task queue, and request ID. Reuse the request ID when retrying the same start. Give a new operation a new ID.

`StartOptions` has the following fields.

| Field | Meaning |
| --- | --- |
| `id_reuse_policy` | Controls reuse after a run closes. Accepts `.Default`, `.AllowDuplicate`, `.AllowDuplicateFailedOnly`, or `.RejectDuplicate`. |
| `id_conflict_policy` | Resolves a running workflow with the same ID. Accepts `.Default`, `.Fail`, `.UseExisting`, or `.TerminateExisting`. |
| `execution_timeout_seconds`, `run_timeout_seconds`, `task_timeout_seconds` | Time limits on the whole chain, a single run, and each workflow task. Zero uses the server default. |
| `delay_seconds`, `cron_schedule` | Delay the first task or specify a cron schedule. These options are mutually exclusive. |
| `retry_policy` | An optional `RetryPolicy`. |
| `memo`, `search_attributes`, `header` | Named payloads in `PayloadFields`. |
| `static_summary`, `static_details` | Strings that describe the workflow in Temporal UI. |
| `priority` | Optional `WorkflowPriority` with a priority key, fairness key, and fairness weight. |

`PayloadFields.put(key, value)` encodes a JSON value. `put_search(key, value)` also sets the indexed type. Use `SearchValue` variants `.Text`, `.Keyword`, `.KeywordList`, `.Int`, `.Double`, `.Bool`, or `.Datetime` with an RFC 3339 timestamp. The server must know the indexed name and type. `get<T>(key)` decodes a field. The `values` map stores individual serialized `Payload` messages.

## Signals, queries, and updates

`signal_with_start(start, input, name, signal_input, options)` atomically starts or signals a workflow. Use `signal(run, name, input, request_id)` for an existing execution. `signal_with_header` accepts a final `PayloadFields` argument.

`query<I, O>(run, name, input)` returns an `O`. `query_with_options` also accepts `QueryOptions` with a header and a rejection condition. Choose `.Default`, `.Never`, `.NotOpen`, or `.NotCompletedCleanly`. A rejection returns `FailedPrecondition` with the execution status.

`update<I, O>(run, name, input, update_id)` waits for the completed result. Use the same update ID when retrying the same update. To store a handle or inspect application failures, use the following methods.

| Method | Result |
| --- | --- |
| `start_update(run, name, input, options)` | An `UpdateHandle` after acceptance or an immediate outcome. `UpdateOptions` requires an update ID and accepts a header. |
| `run.update_handle(update_id)` | A handle to an existing update. The server checks the ID at retrieval. |
| `update_result<T>(handle)` | The completed value. An application failure returns `FailedPrecondition`. |
| `update_outcome<T>(handle)` | A `Result<T, UpdateFailure>`. Rejection or handler failure preserves the message, application error type, retry flag, details, and raw Temporal failure. RPC errors still fail with `grpc.Status`. |
| `start_update_with_start(start, input, options, name, update_input, update_options)` | An update handle from one atomic start and update operation. |
| `update_with_start<I, U, O>(start, input, options, name, update_input, update_options)` | The completed update result for the same operation. |

Both update-with-start methods require an explicit conflict policy and reject cron schedules and start delays.

## Execution state and results

`describe(run)` returns `WorkflowDescription` with execution info, static metadata, and the raw response. `list_page(query, page_size, token)` returns execution info and an opaque next-page token. Start with `b""` and stop when the returned token is empty. `list(query, page_size)` collects all pages. `count(query)` includes aggregation groups when the visibility query groups results. Visibility can lag the workflow service.

`history_page(run, options, token)` uses the same token convention. `HistoryOptions` controls page size, the event filter, long polling, and archival. `history(run)` collects all pages for one execution. Each entry contains one serialized `HistoryEvent`.

`cancel_with_reason(run, request_id, reason)` requests cancellation. `terminate(run, reason)` stops the execution. `terminate_with_details` accepts a final JSON value.

`result<T>(run)` follows Continue-As-New, retries, and cron successors. `result_once<T>(run)` stops at the first close event. A continuation returns `OutOfRange` with the next run ID. `close_event(run)` preserves the typed outcome and next run ID. Cancellation, termination, and application failure details use serialized `Payloads`. Decode a single JSON detail with `temporal.decode_payloads<T>`.

## Differences from Rust 1.4.0

These methods use explicit request IDs, whole-second start durations, and a single JSON argument and result. The workflow client does not expose eager workflow starts, versioning overrides, completion callbacks, links, or per-call RPC options. History uses protobuf event bytes. It has no JSON history importer or exporter.
