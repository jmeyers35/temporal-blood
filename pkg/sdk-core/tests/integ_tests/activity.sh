#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
mkdir -p bin
blood build --dev activities.main -o bin/activity
bin/activity "${1:?expected a local Temporal server port}" "blood-activity-$$"
