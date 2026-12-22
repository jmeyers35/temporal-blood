# Temporal for Blood

Write workflows in Blood, run them on Temporal and check access to host services at compile time. This experimental SDK connects to Temporal directly over gRPC.

```blood
pub fn Quote.run(mut wf: temporal.Context, item: str) -> str fails { temporal.WorkflowError } {
    let price = LookupPrice.call(mut wf, item, 15)?
    wf.sleep(1)?
    "$item costs $price"
}
```

In the [shop](pkg/sdk/examples/shop/workflows.blood), a worker reads tea's price from a [catalog](pkg/sdk/examples/shop/activities.blood). The workflow cannot read that catalog directly. A second worker with a different price finishes the original quote using the recorded activity result.

## Try the typed worker

Install [Blood 0.0.19](https://github.com/anomalyco/blood/releases/tag/v0.0.19), a native Clang toolchain and the [Temporal CLI](https://github.com/temporalio/cli/releases). Start a local server in one terminal.

```sh
temporal server start-dev --headless --ip 127.0.0.1 --port 7233
```

Build and run the worker in another terminal.

```sh
blood pkg fetch
mkdir -p bin
blood build --dev shop.main -o bin/shop
ITEM_PRICE=10 bin/shop 7233 quotes
```

Start a quote in a third terminal. Expect `tea costs 10`. Stop the worker and server with Control-C.

```sh
temporal workflow execute --type Quote --task-queue quotes --workflow-id "quote-$(uuidgen)" --input '"tea"'
```

The [generated code](pkg/sdk/examples/shop/registry.blood) is checked in. After changing a public signature, regenerate it with Python 3.9 or newer.

```sh
pkg/macros/src/temporal-gen -o pkg/sdk/examples/shop/registry.blood pkg/sdk/examples/shop/workflows.blood pkg/sdk/examples/shop/activities.blood
```

## Author workflows

Use a struct per workflow. The generator discovers `run`, optional `init`, and methods named `signal_*`, `query_*`, `validate_*` and `update_*`. Register the generated set once with `temporal.register(Workflows {})`. The [shop worker](pkg/sdk/examples/shop/main.blood) wires up activities and local activities.

```blood
pub fn Counter.run(mut wf: temporal.Context) -> i64 fails { temporal.WorkflowError } {
    let counter = Counter.wait_until(mut wf) { c => c.done || c.value >= 100 }?
    counter.value
}

pub fn Counter.signal_add(mut counter: Counter, amount: i64) { counter.value += amount }
pub fn Counter.query_count(counter: Counter) -> i64 { counter.value }
```

The SDK reconstructs state at the current point in history. Use `Counter.state(wf)?` for a snapshot and `Counter.wait_until` to wait for a change. Keep handlers deterministic. A validator can reject an update before it is recorded. Use [Checkout](pkg/sdk/examples/shop/workflows.blood) to see how to race a child against a deadline and cancel the loser.

## What the compiler catches

Blood tracks access to host services in function signatures. In the [low-level example](pkg/sdk-core/tests/fixtures/basic/quote.blood), the [workflow handler](pkg/sdk-core/tests/fixtures/basic/main.blood) has no host capabilities. The activity helper `lookup_price` declares `needs { std.sys.Env }`. That difference matters even when a refactor moves the read into a helper.

| Change to the quote example | What Blood checks |
| --- | --- |
| Call `std.sys.Env.var("ITEM_PRICE")` inside `quote` | The compiler rejects the read because `quote` lacks `std.sys.Env`. |
| Call `lookup_price(item)?` directly instead of scheduling the activity | The helper requires the same capability at its call site. Wrapping the read in a function preserves that requirement. |
| Add `needs { std.sys.Env }` to `WorkflowHandler.run` | Blood rejects the extra requirement on the trait implementation. |

In ordinary Go and Rust builds, [`os.Getenv`](https://pkg.go.dev/os#Getenv) and [`std::env::var`](https://doc.rust-lang.org/std/env/fn.var.html) are legal calls inside workflow code. Neither compiler requires the caller to declare environment access. Go offers [`workflowcheck`](https://github.com/temporalio/sdk-go/tree/main/contrib/tools/workflowcheck) as a separate static analyzer. The [Rust SDK](https://docs.rs/temporalio-sdk/1.4.0/temporalio_sdk/struct.WorkerOptions.html#structfield.detect_nondeterministic_futures) detects unexpected async wake-ups at runtime. A synchronous environment read produces no such wake-up.

Blood also checks ownership on the activity side. After `complete_activity(move task, offer)`, trying to fail the same task is a use-after-move error. Rust can enforce this too. Temporal can still redeliver an activity, so its external effects must be idempotent.

Run [`pkg/sdk-core/tests/workflows_trybuild/check`](pkg/sdk-core/tests/workflows_trybuild/check) to reproduce the direct read, handler signature and ownership errors. [The activity test](pkg/sdk-core/tests/fixtures/basic/quote_tests.blood) supplies a private environment with `std.sys.Env.Test`. Replay tests still matter. Changing the activity timeout compiles, but [the live test](etc/verify) shows how it conflicts with recorded history.

## Run the examples

For the full suite, also install Bash, jq, uuidgen and Python 3.9 or newer. The tested environment was Apple Silicon with Temporal CLI 1.6.0 and Server 1.30.0.

```sh
blood pkg fetch
etc/verify
```

The script checks generation, compilation, properties and model proofs. It runs the examples against a temporary in-memory Temporal server on loopback port 18233 and stops it on exit. Set `TEMPORAL_TEST_PORT` to use a different port. Set `RUST_INTEROP=1` for the optional [Rust interoperability test](pkg/sdk-core/tests/integ_tests/rust). That test also requires Cargo and protoc. Set `FUZZ_CASES=1024` to increase the VM property test budget.

If an older Apple linker refuses the `arm64e.x1` target in the macOS 27.3 SDK, select a compatible installed SDK. This worked on the test machine.

```sh
export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
```

## Replay a quote by hand

After `etc/verify`, start a fresh server in a separate terminal.

```sh
temporal server start-dev --headless --ip 127.0.0.1 --port 7233
```

Each invocation below starts a new process. The example uses a fresh queue name as its workflow ID.

```sh
q=quote-$(date +%s)
run=$(bin/demo 7233 start "$q" Quote tea)
bin/demo 7233 workflow "$q"
ITEM_PRICE=10 bin/demo 7233 activity "$q"
bin/demo 7233 workflow "$q"
ITEM_PRICE=99 bin/demo 7233 workflow "$q"
bin/demo 7233 result "$q" "$run"
```

The result is `tea costs 10`. The activity recorded its price before the timer fired. The last worker reads the recorded quote. [The live test](etc/verify) also runs a worker with a different activity timeout. Temporal records a failed workflow task. The compatible worker resumes the same run.

## Approve a change

[Approval](pkg/sdk-core/tests/fixtures/basic/approval.blood) waits for a signal. The first worker exits while the workflow waits. A different worker handles the decision.

```sh
q=review-$(date +%s)
run=$(bin/demo 7233 start "$q" Approval release)
bin/demo 7233 workflow "$q"
bin/demo 7233 signal "$q" "$run" yes
bin/demo 7233 workflow "$q"
bin/demo 7233 result "$q" "$run"
```

Expect `approved release`. To exercise the failure path, repeat with a fresh queue and send `no`. To cancel, replace the signal command with `bin/demo 7233 cancel "$q" "$run"`. Stop the dev server with Control-C when done.
