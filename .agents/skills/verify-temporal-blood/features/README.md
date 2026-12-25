# Temporal Blood verification map

Start with [Launch and Doctor](../SKILL.md) in Bash. Use the same `$RUN` and `$v` throughout one journey. Start a new run for a second server. Never use a shared cluster.

| Feature | Entry points | What proves it |
| --- | --- | --- |
| [Offline SDK](offline.md) | Blood, Python, workflow derives | Passing tests and expected compiler errors |
| [External consumer](consumer.md) | Git package, grants, test workflow | Denied grant, pinned dependency, approved review |
| [History replay](replay.md) | Python comparison and Blood replay | Drift rejected and matching histories accepted |
| [Live worker](live.md) | `etc/verify`, `etc/verify-live` | Recovery, CLI result, worker suite |
| [Cross-SDK parity](parity.md) | `etc/verify-parity`, paired replay | Matching histories and upgrade |

Capture each requested path with its command, result, and side effects. Label failures and skips separately. Follow Cleanup after each attempt. Add a map entry when a new public path needs different evidence.
