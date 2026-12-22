#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected Temporal server port}
mkdir -p bin
pkg/macros/src/temporal-gen --check -o pkg/sdk/examples/deployment/registry.blood pkg/sdk/examples/deployment/workflows.blood
blood build --dev deployment.main -o bin/deployment
name=blood-deploy-$(uuidgen)
bin/deployment "$port" "$name" stable >bin/stable.log 2>&1 &
stable=$!
bin/deployment "$port" "$name" canary >bin/canary.log 2>&1 &
canary=$!
cleanup() {
    kill "$stable" "$canary" 2>/dev/null || true
    wait "$stable" "$canary" 2>/dev/null || true
}
trap cleanup EXIT
if ! bin/deployment "$port" "$name"; then
    cat bin/stable.log bin/canary.log >&2
    exit 1
fi
for label in current ramp pinned; do
    build=stable
    behavior=VERSIONING_BEHAVIOR_PINNED
    if [[ $label == ramp ]]; then
        build=canary
        behavior=VERSIONING_BEHAVIOR_AUTO_UPGRADE
    fi
    temporal workflow show --address "127.0.0.1:$port" --workflow-id "$name-$label" -o json |
        jq -e --arg name "$name" --arg build "$build" --arg behavior "$behavior" '
        [.events[].workflowTaskCompletedEventAttributes | select(. != null)] |
        length >= 2 and all(.[]; .deploymentVersion.deploymentName == $name and
            .deploymentVersion.buildId == $build and .versioningBehavior == $behavior)' >/dev/null
done
echo 'PASS  current build, full ramp and pinned override route workflow and activity tasks'
