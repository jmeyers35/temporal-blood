# Temporal for Blood

Write a Temporal workflow in Blood, kill the worker between tasks, and resume in a new process. The SDK speaks gRPC directly to Temporal. The workflow handler has no host effects. An activity can declare exactly what it needs.

```blood
pub fn quote(mut wf: temporal.Workflow) -> str
    fails { grpc.Status, temporal.Suspended, temporal.Failure } {
    let item = wf.input<str>()?
    let offer = wf.activity<str, Quote>("LookupPrice", item, 15)?
    wf.sleep(1)?
    "${offer.item} costs ${offer.price}"
}
```

This is an experimental, local-only SDK. See [supported behavior and limits](SDK.md).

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

## What Blood checks

| Try this | What happens |
| --- | --- |
| Read `ITEM_PRICE` in [the workflow](example/quote.blood) | Blood rejects the missing environment capability. The handler trait also rejects adding `needs { std.sys.Env }` to its implementation. |
| Read the same variable in [the activity](example/quote.blood) | `lookup_price` declares the capability. [Its test](example/quote_tests.blood) supplies `std.sys.Env.Test` without mutating the process environment. |
| Complete an activity and then fail the same task | Both calls consume the task. Blood rejects the second use after `move`. This checks local ownership. Temporal can still redeliver work. |

Run `scripts/compiler-checks` to see the compiler reject the edits in a temporary checkout. The type system restricts access to host services. You still need deterministic workflow code and idempotent activities.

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
