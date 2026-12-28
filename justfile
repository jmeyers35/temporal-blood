set shell := ["bash", "-euo", "pipefail", "-c"]
set positional-arguments

export BLOOD_TOOLCHAIN := env("BLOOD_TOOLCHAIN", "0.0.22")
home := env("HOME", "")
export PATH := env("PATH") + if home == "" { "" } else { ":" + home + "/.local/bin:" + home + "/.cargo/bin" }

_default:
    @just --list

# Run the main CI suite, including formal checks when TLC is installed.
verify: checks consumer _if-tlc live

# Run the main CI suite with Docker parity and the pinned upstream features.
verify-all: verify parity features

# Run workspace checks, compile-fail tests, native replay and TLC.
offline: checks trybuild replay formal

# Run workspace checks shared by CI and the verification skill.
checks: lint test properties history

# Check a workflow package and run a native mTLS consumer against the current commit.
consumer:
    etc/verify-consumer

# Check parity links, type-check the workspace and lint Blood sources.
lint:
    mkdir -p bin
    python3 pkg/sdk-core/tests/check_parity.py
    blood check
    find pkg features-blood -type f -name '*.blood' ! -name package.blood -print0 | xargs -0 blood lint

# Run Blood tests for the workspace or the supplied paths and flags.
test *args:
    blood test "$@"

# Run native properties, VM fuzzing and the saved decoder witness.
properties:
    pkg/sdk-core/tests/integ_tests/properties.sh

# Test history comparisons.
history:
    python3 pkg/sdk-core/tests/test_history.py

# Check history comparisons and native replay fixtures.
replay: history
    blood test pkg/sdk-core/tests/{close,event_groups,handlers,updates,model}_tests.blood --engine native

# Check valid and invalid workflow, registry and client code.
trybuild:
    pkg/sdk-core/tests/workflows_trybuild/check

_if-tlc:
    @if command -v tlc >/dev/null; then just formal; else echo "Skipping formal verification (tlc not found)."; fi

# Check all three TLC models and validate traces when Blood is installed.
formal:
    #!/usr/bin/env bash
    set -euo pipefail
    scratch=$(mktemp -d /tmp/temporal-blood-tlc.XXXXXXXX)
    trap 'rm -rf -- "$scratch"' EXIT
    cp formal/tla/*.{tla,cfg} "$scratch/"
    (
        cd "$scratch"
        for spec in Replay Handlers StickyWorker; do
            echo "Checking $spec"
            tlc -workers 1 -seed 1 -fp 0 -metadir "$scratch/$spec-states" -config "$spec.cfg" "$spec.tla"
        done
    )
    if command -v blood >/dev/null; then
        just formal-traces
    else
        echo 'Skipping Blood trace validation (blood not found).'
    fi

# Validate native Blood traces against TLC.
formal-traces:
    etc/verify-formal-traces

# Start a fresh Temporal dev server and run the live suite.
live:
    etc/verify-live

# Run the pinned upstream feature suite or selected paths.
features *args:
    etc/features-driver "$@"

# Run cross-SDK tests with Testcontainers.
parity:
    etc/verify-parity

# Compare selected Blood and Rust workflows or replay exported pairs.
pairs *args:
    python3 pkg/sdk-core/tests/parity.py "$@"

# Run generated parity cases against an existing dev server.
generated port:
    bash pkg/sdk-core/tests/integ_tests/generated.sh "$1"

# Run one isolated verification action using the skill's RUN directory.
skill action:
    .agents/skills/verify-temporal-blood/scripts/verify.sh "$1"
