# Temporal Blood verification map

Start with [Launch and Doctor](../SKILL.md) in Bash. Use the same `$RUN` throughout one journey. Start a new run for a second server. Never use a shared cluster.

| Feature | Entry points | What proves it |
| --- | --- | --- |
| [Offline SDK](offline.md) | `just skill offline` | Passing tests and expected compiler errors |
| [External consumer](consumer.md) | `just skill consumer` | Denied grant, pinned dependency, approved review |
| [History replay](replay.md) | `just skill replay` | Drift rejected and matching histories accepted |
| [Live worker](live.md) | `just verify`, `just live` | Recovery, CLI result, worker suite |
| [Cross-SDK parity](parity.md) | `just parity`, `just pairs` | Matching histories and observations, replay in both directions |

Capture each requested path with its command, result, and side effects. Label failures and skips separately. Follow Cleanup after each attempt. Add a map entry when a new public path needs different evidence.
