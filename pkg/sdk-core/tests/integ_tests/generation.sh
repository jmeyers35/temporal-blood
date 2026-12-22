#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp -R pkg workspace.blood package.lock "$scratch/"
generator=$PWD/pkg/macros/src/temporal-gen
cd "$scratch"
file=pkg/sdk/examples/shop/registry.blood
workflow=pkg/sdk/examples/shop/workflows.blood
activity=pkg/sdk/examples/shop/activities.blood
mv "$file" original
"$generator" -o "$file" "$workflow" "$activity"
cmp "$file" original
if "$generator" -o "$file" "$workflow" missing.blood >error 2>&1; then exit 1; fi
grep -Fq 'missing Blood file' error
cmp "$file" original
sed '/^pub struct LocalPrice/,$d' "$workflow" | sed '$d' >trimmed
mv trimmed "$workflow"
if "$generator" --check -o "$file" "$workflow" "$activity" >error 2>&1; then exit 1; fi
grep -Fq 'is stale' error
"$generator" -o "$file" "$workflow" "$activity"
if grep -q 'LocalPrice' "$file"; then exit 1; fi
blood check
echo 'PASS  fresh generation, missing source, stale registry, removed workflow'
