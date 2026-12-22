#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
port=${1:?expected Temporal server port}
mkdir -p bin
blood build --dev schedules.main -o bin/schedules
id=blood-reports-$(uuidgen)
bin/schedules "$port" "$id"
echo 'PASS  create, describe, list, update, unpause, pause, trigger, backfill, complete two reports and delete'
