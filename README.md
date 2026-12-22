# Temporal for Blood

Blood can catch a replay bug before a worker ever connects to Temporal. Imagine a worker quotes tea at 10, then restarts with `ITEM_PRICE=99`. Reading the environment again could change the quote. Blood rejects that read in the workflow below.

```blood
pub fn quote(mut wf: temporal.Workflow) -> str
    fails { grpc.Status, temporal.Suspended, temporal.Failure } {
    let item = wf.input<str>()?
    let offer = wf.activity<str, Quote>("LookupPrice", item, 15)?
    wf.sleep(1)?
    "${offer.item} costs ${offer.price}"
}
```

The [`LookupPrice` activity](example/quote.blood) reads the environment and returns a `Quote`. Temporal records that result in history. When the timer fires, a fresh worker replays the workflow and returns `tea costs 10`. [Try it locally](#replay-a-quote-by-hand).

This experimental SDK speaks gRPC directly to a local Temporal server. See [supported behavior and limits](SDK.md).

## What the compiler catches

Blood tracks access to host services in function signatures. The [workflow handler](example/main.blood) has no host capabilities. The activity helper `lookup_price` declares `needs { std.sys.Env }`. That difference matters even when a refactor moves the read into a helper.

| Change to the quote example | What Blood checks |
| --- | --- |
| Call `std.sys.Env.var("ITEM_PRICE")` inside `quote` | The compiler rejects the read because `quote` lacks `std.sys.Env`. |
| Call `lookup_price(item)?` directly instead of scheduling the activity | The helper requires the same capability at its call site. Wrapping the read in a function preserves that requirement. |
| Add `needs { std.sys.Env }` to `WorkflowHandler.run` | Blood rejects the extra requirement on the trait implementation. |

In ordinary Go and Rust builds, [`os.Getenv`](https://pkg.go.dev/os#Getenv) and [`std::env::var`](https://doc.rust-lang.org/std/env/fn.var.html) are legal calls inside workflow code. Neither compiler requires the caller to declare environment access. Go offers [`workflowcheck`](https://github.com/temporalio/sdk-go/tree/main/contrib/tools/workflowcheck) as a separate static analyzer. The [Rust SDK](https://docs.rs/temporalio-sdk/1.4.0/temporalio_sdk/struct.WorkerOptions.html#structfield.detect_nondeterministic_futures) detects unexpected async wake-ups at runtime. A synchronous environment read produces no such wake-up.

Blood also checks ownership on the activity side. After `complete_activity(move task, offer)`, trying to fail the same task is a use-after-move error. Rust can enforce this too. Temporal can still redeliver an activity, so its external effects must be idempotent.

Run [`scripts/compiler-checks`](scripts/compiler-checks) to reproduce the direct read, handler signature and ownership errors. [The activity test](example/quote_tests.blood) supplies a private environment with `std.sys.Env.Test`. Replay tests still matter. Changing the activity timeout compiles, but [the live test](scripts/verify) shows how it conflicts with recorded history.

## Run the examples

Install [Blood 0.0.19](https://github.com/anomalyco/blood/releases/tag/v0.0.19), a native Clang toolchain, the [Temporal CLI](https://github.com/temporalio/cli/releases), Bash and jq. The tested environment was Apple Silicon with Temporal CLI 1.6.0 and Server 1.30.0.

```sh
blood pkg fetch
scripts/verify
```

The script builds both workers, runs the tests and starts a temporary in-memory server on loopback port 18233. Use `TEMPORAL_TEST_PORT` to choose another port. The last check prints `PASS  official CLI starts, signals and decodes the Blood workflow`. The script stops its server on exit.

If an older Apple linker refuses the `arm64e.x1` target in the macOS 27.3 SDK, select a compatible installed SDK. This worked on the test machine.

```sh
export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
```

## Replay a quote by hand

After `scripts/verify`, start a fresh server in a separate terminal.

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

The result is `tea costs 10`. The activity recorded its price before the timer fired. The last worker reads the recorded quote. [The live test](scripts/verify) also runs a worker with a different activity timeout. Temporal records a failed workflow task. The compatible worker resumes the same run.

## Approve a change

[Approval](example/approval.blood) waits for a signal. The first worker exits while the workflow waits. A different worker handles the decision.

```sh
q=review-$(date +%s)
run=$(bin/demo 7233 start "$q" Approval release)
bin/demo 7233 workflow "$q"
bin/demo 7233 signal "$q" "$run" yes
bin/demo 7233 workflow "$q"
bin/demo 7233 result "$q" "$run"
```

Expect `approved release`. To exercise the failure path, repeat with a fresh queue and send `no`. To cancel, replace the signal command with `bin/demo 7233 cancel "$q" "$run"`. Stop the dev server with Control-C when done.
