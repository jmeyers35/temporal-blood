# Temporal Blood SDK

Write Temporal workflows and activities in [Blood](https://github.com/anomalyco/blood). This SDK is experimental.

## Quick start

Run the [shop example](pkg/sdk/examples/shop) to get a price quote for tea.

### Activities

The [`LookupPrice` activity](pkg/sdk/examples/shop/activities.blood) reads the price from a catalog. The `needs { Catalog }` clause tells Blood that the worker must supply the catalog.

```rust
@derive(Copy)
pub struct LookupPrice {}

pub fn LookupPrice.activity(item: str) -> str needs { Catalog } fails { temporal.Failure } {
	let .Some(price) = Catalog.price(item) else { fail temporal.Failure { message: "unknown product" } }
	price
}
```

### Workflows

The [`Quote` workflow](pkg/sdk/examples/shop/workflows.blood) calls `LookupPrice`, waits one second, and returns the quote. Blood rejects direct calls to `Catalog.price` in the workflow at compile time.

```rust
@derive(Copy)
pub struct Quote {}

pub fn Quote.run(mut wf: temporal.Context, item: str) -> str fails { temporal.WorkflowError } {
	let price = LookupPrice.call(mut wf, item, 15)?
	wf.sleep(1)?
	"$item costs $price"
}
```

Temporal records the activity result. If the worker restarts during the wait, the workflow uses the recorded price even if the catalog has changed.

### Try the typed worker

Install [Blood 0.0.19](https://github.com/anomalyco/blood/releases/tag/v0.0.19), Clang, and the [Temporal CLI](https://github.com/temporalio/cli/releases). Run the commands from the repository root.

Start a local Temporal server in one terminal.

```sh
temporal server start-dev --headless --ip 127.0.0.1 --port 7233
```

In a second terminal, build the [shop worker](pkg/sdk/examples/shop/main.blood) and run it with a tea price of `10`.

```sh
blood pkg fetch
mkdir -p bin
blood build --dev shop.main -o bin/shop
ITEM_PRICE=10 bin/shop 7233 quotes
```

In a third terminal, start a `Quote` workflow on the worker's `quotes` task queue.

```sh
temporal workflow execute --type Quote --task-queue quotes \
  --workflow-id "quote-$(uuidgen)" --input '"tea"'
```

The CLI shows `"tea costs 10"` as the workflow result. Press Ctrl+C in the worker and server terminals when you finish.

### Testing

The [approval tests](pkg/sdk-core/tests/fixtures/approval/approval_tests.blood) use a virtual clock to check that an approval cancels a pending reminder. Run them without a Temporal server.

```sh
blood test pkg/sdk-core/tests/fixtures/approval/approval_tests.blood
```

## Examples

- [Approval](pkg/sdk-core/tests/fixtures/approval/main.blood) uses a Blood client to start a review, approve it, and read the result.
- [Counter](pkg/sdk/examples/shop/workflows.blood) handles signals and updates that change the count. Use a query to read it.
- [Upload](pkg/sdk/examples/activity_heartbeating/main.blood) uses activity heartbeats to save progress between attempts.

Browse [all examples](pkg/sdk/examples) or read about [message handlers and replay compatibility](HANDLERS.md).

## Development

The shop example includes its [generated registry](pkg/sdk/examples/shop/registry.blood). If you change a workflow or activity signature, regenerate it with Python 3.9 or later.

```sh
pkg/macros/src/temporal-gen -o pkg/sdk/examples/shop/registry.blood \
  pkg/sdk/examples/shop/workflows.blood pkg/sdk/examples/shop/activities.blood
```

Run [`etc/verify`](etc/verify) for the full SDK checks, including [workflow history comparisons with the Rust SDK](pkg/sdk-core/tests/parity.py).
