# Author a workflow

Write ordinary Blood methods. Run [temporal-gen](scripts/temporal-gen) when their public signatures change. Check in the [generated registry](examples/shop/registry.blood) so builds, editors and code review see the exact code the worker will execute. Only regeneration needs Python 3.9+ and the Blood compiler. The worker contains Blood code and connects directly to Temporal.

## Before and after

The [low-level quote](example/quote.blood) has to decode its own input and declare the executor's failures.

```blood
pub fn quote(mut wf: temporal.Workflow) -> str
    fails { grpc.Status, temporal.Suspended, temporal.Failure } {
    let item = wf.input<str>()?
    let offer = wf.activity<str, Quote>("LookupPrice", item, 15)?
    wf.sleep(1)?
    "${offer.item} costs ${offer.price}"
}
```

The [shop](examples/shop/workflows.blood) passes the item to a typed activity that returns just the price. This is a separate example with its own activity result schema. Use separate queues if running both demos.

```blood
pub fn Quote.run(mut wf: temporal.Context, item: str) -> str fails { temporal.WorkflowError } {
    let price = LookupPrice.call(mut wf, item, 15)?
    wf.sleep(1)?
    "$item costs $price"
}
```

[LookupPrice.activity](examples/shop/activities.blood) declares `needs { Catalog }`. The worker reads `ITEM_PRICE` once and provides a shareable layer. Blood refuses to capture `std.sys.Env` in parallel workers. The workflow can schedule the activity, but calling the catalog directly fails compilation.

Use `LookupPrice.start(mut wf, item, options)?` to obtain a typed handle for concurrent execution. Use `LookupPrice.local(mut wf, item, options)?` for a short operation in the worker process. Local work uses a recorded marker and may be repeated if the worker dies before Temporal accepts the marker.

## A counter that waits for messages

The [original counter](examples/counter/main.blood) implements two traits, switches on message kinds and folds an inbox. The new counter gives each operation its own method. Its run function sees a typed snapshot at the first workflow task that satisfies the predicate.

```blood
@derive(Copy)
pub struct Counter {
    value: i64 = 0
    done: bool = false
}

pub fn Counter.init(initial: i64) -> Counter { Counter { value: initial } }

pub fn Counter.run(mut wf: temporal.Context) -> i64 fails { temporal.WorkflowError } {
    let counter = Counter.wait_until(mut wf) { c => c.done || c.value >= 100 }?
    counter.value
}

pub fn Counter.signal_add(mut counter: Counter, amount: i64) { counter.value += amount }
pub fn Counter.signal_finish(mut counter: Counter, _reason: str) { counter.done = true }
pub fn Counter.query_count(counter: Counter) -> i64 { counter.value }

pub fn Counter.validate_set(_counter: Counter, amount: i64) fails { temporal.Failure } {
    if amount < 0 { fail temporal.Failure { message: "the counter cannot be negative" } }
}

pub fn Counter.update_set(mut counter: Counter, amount: i64) -> i64 {
    counter.value = amount
    counter.value
}
```

`Counter.state(wf)?` reads the state visible at the current logical task. Read again after waiting to see intervening signals and updates. A snapshot is an owned value. It never changes behind a borrow. [Reminder](examples/shop/workflows.blood) uses this distinction to preserve its original timer while returning a new delay after a signal.

Queries and validators borrow state. Signals and updates mutate it. The worker validates a new update before accepting it. Replay reapplies accepted updates without rerunning validators. An unknown signal is ignored. Unknown queries and updates return a failure. State derives from initial input and synchronous handlers. Arbitrary mutations in a long-lived run stack and asynchronous update handlers are outside this model.

## Race two operations

```blood
pub fn Checkout.run(mut wf: temporal.Context, item: str) -> str fails { temporal.WorkflowError } {
    let review = Review.start_child(mut wf, item, "${wf.id()}-review")?
    let deadline = wf.timer(3)?
    if wf.race(review, deadline)? is .First {
        wf.cancel(deadline)?
        return wf.wait(review)?
    }
    wf.cancel(review)?
    "expired"
}
```

Both operations start before the wait. The recorded event order decides the winner. Waiting on the winner can still report an application failure. Canceling a child requests cancellation. The parent in this example returns immediately. Use the [lower-level API](runtime.md) to configure parent-close policy and to wait for cancellation to finish.

## Build and register

Keep the public method declarations in the same package. Declare the registry once, for example `@derive(Copy) pub struct Workflows {}` in the worker entry file. Select the methods to register by giving the generator their source files.

```sh
scripts/temporal-gen -o examples/shop/registry.blood \
    examples/shop/workflows.blood examples/shop/activities.blood
blood check
blood build --dev shop.main -o bin/shop
ITEM_PRICE=10 bin/shop 7233 quotes
```

The [worker](examples/shop/main.blood) provides host services, a task pool and a catalog, then calls `Workflows.serve(options, stop) { event => ... }`. The generated method wires workflows, queries, updates, activities and local activities without repeating type arguments. Use `temporal.register(Workflows {})` directly for `work_once` or `replay`. Use `--registry Name` to substitute another empty registry type. The [pool example](examples/pooldemo/main.blood) shows how to request a graceful stop.

The generator reads `blood map --sig --all --json` from a temporary workspace without the old registry. It validates method roles, borrows and failure rows, then emits a normal Blood file. Run with `--check` in CI. The compiler typechecks the emitted calls. Method bodies remain in the original files for source diagnostics.

| Public method | Wire identity and signature |
| --- | --- |
| `T.run` | Type `T`, mutable context and optional single input for stateless runs. Return one JSON value. |
| `T.init` | Optional single input creates the initial state. Otherwise state uses `T {}`. |
| `T.signal_x` | Signal `x`, mutable state and optional input, no return value. |
| `T.query_x` | Query `x`, read-only state and optional input, one return value. |
| `T.validate_x` | Optional validator for update `x`, read-only state, matching input, may fail with `temporal.Failure`. |
| `T.update_x` | Update `x`, mutable state and optional input, one return value. |
| `T.activity` | Activity `T`, one input and result, declared services, optional `temporal.Failure`. |

Use a JSON record for several input fields. Names form part of the wire protocol. Renaming a type or role suffix can break clients and replay even when all sources compile. Keep old identities available to existing runs. Name stability and whether to expose explicit wire aliases remain application policy choices.

## Error handling and replay

Use `?` on SDK calls. `temporal.WorkflowError` is the one failure row at a workflow boundary. `WorkflowError.application(message)` constructs an application failure. The context remembers suspension and SDK errors even if application code catches them. A catch-all cannot complete a sleeping workflow or enqueue subsequent work.

`scripts/verify-shop PORT` saves six histories in `bin/*.history`. Each file is a JSON array of serialized protobuf event byte arrays. It is an SDK test format, distinct from Temporal CLI history JSON. The replay command runs without a network connection or activity effects.

```sh
bin/shop replay bin/Counter.history
bin/shop replay bin/Reminder.history
```

The [prototype comparison](DESIGN.md) covers alternatives. [Verification](VERIFICATION.md) documents the properties and the bounds of the proofs.
