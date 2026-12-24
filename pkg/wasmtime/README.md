# Run a WebAssembly workflow

Build the optional Wasmtime host from the repository root.

```sh
export CARGO_TARGET_DIR="$PWD/bin/wasm-target"
cargo build --locked --manifest-path pkg/wasmtime/host/Cargo.toml
export LIBRARY_PATH="$CARGO_TARGET_DIR/debug"
```

Link your Blood entry point with `temporal_wasmtime` and provide `wasmtime.Native` at the root. See the [package](../sdk-core/tests/fixtures/wasmdemo/package.blood) and [worker](../sdk-core/tests/fixtures/wasmdemo/main.blood). Add the library directory to `DYLD_LIBRARY_PATH` on macOS or `LD_LIBRARY_PATH` on Linux when you run your worker.

Call `temporal.with_wasm_workflows` with the namespace and component bytes. Each registration processes one task at a time. The worker creates a fresh guest for each task and replays prior activations. Use `temporal.Arguments` as the workflow output type.

For queries and updates, pass the handler as both arguments to `Client.work_with_messages`.

```blood
let _ = client.work_with_messages<temporal.Arguments, temporal.WasmWorkflows, temporal.WasmWorkflows>(
    queue, handler, handler
)?
```

Use `Client.work_once` for workflows that only need signals. Use `temporal.replay_history` with the same handler for offline replay.

The host uses the [Temporal SDK 1.4.0 workflow interface](https://github.com/temporalio/sdk-rust/tree/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6/crates/sdk/wit). Trusted components can schedule timers and remote activities, receive signals, answer queries, and run updates with validators. A handler can wait for a later activation. The host accepts patch markers and current details. It uses Core's run ID seed for the guest's random streams. Initialization includes the workflow ID, start time, execution timeout, arguments, headers, memo, search attributes and task queue. Activations carry the headers of the signal, query or update.

Child workflows, local activities, guest cancellation commands, and continue-as-new remain unsupported. Start metadata such as the retry policy and root execution is unavailable. Each guest memory has a 64 MiB limit. Each instance has 100 million units of Wasmtime fuel. A complete activation reply must fit in 2 MiB.

Install the Rust `wasm32-unknown-unknown` target and run `WASM_TEST=1 etc/verify-parity`. The [live test](../sdk-core/tests/integ_tests/wasm.sh) checks a [Rust guest](../sdk-core/tests/fixtures/wasmdemo/guest/src/lib.rs) against recorded Temporal events. Blood and the Rust SDK replay the same history. Blood also rejects a component without the Temporal exports, a changed activity, and a changed result.
