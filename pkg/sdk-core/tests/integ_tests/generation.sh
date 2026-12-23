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

app=pkg/sdk-core/tests/fixtures/approval
mv "$app/registry.blood" approval-original
"$generator" --app "$app"
cmp "$app/registry.blood" approval-original
cat >"$app/arity.blood" <<'BLOOD'
namespace approvals

@derive(Eq, std.Json)
pub struct Arity { count: i64 = 0 }
pub fn Arity.init(a: i64, b: i64) -> Arity { Arity { count: a + b } }
pub fn Arity.query_plus(s: Arity, x: i64, y: i64) -> i64 { s.count + x + y }
pub fn Arity.update_clear(mut s: Arity) -> i64 { s.count = 0; s.count }
pub fn Arity.signal_add(mut s: Arity, a: i64, b: i64) { s.count += a + b }
pub fn Arity.run(mut wf: temporal.Context) -> i64 fails { temporal.WorkflowError } {
    Arity.wait_until(mut wf) { s => s.count == 0 }?.count
}
BLOOD
"$generator" --app "$app"
blood check
sed 's/review.approve(mut client, "ada")/review.approve(mut client, true)/' "$app/main.blood" >bad
mv bad "$app/main.blood"
if blood check >error 2>&1 || ! grep -q 'type_mismatch' error; then
    cat error >&2
    exit 1
fi
echo 'PASS  application discovery, clean regeneration, positional arguments and typed client rejection'
