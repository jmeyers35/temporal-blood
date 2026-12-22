# Activity race verification

Run the model tests with Blood 0.0.19 at the workspace root.

```sh
BLOOD_NO_VERDICT_CACHE=1 blood test sdk/model_tests.blood --engine native --show-output
```

All three tests passed on compiler `54f5e63e`. The positive checks require `verify.Proof.Proved`. A truncated search, sampled result, or unknown verdict fails the test.

| Check | States | Legal transitions | Result |
| --- | ---: | ---: | --- |
| Safety | 45 | 231 | Proved |
| Liveness under weak fairness | 45 | 231 | Proved |
| SDK conformance after reset | 45 | 231 | Proved |
| SDK refinement across concrete histories | 230 | 916 | Proved |

## Scope

The model starts with two scheduled activities. Each can be pending, awaiting a cancellation record, awaiting the result after that record, successful, failed, or canceled. An activity may succeed or fail even after a cancellation request. The model names the first terminal activity as the winner. Replays and repeated cancellation requests can occur indefinitely.

The safety invariant requires the race to suspend exactly when neither activity has finished. A winner must have finished. The tests also require both possible winners when both activities end in cancellation.

Liveness assumes weak fairness for each activity. If a terminal event stays enabled, the environment eventually delivers one. Under that assumption the race eventually has a winner, and both waits eventually resolve after a winner appears. Without fairness, the verifier finds an infinite execution with no winner.

## What reaches the SDK

The adapter replays protobuf histories with fixed schedule IDs 5 and 6. It calls `Workflow.start_activity`, `cancel`, `race`, and `wait`. It compares both outcomes, the winner, and the number and targets of outgoing cancellation commands. Every requested cancellation runs twice to test idempotence. The fixture permits a cancellation record only after a request and a canceled outcome only after that record. It sends duplicate success and failure events to the SDK and requires `DataLoss`.

Conformance resets the adapter and replays a shortest path to each source state before trying each action. There are 36 pairs of phases, plus nine additional states because either activity can win when both finish. The verifier also tries 108 illegal duplicate completions outside the legal transition count.

Refinement retains the ordered event bytes and both cancellation intents. It checks all reachable combinations, including different prefixes that lead to the same model state. The greatest shortest distance from reset is six actions. Neither search sets a depth or state cutoff.

The proof covers this two-activity protocol and its fixed inputs. It makes no claim about server scheduling, network delivery, arbitrary payloads, or workflows with more activities.

## Mutation evidence

The verifier must report `ConformDrift` for each deliberate fault in the workflow adapter. Reversing the race handles and dropping a cancellation each produce a one-action witness. Preferring the first scheduled activity when both have finished produces a two-action witness. The unfair liveness check must report `Liveness`.
