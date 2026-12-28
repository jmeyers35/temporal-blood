#!/usr/bin/env bash
set -euo pipefail

# Supply a port to skip server startup and replace the first build with a Python probe.
blood() {
    exec python3 -c 'if not __debug__: raise SystemExit("verify-live disabled Python assertions")'
}
export -f blood
PYTHONOPTIMIZE=1 etc/verify-live 18233

for verifier in pkg/sdk-core/tests/{otlp.py,integ_tests/mtls_harness.py}; do
    if output=$(python3 -I -S -O "$verifier" 2>&1) || [[ $output != *"requires Python assertions"* ]]; then
        echo "Expected $verifier to refuse optimized Python, got: $output" >&2
        exit 1
    fi
done
