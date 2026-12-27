# Live Temporal worker

Run real workers on an empty dev server and recover a workflow after a replay mismatch.

## Sub-features

- `live-server` boots and checks a loopback Temporal cluster.
- `live-quote` retries a start, changes a worker timeout, then restores the worker.
- `live-client` covers signals, cancellation, failures, and CLI interaction.

## How to get to it (user POV)

Run `just verify` for the main CI suite or `just live` for the worker tests alone. Both start a fresh server on loopback and stop it on exit. Set `TEMPORAL_TEST_PORT` to change the default port of 18233. Set `MTLS_TEST=1` or `WASM_TEST=1` to include the optional tests.

## Driving it with the Temporal CLI

Preconditions include the integration clone and `record_integration` from the skill, a free port, Temporal CLI, jq, uuidgen, and Cargo with the Rust build dependencies. Both entry points also require `nc` for `codec.sh` and `uv` for `integ_tests/slots.sh`. The slots test starts the OTLP collector `otlp.py` with `uv run --script`, which needs Python 3.10+ and access to `opentelemetry-proto`.

- Run `record_integration live just verify`. The launcher waits for the server banner and checks cluster health before testing workers.
- For a live-only rerun, use `record_integration live-only env TEMPORAL_TEST_PORT=18234 TEMPORAL_SERVER_LOG="$RUN/server.log" just live`.
- Require the PASS lines for changed timeout recovery and the official CLI result, then `exit=0` for the entire suite. The quote must return `tea costs 10` after the price changes to 99. The script checks the exported event order for one scheduled activity, a failed task, and a fired timer. The CLI approval must yield `approved deploy`.

## Gotchas

Missing `temporal` blocks the journey. Record `command -v temporal` and the failure. The offline prefix cannot prove live behavior. Never reuse a server with the fixed workflow IDs or `BloodAuditTenant` attribute. The launcher removes its temporary log on exit. The live-only command keeps the server log at `$RUN/server.log` for diagnosis.
