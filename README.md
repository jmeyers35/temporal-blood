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

An update can also take `mut wf: temporal.Context` and wait for an activity or timer. Return a result and use `apply_*` to commit it to state. In the [deposit example](pkg/sdk/examples/shop/workflows.blood), a signal can change the balance while the update waits. The update reads the balance after the timer fires. Replay applies that result once, in history order. Define `on_cancel` for cleanup that can itself suspend.

## Find an example

| Example | What to look for |
| --- | --- |
| [Shop](pkg/sdk/examples/shop) | Typed activities, signals, validated updates, queries, cancellation, child races and offline replay |
| [Workflow context](pkg/sdk/examples/workflow_context/workflows.blood) | Workflow time, seeded randomness, patch markers, headers, memo and search attributes |
| [Activity heartbeats](pkg/sdk/examples/activity_heartbeating) | Automatic heartbeats, restoring a checkpoint and cooperative cancellation |
| [Local activities](pkg/sdk/examples/local_activities) | Inline retries and long backoffs that survive worker restarts |
| [Timers](pkg/sdk/examples/timer_examples) | Subsecond deadlines and generated child IDs |
| [Worker tuning](pkg/sdk/examples/worker_tuning) | A bounded sticky cache, adaptive concurrency, Prometheus text and OpenTelemetry spans |
| [Deployment routing](pkg/sdk/examples/deployment) | Stable and canary versions, traffic ramping and a pinned override |
| [Eager start](pkg/sdk/examples/eager_start) | Scoped RPC settings, links and inline dispatch |
| [Data converter](pkg/sdk/examples/data_converter) | Binary data, null, positional input, compression and external references |
| [mTLS](pkg/sdk/examples/mtls) | Scoped client calls with OpenSSL 3 and a client identity |
| [Schedules](pkg/sdk/examples/schedules) and [Nexus](pkg/sdk/examples/hello_nexus) | Calendar changes, typed operations and workflow-backed callbacks |

## Compare Blood with Rust

The [history harness](pkg/sdk-core/tests/parity.py) uses the official [Rust SDK 1.4.0](https://github.com/temporalio/sdk-rust/tree/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6). Install Python 3.9+, Cargo with Rust 2024 support, and protoc. From the workspace root, run all five scenarios or select a subset.

```sh
python3 pkg/sdk-core/tests/parity.py
python3 pkg/sdk-core/tests/parity.py counter deposit
python3 pkg/sdk-core/tests/parity.py --port 7233 quote child timeout
```

By default the harness builds both workers, starts a disposable loopback server on port 19473, uses distinct queues and stops the processes it started. Pass `--port` to use a running local server. Raw histories, normalized traces, worker logs and client observations stay in `bin/parity/<run>/`.

The comparator checks ordered application events, payloads, durations, causal references and terminal outcomes. Client assertions cover queries and rejected updates, which need not appear in history. It ignores successful workflow-task bookkeeping, worker identity and wall time, and maps generated identifiers by role. Use `--strict-markers` to include Blood's private update ownership markers. A task failure, truncated run or semantic difference fails the check. The first differing event and a unified diff show where to look.

Compare existing CLI exports without starting a server, or replay a Blood history against the shop implementation.

```sh
python3 pkg/sdk-core/tests/parity.py --compare blood.json rust.json
bin/shop replay blood.json
```

Equal normalized histories do not establish cross-language replay compatibility. Test recorded histories before moving a deployment.

## Verify the SDK

```sh
blood pkg fetch
etc/verify
BLOOD_NO_VERDICT_CACHE=1 FUZZ_CASES=1024 RUST_INTEROP=1 MTLS_TEST=1 etc/verify
```

The default suite requires Bash, Python 3.9+, jq, uuidgen, netcat and the Temporal CLI. It starts an in-memory server on port 18233. Override it with `TEMPORAL_TEST_PORT`. The optional mTLS test uses Node.js and OpenSSL 3, with Homebrew on macOS. The tested environment used Apple Silicon, Blood 0.0.19, Temporal CLI 1.6.0 and Server 1.30.0.

- [Compiler checks](pkg/sdk-core/tests/workflows_trybuild/check) reject host reads and sleeps in workflows, direct catalog access, mutable queries, bad activity arguments and reuse of a consumed activity task.
- [Blood verification](pkg/sdk-core/tests/integ_tests/properties.sh) exercises race safety, fair progress, update visibility, linearizability and fuzzing. The saved decoder witness is expected to pass against the repaired decoder.
- [Live tests](pkg/sdk-core/tests/integ_tests) restart workers, replay saved histories and ensure changed decisions fail.

## Package layout and scope

The [workspace](workspace.blood) uses the Blood `pkg/` convention. [Client](pkg/client/src), [workflow](pkg/workflow/src), [SDK](pkg/sdk/src), [core](pkg/sdk-core/src), [common](pkg/common/src) and [protocol](pkg/protos/src) sources share the [temporal package](pkg/package.blood). The [generator](pkg/macros/src/temporal-gen) reads compiler signatures. Generic [ProtoJSON](pkg/protojson), [well-known types](pkg/wellknown) and [mTLS](pkg/grpcmtls) have separate manifests.

This is an experimental SDK. Blood checks declared effects and ownership. Replay is still required to catch changes in workflow decisions. The sticky cache stores histories and reconstructs state. Local work is sequential, and cancellation is cooperative. Generated results use JSON. The external storage example uses a loopback store. Scoped mTLS clients do not configure the worker pool. The suite covers selected Rust behavior and does not certify production or Temporal Cloud compatibility.
