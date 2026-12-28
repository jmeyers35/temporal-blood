# Temporal Blood SDK

Write Temporal workflows and activities in [Blood](https://github.com/anomalyco/blood). This SDK is experimental.

You need [Blood 0.0.22](https://github.com/anomalyco/blood/releases/tag/v0.0.22), Clang, and a Temporal Server. The [Temporal CLI](https://github.com/temporalio/cli/releases) includes a local development server.

See the [Rust SDK 1.4.0 comparison](docs/parity.md) for coverage and [limits on AWS Lambda and WebAssembly](docs/parity.md#remaining-gaps).

## Quick start

The [hello example](pkg/sdk/examples/hello/) runs a workflow that greets someone by name.

### Activities

```rust
@derive(temporal.activity)
pub fn greet(name: str) -> str {
	"Hello, $name!"
}
```

### Workflows

The last argument to `greet.call` sets a 10-second start-to-close timeout.

```rust
@derive(temporal.workflow)
pub fn GreetingWorkflow(mut wf: temporal.WorkflowContext, name: str) -> str fails { temporal.WorkflowError } {
	greet.call(mut wf, name, 10)?
}
```

Temporal records the function names `GreetingWorkflow` and `greet` in the workflow history.

### Run a worker

The [worker](pkg/sdk/examples/hello/main.blood) polls the `greetings` task queue and runs the activity through the generated `greet.remote` callback.

```rust
let options = temporal.WorkerOptions.local(7233, "greetings")
let registered = temporal.register(GreetingWorkflow.Registry {})
registered.worker(options, greet.remote, temporal.unknown_local_activity)?
```

For [mutual TLS](docs/reference.md#tls-and-client-certificates), use `registered.run_with_profile`.

### Start a workflow

Start the workflow on the worker's queue. Call `get_result` to wait for the greeting.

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

For integration tests, use a [temporary CLI server](docs/reference.md#local-workflow-tests).

## Use the SDK in another project

Add `temporal` to your application's `package.blood`. Blood resolves `grpcmtls`, `protojson`, `wellknown`, and `wasmtime` from the same commit. Your project must grant transitive dependencies their capabilities and FFI access. Blood ignores grants in fetched packages.

If your app is a nested workspace member, put the `grants` block in the root `workspace.blood`.

```rust
Package {
	name: "app"
	caps: [.Clock, .Env, .Fs, .Net, .Process, .Random, .Scheduler]
	deps: [
		Dep {
			name: "temporal"
			source: .Git {
				url: "https://github.com/jmeyers35/temporal-blood"
				rev: "9e085d85a4832e96462abe340bdc5fc35cb0e69f"
				path: "pkg"
			}
			allow_ffi: true
			caps: [.Clock, .Env, .Fs, .Net, .Process, .Random, .Scheduler]
		}
	]
	grants: [
		Grant { via: ["temporal", "grpc"], caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
		Grant { via: ["temporal", "grpcmtls"], caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler], allow_ffi: true }
		Grant { via: ["temporal", "http"], caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
		Grant { via: ["temporal", "http", "schedule"], caps: [.Clock] }
		Grant { via: ["temporal", "tls"], caps: [.Fs] }
		Grant { via: ["temporal", "http", "tls.io"], caps: [.Fs, .Net] }
		Grant { via: ["temporal", "wasmtime"], allow_ffi: true }
	]
}
```

For a local checkout, set `url` to `file:///absolute/path/to/temporal-blood` and `rev` to its commit. Export `BLOOD_PKG_ALLOW_LOCAL=1` so Blood accepts the local Git URL for sibling packages. Blood rejects `.Path` dependencies outside your workspace.

```sh
blood pkg lock
blood pkg fetch
blood check
```

Bare `blood lint` includes transitive dependencies. Lint your own files with `blood lint main.blood`. If you allow a rule in `blood-lint.json`, Blood also skips it in your code.

## Guides

- Register [workflows and activities](docs/reference.md#worker-registration) and add [signal, query, and update handlers](docs/reference.md#workflow-handlers).
- [Validate an update](pkg/sdk-core/tests/fixtures/approval/workflows.blood) or [intercept workflow calls](pkg/sdk-core/tests/fixtures/parity/main.blood).
- Use [typed handles](docs/reference.md#client-handles) to call a running workflow. Load connection settings from [client profiles](docs/reference.md#client-profiles).
- Configure [activity cancellation and rate limits](docs/reference.md#activity-dispatch), [save progress with heartbeats](pkg/sdk/examples/activity_heartbeating/main.blood), or [tune worker slots](pkg/sdk/examples/worker_tuning/main.blood).
- [Replay saved histories](docs/reference.md#history-compatibility) before deploying workflow changes.
- Check the limits on [Lambda shutdown](docs/reference.md#lambda-shutdown) and [WebAssembly workflows](pkg/wasmtime/README.md).

## Examples

- [Counter](pkg/sdk/examples/shop/workflows.blood) changes the count on signals and updates. A query reads the count.
- [Approval](pkg/sdk-core/tests/fixtures/approval/main.blood) shows how to query a workflow and send an update.

Browse [all examples](pkg/sdk/examples/) or see the [SDK reference](docs/reference.md).

## Development

Install [just](https://github.com/casey/just) and run `blood pkg fetch`. Run `just` to list the [checks](justfile).

- `just checks` runs lint, workspace tests, property tests, and history comparisons.
- `just consumer` checks an external app against the current Git commit and lints the app and all five SDK packages.
- `just offline` runs `just checks` plus compile-fail tests, native replay, and [TLC checks](.agents/skills/formal-verify-temporal-blood/SKILL.md).
- `just verify` runs the main CI suite with a fresh Temporal server and includes TLC when installed.
- `just features` checks [upstream feature coverage](features-blood/README.md) and runs the Blood ports with replay.
- `just verify-all` adds `just features` and [Docker parity](docs/parity.md#run-the-tests) to `just verify`.
