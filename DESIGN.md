# Choosing a workflow API for Blood

The recommendation is [typed methods and a generated registry](AUTHORING.md). Keep the low-level workflow, activity and worker APIs for hand-written dispatch, dynamic protocols, custom execution and testing. The generator is optional build tooling. It uses the compiler’s public signature index and never rewrites a method body.

## Start from application code

These are the actual example sources reviewed. Each SDK gives the workflow a deterministic place to wait and a way to run effectful work elsewhere. They differ in who owns state and how the worker discovers code.

| SDK | Stateful workflow | Activities and concurrency |
| --- | --- | --- |
| Rust 1.4.0 | [Counter](https://github.com/temporalio/sdk-rust/blob/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6/crates/sdk/examples/message_passing/workflows.rs) uses typed methods, a state predicate, read-only queries and a separate update validator. | [Examples](https://github.com/temporalio/sdk-rust/tree/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6/crates/sdk/examples) use context operations and futures. |
| Go | [Cluster manager](https://github.com/temporalio/samples-go/blob/75ab4f1c6bfb0a3d2d7aac7e9c2c2f91a54f954b/safe_message_handler/workflow.go) registers handlers on instance state and waits on conditions. | [Hello](https://github.com/temporalio/samples-go/blob/75ab4f1c6bfb0a3d2d7aac7e9c2c2f91a54f954b/helloworld/helloworld.go) and [parent](https://github.com/temporalio/samples-go/blob/75ab4f1c6bfb0a3d2d7aac7e9c2c2f91a54f954b/child-workflow/parent_workflow.go) pass functions and resolve futures. |
| TypeScript | [Message passing](https://github.com/temporalio/samples-typescript/blob/aa9957ad2be8955df864ab66f3cd9910fbb1e6ba/message-passing/introduction/src/workflows.ts) uses typed definitions, closures, validators and a condition. | [Hello](https://github.com/temporalio/samples-typescript/blob/aa9957ad2be8955df864ab66f3cd9910fbb1e6ba/hello-world/src/workflows.ts) uses a typed proxy. [Children](https://github.com/temporalio/samples-typescript/blob/aa9957ad2be8955df864ab66f3cd9910fbb1e6ba/child-workflows/src/workflows.ts) are ordinary awaitable calls. |
| Java | [HelloUpdate](https://github.com/temporalio/samples-java/blob/016353cc6031f57a1c227013b0961f2d8ec45fbe/core/src/main/java/io/temporal/samples/hello/HelloUpdate.java) annotates an interface and keeps mutable state in its implementation. | [Timer cancellation](https://github.com/temporalio/samples-java/blob/016353cc6031f57a1c227013b0961f2d8ec45fbe/core/src/main/java/io/temporal/samples/hello/HelloCancellationScopeWithTimer.java) combines typed stubs, a promise and a cancellation scope. |
| Python | [Greeting](https://github.com/temporalio/samples-python/blob/54c984d4dc8456d29ced8c65304a61e0e4e6b41d/message_passing/introduction/workflows.py) decorates instance methods and waits for approval. | [Activity](https://github.com/temporalio/samples-python/blob/54c984d4dc8456d29ced8c65304a61e0e4e6b41d/hello/hello_activity.py) and [child](https://github.com/temporalio/samples-python/blob/54c984d4dc8456d29ced8c65304a61e0e4e6b41d/hello/hello_child_workflow.py) calls use typed function references. |

In all five, scheduling an activity records intent. Executing the activity can use the outside world. The common API contract is a typed entry point, replayable waits, a state boundary, a one-way signal, a read-only query, a validated request with a result, and explicit cancellation.

## What Blood can express

Blood 0.0.19 compiles named functions, trailing closures, service layers and user-defined derives. The [HTTP route deriver](https://github.com/anomalyco/blood/blob/2d107f137191b2c89b36998034017627a48fbf34/pkg/http/app/route.blood) adapts a single function. The [HTTP API deriver](https://github.com/anomalyco/blood/blob/2d107f137191b2c89b36998034017627a48fbf34/pkg/http/app/derive_api.blood) starts from a service with an explicit list of operations. A workflow state struct has no such list. The [compiler probes](COMPILER.md) establish where this matters.

Blood requires explicit service and failure rows. The chosen API retains `?` and `fails { temporal.WorkflowError }`. Removing those would hide a control-flow boundary from Blood readers. The SDK retains the reason for a blocked workflow separately. Even a broad catch cannot turn an incomplete timer into a completed run.

## Compiled alternatives

The [historical comparison](https://github.com/jmeyers35/temporal-blood/tree/17531af54857fd368d3db1b179b9b0e515ec85b6) ran both prototypes in disposable copies of the SDK. Run `scripts/verify-shop PORT` for the generated design against a development server. The experiments cover the same behaviors with different fixture values. The first two use synthetic histories. The third also runs against real server histories.

| Scenario | [Library functions and traits](https://github.com/jmeyers35/temporal-blood/blob/17531af54857fd368d3db1b179b9b0e515ec85b6/experiments/typed/typed_tests.blood) | [Native derives](https://github.com/jmeyers35/temporal-blood/blob/17531af54857fd368d3db1b179b9b0e515ec85b6/experiments/derive/author_tests.blood) | [Generated methods](examples/shop/workflows.blood) |
| --- | --- | --- | --- |
| Activity and sleep | A constant `Action<str, i64>` infers the call result. The run method still lists three failure types. | `@derive(RunWorkflow)` decodes input, but the body still uses low-level activity types and errors. | `LookupPrice.call(mut wf, item, 15)?` and `wf.sleep(1)?`. The activity declaration supplies the input and output types. |
| Signals, query, update and wait | A generic builder registers closures with strings. Each handler can infer state. Some callbacks need explicit `move` binders. | Handler annotations work. The method list still has to name generated functions explicitly and update validation is inline. | Methods declare the role, mutability and validation separately. `Counter.wait_until` supplies a typed snapshot and predicates need no type arguments. |
| Child, timer and cancellation | A `Flow<I, O>` token types the child and registration. A separate dispatcher binds them. | The derived adapter can choose either race winner and cancel the loser. It needs a stored callback and result wrapper. | `Review.start_child` infers the result from `Review.run`. Both branches run through the same context and replay code. |

| Evaluation | Library | Derive | Generated |
| --- | --- | --- | --- |
| Readability and runtime knowledge | Familiar callbacks, but the author sees executor failure types and an explicit dispatcher. | Familiar annotations. Callback names, ownership and adapter types leak through registration. | Normal Blood methods, one workflow failure type, one worker call. |
| Boilerplate | Typed constants and separate handler registration. | Generated wrappers plus an explicit function list. | Empty registry type, source selection and a generated file. |
| Inference and discovery | Good inference from typed tokens. Methods live on a builder. | Per-function types are available, but generated names must be known. | Activity and child methods appear as source in the package. Editors see changes after regeneration. |
| Diagnostics | Compilation refuses mismatched arguments and results. A callback inside a trait implementation can hit an unsupported closure diagnostic. | Duplicate generated names and attribute arity errors occur during derive expansion. | The generator rejects role and borrow errors. Blood rejects bad call arguments and effects at the source. A stale binding can produce an error in generated code. |
| Refactoring | Reusing a token keeps callers typed. Wire strings can drift. | Renaming a method changes generated names. Two owners can collide. | Regeneration updates bindings. A wire rename still needs compatibility planning. |

The generated registry uses a JSON value to unify different return types on one queue. This currently costs an encode and parse before the final payload encoding. Long histories are rebuilt from the start. Waiting across many tasks can visit the same inbox prefix repeatedly. These costs follow from the implementation. They have not been benchmarked. The earlier worker benchmark used the original worker and should not be used to estimate this API’s overhead.

## Behavior that settled the design

An early prototype folded all future signals before issuing the first command. A signal that changed a delay rewrote the duration of a timer already recorded by Temporal. The final design associates messages with workflow tasks. A state read sees only the current prefix. The reminder test changes the delay from 2 to 50, restarts the worker, observes the original two-second timer and returns 50. The counter test also checks a rejected update, an unknown signal and a query after completion.

Explicit wire aliases, alternative naming conventions and a compiler-native attribute spelling are product choices left open. Existing protocols and low-level examples remain available.
