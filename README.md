# Temporal Blood SDK

Write Temporal workflows and activities in [Blood](https://github.com/anomalyco/blood). This SDK is experimental.

You need [Blood 0.0.22](https://github.com/anomalyco/blood/releases/tag/v0.0.22), Clang, and a Temporal Server. The [Temporal CLI](https://github.com/temporalio/cli/releases) includes a local development server.

The [Rust SDK 1.4.0 comparison](docs/parity.md) covers 159 behaviors. Blood supports 157 as described. AWS Lambda and WebAssembly have partial support.

## Quick start

The [hello example](pkg/sdk/examples/hello/) runs a workflow that greets someone by name.

### Activities

Use `@derive(temporal.activity)` to make `greet` an activity.

```rust
@derive(temporal.activity)
pub fn greet(name: str) -> str {
	"Hello, $name!"
}
```

### Workflows

`GreetingWorkflow` calls `greet` with a 10-second start-to-close timeout and returns the greeting.

```rust
@derive(temporal.workflow)
pub fn GreetingWorkflow(mut wf: temporal.WorkflowContext, name: str) -> str fails { temporal.WorkflowError } {
	greet.call(mut wf, name, 10)?
}
```

Temporal records the function names `GreetingWorkflow` and `greet` in the workflow history.

### Run a worker

The [worker](pkg/sdk/examples/hello/main.blood) polls the `greetings` task queue. The SDK generates the `greet.remote` callback that runs the activity.

```rust
let options = temporal.WorkerOptions.local(7233, "greetings")
let registered = temporal.register(GreetingWorkflow.Registry {})
registered.worker(options, greet.remote, temporal.unknown_local_activity)?
```

For [mutual TLS](docs/reference.md#tls-and-client-certificates), configure a TLS connection with `client_tls` and use `registered.run_with_profile(options, stop, greet.remote, observe)`. This entry point requires `grpcmtls.Native` and OpenSSL. Ordinary workers keep their existing dependencies.

### Start a workflow

The client starts `GreetingWorkflow` on the same queue. `Client.start_workflow` returns a `WorkflowHandle<GreetingWorkflow.Registry, str>`. Call `get_result` to wait for the greeting.

```rust
let client = temporal.Client.connect_local(7233, "default", "hello-client")?
defer { client.close() }
let workflow = temporal.WorkflowDefinition<GreetingWorkflow.Registry, str, str> {
	name: "GreetingWorkflow"
}
let handle = client.start_workflow(workflow, "Ada", temporal.WorkflowStartOptions {
	workflow_id: "greeting-1"
	task_queue: "greetings"
})?
let result = handle.get_result(mut client)?
std.sys.Stdio.write_out("$result\n")?
```

### Run locally

Open three terminals at the repository root. Start the Temporal development server in the first.

```sh
temporal server start-dev --headless --ip 127.0.0.1 --port 7233
```

In the second terminal, build `hello` and start the worker.

```sh
blood pkg fetch
mkdir -p bin
blood build --dev hello.main -o bin/hello
bin/hello 7233 worker greetings
```

In the third terminal, run the client with a name.

```sh
bin/hello 7233 client greetings Ada
```

The client prints `Hello, Ada!`. Press Ctrl+C in the worker and server terminals to stop them.

### Testing

The [workflow test](pkg/sdk/examples/hello/hello_tests.blood) uses `temporal.test_workflow` to supply the activity result without a server.

```rust
test "GreetingWorkflow greets the supplied name" {
	let env = temporal.test_workflow(GreetingWorkflow.Registry {}, "GreetingWorkflow", "Ada")?
	assert env.activity_count("greet") == 1
	let name: str = env.activity_input(0)?
	assert name == "Ada"
	env.complete_activity(0, greet(name))?
	let result: str = env.result()?
	assert result == "Hello, Ada!"
}
```

```sh
just test pkg/sdk/examples/hello/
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

- [Hello](pkg/sdk/examples/hello/) runs one workflow and one activity.
- [Counter](pkg/sdk/examples/shop/workflows.blood) changes the count on signals and updates. A query reads the count.
- [Approval](pkg/sdk-core/tests/fixtures/approval/main.blood) shows how to query a workflow and send an update.

Browse [all examples](pkg/sdk/examples/) or see the [SDK reference](docs/reference.md).

## Development

Install [just](https://github.com/casey/just) and run `blood pkg fetch`. Run `just` to list the [checks](justfile).

- `just checks` runs lint, workspace tests, property tests, and history comparisons.
- `just offline` runs `just checks` plus compile-fail tests, native replay, and [TLC checks](.agents/skills/formal-verify-temporal-blood/SKILL.md).
- `just verify` runs the main CI suite with a fresh Temporal server and includes TLC when installed.
- `just features` checks [upstream feature coverage](features-blood/README.md) and runs the Blood ports with replay.
- `just verify-all` adds `just features` and [Docker parity](docs/parity.md#run-the-tests) to `just verify`.
