# Temporal Rust SDK comparison

Reference implementation [temporalio-sdk 1.4.0](https://docs.rs/temporalio-sdk/1.4.0/temporalio_sdk/) at [7b3b3f4](https://github.com/temporalio/sdk-rust/tree/7b3b3f47bfa49240a5bb07ed328ab277860ad3f6/crates/sdk/examples). Blood calls Temporal gRPC directly. Rust is an optional interoperability test dependency.

This is an experimental SDK. The table tracks behavior exercised by the examples. It does not establish complete API equivalence to Rust or production compatibility.

| Area | Blood coverage | Remaining differences |
| --- | --- | --- |
| [Workflow authoring](AUTHORING.md) | Typed inputs, activity and child calls, state snapshots, predicates, synchronous handlers, effect and borrow checks | Generation step, synchronous updates, no general async handler scheduling. One JSON input and result. |
| [Clients](client.md) | Start options, current and pinned handles, result chains, query, signal, cancel, terminate, update handles, signal/update with start, paged history and visibility | No eager start, links, general versioning overrides or per-call RPC options. |
| [Execution](runtime.md) | Concurrent activities and timers, first completion, cancellation, children, external signals and cancellation, continue-as-new, retry policies | Whole-second workflow durations. Explicit child IDs and a Blood-specific marker for same-task cancellation. No user cleanup callback on workflow cancellation. |
| [Workflow context](examples/audit/main.blood) | Recorded time, seeded randomness, identity, headers, patch markers, memo and search upserts | The seeded stream is specific to Blood. No guarantee of cross-language replay or support for every Rust version marker. |
| [Workers](worker.md) | Fixed concurrent slots, independent poll limits, backoff, observer events, SIGTERM drain | No sticky cache, resource tuner, deployment ramping or equivalent tracing and metrics exporters. |
| [Activities](activity.md) | Heartbeats, checkpoint recovery, retries, cancellation, asynchronous completion, interceptors and standalone activities | Heartbeats are explicit. Standalone tests require server flags. |
| [Local activities](local.md) | Success and failure markers, retry, restart, no remote task | Sequential execution, cooperative timeout checks, no long retry timer or workflow-task extension. |
| [Schedules](schedule.md) | Calendar and interval rules, cron, list, describe, conflict-aware update, pause, trigger, backfill and delete | Explicit updates and whole seconds. |
| [Nexus](nexus.md) | Synchronous and workflow-backed operations, headers, callback completion, failure and cancellation | Manual worker dispatch, no automatic external HTTP callback delivery or deadline monitor. Split timeouts need newer server testing. |
| [Replay](sdk/replayer.blood) | Offline decisions from protobuf event bytes, outcomes and terminal result checks. Negative test changes a result. | Full-history reconstruction, no CLI JSON importer, incomplete comparison of server defaults and failure details. Terminated and timed-out histories lack a workflow close decision. |
| [Transport](sdk/connection.blood) | Local cleartext, DNS, TLS roots, authorization metadata and deadlines | The live suite uses loopback cleartext. TLS paths are pre-alpha and unaudited. No mTLS or cloud certification. |
| Data conversion | Inline `json/plain`, structured payload fields and a separate [protobuf Any package](packages/wellknown) | No general codec chain, external storage, binary payload converter, or multiple positional arguments. |

The [interoperability test](scripts/verify-rust) exercises typed message passing in both directions. It does not prove that an existing Rust workflow history can migrate to Blood. Deploy each workflow on its own compatible task queue and verify its recorded histories before changing code.

See [verification](VERIFICATION.md) for evidence and reproducible commands. The worker benchmark from the initial prototype predates these changes.
