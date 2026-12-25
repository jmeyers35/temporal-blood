# Live Temporal worker

Run real workers on an empty dev server and recover a workflow after a replay mismatch.

## Sub-features

- `live-server` boots and checks a loopback Temporal cluster.
- `live-quote` retries a start, changes a worker timeout, then restores the worker.
- `live-client` covers signals, cancellation, failures, and CLI interaction.

## How to get to it (user POV)

Use `etc/verify` for the full run. It calls `etc/verify-live` with the chosen port. Use the latter directly only on a fresh, dedicated server you started with the same settings.

## Driving it with the Temporal CLI

Preconditions include the integration clone and `record_integration` from the skill, a free port, Temporal CLI, jq, uuidgen, and Cargo with the Rust build dependencies. Both entry points also require `nc` for `codec.sh` and `uv` for `integ_tests/slots.sh`. The slots test starts the OTLP collector `otlp.py` with `uv run --script`, which needs Python 3.10+ and access to `opentelemetry-proto`.

- Run `record_integration live env TEMPORAL_TEST_PORT=18233 etc/verify`. Require the launcher to reach `Temporal Server:` and pass `temporal operator cluster health --address 127.0.0.1:18233` before worker tests.
- For a live-only rerun, start a fresh server from the root with the following Bash block. Wait for its own log and health check. The port must be free before launch.

```bash
(
    temporal server start-dev --headless --ip 127.0.0.1 --port 18234 \
        --dynamic-config-value history.enableChasm=true \
        --dynamic-config-value activity.enableStandalone=true >"$RUN/server.log" 2>&1 &
    pid=$!
    trap 'kill "$pid" 2>/dev/null || true; wait "$pid" || true' EXIT
    for i in {1..60}; do
        kill -0 "$pid"
        if grep -q 'Temporal Server:' "$RUN/server.log"; then break; fi
        sleep 0.25
    done
    grep -q 'Temporal Server:' "$RUN/server.log"
    record_integration health temporal operator cluster health --address 127.0.0.1:18234
    record_integration live-only etc/verify-live 18234
)
```

- Require the PASS lines for changed timeout recovery and the official CLI result, then `exit=0` for the entire suite. The quote must return `tea costs 10` after the price changes to 99. The script checks the exported event order for one scheduled activity, a failed task, and a fired timer. The CLI approval must yield `approved deploy`.

## Gotchas

Missing `temporal` blocks the journey. Record `command -v temporal` and the failure. The offline prefix cannot prove live behavior. Never reuse a server with the fixed workflow IDs or `BloodAuditTenant` attribute. The full launcher deletes its own server log. Use the live-only recipe to retain that log.
