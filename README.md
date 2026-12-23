# Temporal Blood SDK

Write Temporal workflows and activities in [Blood](https://github.com/anomalyco/blood). This SDK is experimental.

Compare [Blood and Rust SDK features](docs/parity.md). Each supported behavior links to its end-to-end test.

## Quick start

Run the [tea shop](pkg/sdk/examples/teashop) to get a price quote. Blood builds this worker directly from the activity and workflow definitions.

### Activities

Mark a function with `@derive(temporal.activity)`. The workflow calls `LookupPrice.call`. The worker runs `LookupPrice.invoke` with access to the catalog.

```rust
@derive(temporal.activity)
pub fn LookupPrice(item: str) -> str needs { Catalog } fails { temporal.Failure } {
	let .Some(price) = Catalog.price(item) else { fail temporal.Failure { message: "unknown product" } }
	price
}
```

### Workflows

Mark a function with `@derive(temporal.workflow)`. The `Quote` workflow calls `LookupPrice`, waits one second, and returns the quote.

```rust
@derive(temporal.workflow)
pub fn Quote(mut wf: temporal.Context, item: str) -> str fails { temporal.WorkflowError } {
	let price = LookupPrice.call(mut wf, item, 15)?
	wf.sleep(1)?
	"$item costs $price"
}
```

If the worker restarts during the wait, the workflow uses the recorded price even if the catalog has changed. Keep both function names stable across deployments. Temporal uses them to identify the workflow and activity in history.

### Try the typed worker

Install [Blood 0.0.19](https://github.com/anomalyco/blood/releases/tag/v0.0.19), Clang, and the [Temporal CLI](https://github.com/temporalio/cli/releases). Run the commands from the repository root.

Start a local Temporal server in one terminal.

```sh
temporal server start-dev --headless --ip 127.0.0.1 --port 7233
```

In a second terminal, build the [tea shop worker](pkg/sdk/examples/teashop/main.blood) and run it with a tea price of `10`.

```sh
blood pkg fetch
mkdir -p bin
blood build --dev teashop.main -o bin/teashop
ITEM_PRICE=10 bin/teashop 7233 quotes
```

In a third terminal, start a `Quote` workflow on the worker's `quotes` task queue.

```sh
temporal workflow execute --type Quote --task-queue quotes \
  --workflow-id "quote-$(uuidgen)" --input '"tea"'
```

The CLI shows `"tea costs 10"` as the workflow result. Press Ctrl+C in the worker and server terminals when you finish.

### Testing

The [quote test](pkg/sdk/examples/teashop/quote_tests.blood) supplies the activity result and advances the clock without a Temporal server.

```sh
blood test pkg/sdk/examples/teashop/
```

## Examples

- [Approval](pkg/sdk-core/tests/fixtures/approval/main.blood) uses a Blood client to start a review, approve it, and read the result.
- [Counter](pkg/sdk/examples/shop/workflows.blood) handles signals and updates that change the count. Use a query to read it.
- [Upload](pkg/sdk/examples/activity_heartbeating/main.blood) uses activity heartbeats to save progress between attempts.

Browse [all examples](pkg/sdk/examples) or read about [message handlers and replay compatibility](HANDLERS.md).

## Development

The [tea shop worker](pkg/sdk/examples/teashop/main.blood) registers one stateless workflow with `temporal.register(Quote.Registry {})`. For multiple workflows or message handlers, see the [shop example](pkg/sdk/examples/shop) and its [registry generator](pkg/macros/src/temporal-gen).

Run [`etc/verify-parity`](etc/verify-parity) to check the matrix against a disposable Temporal server with Testcontainers. See the [prerequisites](docs/parity.md#run-the-tests).

Run [`etc/verify`](etc/verify) for the full SDK checks, including [workflow history comparisons with the Rust SDK](pkg/sdk-core/tests/parity.py).
