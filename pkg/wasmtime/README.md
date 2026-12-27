# Run a WebAssembly workflow

Build the optional Wasmtime host from the repository root.

```sh
export CARGO_TARGET_DIR="$PWD/bin/wasm-target"
cargo build --locked --manifest-path pkg/wasmtime/host/Cargo.toml
export LIBRARY_PATH="$CARGO_TARGET_DIR/debug"
```

Link [`temporal_wasmtime`](../sdk-core/tests/fixtures/wasmdemo/package.blood) and provide `wasmtime.Native` and `std.tasks.PoolTasks` at the [worker entry point](../sdk-core/tests/fixtures/wasmdemo/main.blood). At runtime, add the library directory to `DYLD_LIBRARY_PATH` on macOS or `LD_LIBRARY_PATH` on Linux.

Pass the namespace and trusted component bytes to `temporal.with_wasm_workflows`. Each registration processes one task at a time and replays prior activations in a fresh guest.

Use `temporal.Arguments` as the worker's output type. For queries and updates, use the same handler for workflows and messages.

```blood
let _ = client.work_with_messages<temporal.Arguments, temporal.WasmWorkflows, temporal.WasmWorkflows>(
    queue, handler, handler
)?
```

Use `Client.work_once` for workflows that only need signals. For offline replay, pass the same handler to `temporal.replay_history`.

## Guest capabilities and limits

The host uses the [Temporal SDK 1.4.0 workflow interface](https://github.com/temporalio/sdk-rust/tree/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6/crates/sdk/wit). Guests can schedule timers and remote activities, receive signals, answer queries, and validate updates. Handlers can wait across activations. The host supports patch markers and current details. Guest random streams use Core's run ID seed.

Guests receive the workflow ID, start time, execution timeout, arguments, headers, memo, search attributes, and task queue. Activations include signal, query, and update headers. Guests lack the retry policy and root execution.

The host does not support child workflows, local activities, guest cancellation commands, or continue-as-new. It limits each guest memory to 64 MiB, each instance to 100 million fuel units, and each activation reply to 2 MiB.

## Test replay

Install the Rust `wasm32-unknown-unknown` target and run `WASM_TEST=1 just parity`. The [live test](../sdk-core/tests/integ_tests/wasm.sh) runs a [Rust guest](../sdk-core/tests/fixtures/wasmdemo/guest/src/lib.rs) and replays its history in Blood and Rust.
