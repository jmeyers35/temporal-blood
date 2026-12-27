# Temporal Blood SDK

Write Temporal workflows and activities in [Blood](https://github.com/anomalyco/blood). This SDK is experimental.

You need [Blood 0.0.22](https://github.com/anomalyco/blood/releases/tag/v0.0.22), Clang, and a Temporal Server. The [Temporal CLI](https://github.com/temporalio/cli/releases) includes a local development server.

The [Rust SDK 1.4.0 comparison](docs/parity.md) covers 159 behaviors. Blood supports 157 as described. AWS Lambda and WebAssembly have partial support.

## Quick start

Run the [tea shop](pkg/sdk/examples/teashop/) to get a price quote. The worker supplies the catalog.

### Activities

Mark the price lookup with `@derive(temporal.activity)`. The activity reads the price from `Catalog`.

```blood
@derive(temporal.activity)
pub fn LookupPrice(item: str) -> str needs { Catalog } fails { temporal.Failure } {
	let .Some(price) = Catalog.price(item) else {
		fail temporal.Failure { message: "unknown product" }
	}
	price
}
```

### Workflows

Define `Quote` with `@derive(temporal.workflow)`. The workflow gives `LookupPrice.call` a 15-second start-to-close timeout and waits one second before returning the quote.

```blood
@derive(temporal.workflow)
pub fn Quote(mut wf: temporal.WorkflowContext, item: str) -> str fails { temporal.WorkflowError } {
	let price = LookupPrice.call(mut wf, item, 15)?
	wf.sleep(1)?
	"$item costs $price"
}
```

If the worker restarts during the wait, the workflow replays the recorded price even if the catalog has changed.

### Run a worker

This excerpt registers `Quote.Registry` and polls the `quotes` task queue. The [complete worker](pkg/sdk/examples/teashop/main.blood) defines the `activities` callback that calls `LookupPrice.invoke` with access to the catalog.

```blood
let options = temporal.WorkerOptions.local(7233, "quotes")
let stop = std.tasks.CancelSource.new()
defer { stop.close() }
let tea = std.sys.Env.var("ITEM_PRICE") ?? "10"
provide { Catalog.Fixed(move tea) } {
	let worker = temporal.register(Quote.Registry {})
	worker.run(options, stop, activities, { _ => {} })?
}
```

### Start a workflow

In this excerpt, `Client.start_workflow` returns a `WorkflowHandle<Quote.Registry, str>` for the new run. Pass the client to `get_result` to wait for the quote.

```blood
let client = temporal.Client.connect_local(7233, "default", "tea-client")?
defer { client.close() }
let workflow = temporal.WorkflowDefinition<Quote.Registry, str, str> { name: "Quote" }
let handle = client.start_workflow(workflow, "tea", temporal.WorkflowStartOptions {
	workflow_id: "tea-quote"
	task_queue: "quotes"
	request_id: temporal.request_id()?
})?
let result = handle.get_result(mut client)?
```

The [approval client](pkg/sdk-core/tests/fixtures/approval/main.blood) shows how to query a workflow and send an update.

### Run locally

Run these commands from the repository root in three terminals. Start the development server first.

```sh
temporal server start-dev --headless --ip 127.0.0.1 --port 7233
```

In the second terminal, build and run the tea shop worker.

```sh
blood pkg fetch
mkdir -p bin
blood build --dev teashop.main -o bin/teashop
ITEM_PRICE=10 bin/teashop 7233 quotes
```

In the third terminal, use the CLI to start the same workflow without writing a client.

```sh
temporal workflow execute --type Quote --task-queue quotes \
	--workflow-id tea-quote --input '"tea"'
```

The CLI shows `"tea costs 10"` as the result. Press Ctrl+C in the worker and server terminals to stop them.

### Testing

The [quote test](pkg/sdk/examples/teashop/quote_tests.blood) uses `temporal.test_workflow` to supply the activity result and advance the clock without a server.

```sh
blood test pkg/sdk/examples/teashop/
```

For integration tests, [`LocalWorkflowEnvironment.with_client`](pkg/sdk-core/tests/fixtures/localenv/main.blood) starts a fresh CLI server and stops it when the callback returns.

## Guides

- Register [workflows and activities](docs/reference.md#worker-registration) and add [signal, query, and update handlers](HANDLERS.md).
- [Validate an update](pkg/sdk-core/tests/fixtures/approval/workflows.blood) or [intercept workflow calls](pkg/sdk-core/tests/fixtures/parity/main.blood).
- Use [typed handles](docs/reference.md#client-handles) to call a running workflow. Load connection settings from [client profiles](docs/reference.md#client-profiles).
- Configure [activity cancellation and rate limits](docs/reference.md#activity-dispatch), [save progress with heartbeats](pkg/sdk/examples/activity_heartbeating/main.blood), or [tune worker slots](pkg/sdk/examples/worker_tuning/main.blood).
- [Replay saved histories](docs/reference.md#history-compatibility) before deploying workflow changes.
- Check the limits on [Lambda shutdown](docs/reference.md#lambda-shutdown) and [WebAssembly workflows](pkg/wasmtime/README.md).

## Examples

The [counter workflow](pkg/sdk/examples/shop/workflows.blood) changes the count on signals and updates. A query reads the count.

Browse [all examples](pkg/sdk/examples/) or see the [SDK reference](docs/reference.md).

## Development

- [`./etc/verify`](etc/verify) runs type checks, lint, tests, and [history comparisons with Rust](pkg/sdk-core/tests/parity.py) on a local server.
- [`./etc/verify-formal`](etc/verify-formal) checks the TLA+ models with TLC and validates Blood traces.
- [`./etc/verify-parity`](etc/verify-parity) runs the [Testcontainers suite](docs/parity.md#run-the-tests). Set `WASM_TEST=1` to include the WebAssembly guest.
