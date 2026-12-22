# Compiler proposal for workflow derives

Blood 0.0.19 supports user-defined derives. Three small experiments explain why the SDK currently generates a registry as ordinary Blood source. No compiler changes are required to use the SDK.

## Reproduce

The [original comparison](https://github.com/jmeyers35/temporal-blood/tree/17531af54857fd368d3db1b179b9b0e515ec85b6) used a scratch package named `probe`. To run one probe alone, copy its text into `probe.blood` next to a `package.blood` containing `Package { name: "probe" }`, then run `blood run probe.main`.

1. [Struct schema](https://github.com/jmeyers35/temporal-blood/blob/17531af54857fd368d3db1b179b9b0e515ec85b6/experiments/compiler/plain.txt). A derive prints every definition in its schema. With a sibling `Counter.run` method, the output was `[probe.Counter/Counter][probe.Workflow/Workflow]`. The method was absent.
2. [Explicit hook](https://github.com/jmeyers35/temporal-blood/blob/17531af54857fd368d3db1b179b9b0e515ec85b6/experiments/compiler/hook.txt). `@Workflow(run: Counter.run)` successfully passes a definition through `std.meta.AttrValue.Fn`. The generated call returns 42. This works when the trait already declares the operation with a matching signature.
3. [Two owners](https://github.com/jmeyers35/temporal-blood/blob/17531af54857fd368d3db1b179b9b0e515ec85b6/experiments/compiler/collision.txt). Applying a function derive to `Counter.run` and `Other.run` in one namespace produced `duplicate_definition: probe.Run_for_run`. [An undeclared attribute](https://github.com/jmeyers35/temporal-blood/blob/17531af54857fd368d3db1b179b9b0e515ec85b6/experiments/compiler/unknown.txt) produced `unbound_name`. The literal `self` is reserved, so the examples name the receiver `counter`.

A separate [callback probe](https://github.com/jmeyers35/temporal-blood/blob/17531af54857fd368d3db1b179b9b0e515ec85b6/experiments/compiler/effect-repro.blood) confirms that a named effectful function passed as an unused closure still requires its service. A function pointer to the same handler fails with `second_class_closure`. The SDK keeps the function on the worker side. Only the typed scheduling call appears in the workflow.

## Proposed capability

Allow an opt-in derive to enumerate explicitly marked companion methods of its target within the same package. Provide each method’s owner-qualified identity, parameter conventions, return type, effects, failures, attributes and source location. Give generated items names scoped to the owner. Track those signatures as incremental dependencies, including additions, removals and renames.

A compiler test should derive two unrelated workflow types with a method named `run`, rename a signal, remove an update and add a host effect to a query. The first two workflows should coexist. The stale handlers should disappear, and the query should fail at its declaration. Retain normal ownership and service checks on generated calls.

The choice of attribute spelling is independent of this capability. The current code uses `@derive(Copy)` only for regular Blood copy semantics. It does not simulate compiler annotations with comments or preprocess workflow bodies.
