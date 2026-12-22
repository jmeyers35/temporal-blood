# Verification

`scripts/verify` builds the SDK and examples, checks generated files, tests compiler refusals and runs the server suite. Blood's `verify` package is locked as a test-only dependency. The optional Rust check uses Cargo, Rust 2024 edition support, and protoc. It builds the [Rust fixture](tests/rust/src/main.rs) from the lock file.

```sh
blood pkg fetch
BLOOD_NO_VERDICT_CACHE=1 FUZZ_CASES=1024 RUST_INTEROP=1 scripts/verify
scripts/verify-prototypes
```

Use `scripts/verify-properties` for the model and VM checks without a server. Run `blood test` too for all default properties. The two commands intentionally overlap. A passing seeded test and an exhaustive model check answer different questions.

## Exhaustive checks

| Check | Guarantee and boundary |
| --- | --- |
| [Two-activity state machine](verification-model.md) | 45 states and 231 transitions. Safety, fair liveness and SDK conformance require `Proved`. The adapter also tests 108 invalid duplicate completions. |
| [Concrete replay refinement](sdk/model_tests.blood) | 230 concrete states and 916 transitions. The adapter retains event ordering and cancellation intent. The entire reachable graph is explored for two fixed activities. |
| [Counter linearizability](examples/shop/counter_tests.blood) | Two four-call histories with an overlapping query, accepted update, rejected update and later query must linearize. A stale final read must produce a violation. These are constructed histories using the real handlers. |
| [JSON integer boundary](sdk/wire_property_tests.blood) | All 256 one-byte suffixes on four values. Only legal whitespace and non-overflowing valid decimal continuations succeed. |

The liveness result assumes weakly fair terminal event delivery. Mutation gates require counterexamples for starvation, reversed handles, scheduling bias, a missing cancellation and a lost update. A bound, an unknown result or a vacuous set of sampled trials cannot satisfy the model tests.

## Generated and adversarial inputs

- The [counter differential test](examples/shop/counter_tests.blood) checks every intermediate query against a reference reducer for 512 generated programs of up to 24 operations. It requires zero rejected and zero masked trials.
- [Race ordering](sdk/race_property_tests.blood) checks 1,024 generated event ID pairs plus zero, equal IDs, the signed boundary and the maximum ID. The [selector](sdk/workflow.blood) also carries a `requires` precondition and an `ensures` postcondition. These contracts are checked at runtime.
- [Wire properties](sdk/wire_property_tests.blood) draw 128 JSON records and 512 peer envelopes. Cases include reordered and duplicate fields, binary metadata, malformed tags, invalid UTF-8, oversized lengths, external references and unsupported codecs. A separate VM tape test feeds truncated frames to the decoder.
- [Compiler checks](scripts/compiler-checks) require specific diagnostics for undeclared host effects, direct catalog use, wrong activity input, mutation through a query borrow and double consumption of an activity task. [Prototype tests](scripts/verify-prototypes) also check function inference, failure rows and derive limitations.

During development, a deliberate change that returned a full frame for a one-byte truncation exposed a failure in fuzz case 54. Blood shrank it in 12 probes. `scripts/verify-properties` replays that exact `bt1_` witness against the restored code. The runner warns that the old failure now passes. This expected diagnostic reflects the removed mutation. The script checks the exit status.

## Live evidence

[The shop test](scripts/verify-shop) restarts the worker during a counter and during a quote, tests accepted and rejected updates, exercises both child race orders, records local activity markers, then runs a timer whose delay changes by signal. After stopping the worker it replays six saved histories with a function whose effects are limited to reading the file and printing diagnostics. [The audit test](scripts/verify-context) also proves a changed result is rejected. The low-level suite sends a changed timeout to a real server, observes a failed workflow task, then recovers with compatible code.

[The Rust test](scripts/verify-rust) pairs the Blood client with a Rust 1.4.0 worker and a Rust client with the generated Blood worker. This checks the actual wire protocol across implementations. Server tests do not establish exhaustive protocol compatibility or production readiness.
