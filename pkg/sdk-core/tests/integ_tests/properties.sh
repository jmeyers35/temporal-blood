#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
export BLOOD_NO_VERDICT_CACHE=1
tests=pkg/sdk-core/tests
blood test "$tests"/{close,slots,model,updates,handlers,race_property,local,pool_model,linearizable}_tests.blood \
    pkg/grpcmtls/tests/{channel,channel_model,native}_tests.blood \
    pkg/sdk/examples/shop/counter_tests.blood --engine native
blood test pkg/sdk-core/tests/wire_property_tests.blood -k "wire truncation" --engine vm --fuzz "${FUZZ_CASES:-256}"
echo "Replaying a witness from a deliberately broken decoder. The restored code must pass."
blood test --engine vm --replay 'bt1_45_temporal.wire truncation never yields a value_0_0_0_1'
