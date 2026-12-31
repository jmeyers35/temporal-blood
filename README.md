# Temporal Blood SDK

> [!WARNING]
> This SDK is a very experimental community project, not an official Temporal SDK. Do not use it in production.

Write Temporal workflows and activities in [Blood](https://github.com/anomalyco/blood). This SDK is experimental.

To run the quick start, you need [Blood 0.0.26](https://github.com/anomalyco/blood/releases/tag/v0.0.26), Clang, the OpenSSL 3 development libraries, and a Temporal Server. The [Temporal CLI](https://github.com/temporalio/cli/releases) includes a local development server.

See the [Rust SDK 1.4.0 comparison](docs/parity.md) for coverage and [limits on AWS Lambda and WebAssembly](docs/parity.md#remaining-gaps).

**Breaking change.** `@derive(temporal.workflow)` no longer generates `.start`. Switch to `@derive(temporal.workflow_client)` to keep `.start` and automatic conversion of transfer inputs and results. If you call [`client.start_workflow`](#start-a-workflow) directly, [convert transfer inputs and results explicitly](docs/reference.md#payloads-and-failures).

For heartbeat activities, replace `@derive(temporal.heartbeat_activity)` with `@derive(temporal.heartbeat_activity_client)` to keep `.remote`. Use one derive per function. Switching derives preserves the wire name and registration.

For each custom model used directly as an input or result, [declare its encoding](docs/reference.md#payloads-and-failures). Set `transfer: true` for a transfer model or `transfer: false` for ordinary serialization.

## Quick start

The [hello example](pkg/sdk/examples/hello/) runs a workflow that greets someone by name. On macOS with Homebrew, install `openssl@3` and run `export LIBRARY_PATH="$(brew --prefix openssl@3)/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"` before building.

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

For [mutual TLS](docs/reference.md#tls-and-client-certificates), replace the local connection in `options.connection` with TLS options that include a client certificate and key. The worker call stays the same.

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

For a remote server, pass the same [connection options](docs/reference.md#client-connections) to `Client.connect` that you use for `WorkerOptions.connection`.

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

Replace each `<commit>` in `package.blood` with the same full Git commit ID. Blood resolves `protojson`, `wellknown`, and `wasmtime` at that commit.

Blood ignores grants in fetched packages. If your app is a nested workspace member, put the `grants` block in the root `workspace.blood`.

### Workflow definition packages

Use `@derive(temporal.workflow)` to define, register, and replay workflows without a server. It generates `Registry`, its `temporal.Registry` implementation, and both child workflow helpers.

To [start a workflow](#start-a-workflow), pass a `temporal.WorkflowDefinition` with the function name to `client.start_workflow`. If the workflow uses transfer models, [convert them explicitly](docs/reference.md#payloads-and-failures).

Keep the SDK's transitive grants. Omit the local `ffi` declaration, the direct `grpcmtls` dependency, and the `grpcmtls.Native` provider.

```blood
Package {
	name: "app"
	caps: [.Clock, .Env, .Fs, .Net, .Process, .Random, .Scheduler]
	deps: [
		Dep {
			name: "temporal"
			source: .Git {
				url: "https://github.com/jmeyers35/temporal-blood"
				rev: "<commit>"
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

### Executable clients and workers

Add `temporal` and `grpcmtls` as direct dependencies. Remove the transitive grant for `grpcmtls`.

Declare `ffi: Ffi {}` in your app's `package.blood` for `temporal.workflow_client` or `temporal.heartbeat_activity_client`. Their generated helpers need `grpcmtls.Native` even if you never call them. The [SDK manifest](pkg/package.blood) also declares `ffi`.

Blood requires a direct dependency with `allow_ffi: true` to provide `grpcmtls.Native` in `main` or a test. Client calls and `close()` need this service even for cleartext. [grpcmtls](pkg/grpcmtls/package.blood) declares the OpenSSL link libraries. Your app can omit the `ssl` and `crypto` entries.

```blood
Package {
	name: "app"
	caps: [.Clock, .Env, .Fs, .Net, .Process, .Random, .Scheduler]
	ffi: Ffi {}
	deps: [
		Dep {
			name: "temporal"
			source: .Git {
				url: "https://github.com/jmeyers35/temporal-blood"
				rev: "<commit>"
				path: "pkg"
			}
			allow_ffi: true
			caps: [.Clock, .Env, .Fs, .Net, .Process, .Random, .Scheduler]
		}
		Dep {
			name: "grpcmtls"
			source: .Git {
				url: "https://github.com/jmeyers35/temporal-blood"
				rev: "<commit>"
				path: "pkg/grpcmtls"
			}
			allow_ffi: true
			caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler]
		}
	]
	grants: [
		Grant { via: ["temporal", "grpc"], caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
		Grant { via: ["temporal", "http"], caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
		Grant { via: ["temporal", "http", "schedule"], caps: [.Clock] }
		Grant { via: ["temporal", "tls"], caps: [.Fs] }
		Grant { via: ["temporal", "http", "tls.io"], caps: [.Fs, .Net] }
		Grant { via: ["temporal", "wasmtime"], allow_ffi: true }
	]
}
```

Provide the services in [`main`](pkg/sdk/examples/hello/main.blood). This client checks the local development server on port 7233.

```blood
namespace app

pub fn main() -> u8 {
	provide { std.sys.Host, std.tasks.PoolTasks, grpcmtls.Native } {
		let options = temporal.ConnectionOptions {
			host: "127.0.0.1"
			security: .Cleartext
			allow_private_ips: true
		}
		let client = temporal.Client.connect(options) ?? return 1
		defer { client.close() }
		client.check_connection() ?? return 1
		0
	}
}
```

### Fetch and check the package

For a local checkout, set each Git URL to `file:///absolute/path/to/temporal-blood` and each revision to the output of `git rev-parse HEAD` in that checkout. Export `BLOOD_PKG_ALLOW_LOCAL=1` so Blood accepts the local Git URL for sibling packages. Blood rejects `.Path` dependencies outside your workspace.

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

- `just checks` runs lint, workspace tests, property tests, and history comparisons. The native tests use the OpenSSL CLI to generate a temporary client identity.
- `just native-models` checks bounded SDK behavior and requires the models to catch injected faults.
- `just linearizable` checks recorded concurrent activity grants and history cache calls. Each run checks the schedules it observed.
- `just sanitizers` runs ASan, TSan, guard pages, and UBSan on Linux with Clang and its sanitizer runtimes. Use `just guard-underflow` to check the opposite allocation boundary.
- `just consumer` replays a workflow without local FFI, checks native permissions, and runs a native client and worker against the current Git commit.
- `just offline` runs `just checks` plus compile-fail tests, native replay, and [TLC checks](.agents/skills/formal-verify-temporal-blood/SKILL.md).
- `just verify` runs the main CI suite with a fresh Temporal server and includes TLC when installed. Use `MTLS_TEST=1 just verify` to include the Node.js proxy and TLS fixtures used in CI.
- `just features` checks [upstream feature coverage](features-blood/README.md) and runs the Blood ports with replay.
- `just verify-all` adds `just features` and [Docker parity](docs/parity.md#run-the-tests) to `just verify`.
