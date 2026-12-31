#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
root=$PWD
run=${RUN:?Set RUN to a fresh directory as shown in SKILL.md}
[[ $run =~ ^/tmp/temporal-blood-verify\.[[:alnum:]]{8}$ && -d $run && -O $run && ! -L $run ]] || exit 2
case ${1:-} in
    launch|doctor|integration|offline|consumer|replay|cleanup) ;;
    *) echo "Expected launch, doctor, integration, offline, consumer, replay or cleanup" >&2; exit 2 ;;
esac
work=$run/work
sources=(pkg features-blood etc docs formal justfile workspace.blood package.lock)
tests=pkg/sdk-core/tests
export PYTHONDONTWRITEBYTECODE=1 BLOOD_NO_VERDICT_CACHE=1 PYTHONOPTIMIZE=0

consumer() {
    mkdir "$work/reviewapp"
    cd "$work/reviewapp"
    export BLOOD_PKG_ALLOW_LOCAL=1
    rev=$(git -C "$root" rev-parse HEAD)
    cat >package.blood <<BLOOD
Package {
    name: "reviewapp"
    caps: [.Clock, .Env, .Fs, .Net, .Process, .Random, .Scheduler]
    deps: [
        Dep { name: "temporal", source: .Git { url: "file://$root", rev: "$rev", path: "pkg" },
              allow_ffi: true, caps: [.Clock, .Env, .Fs, .Net, .Process, .Random, .Scheduler] }
    ]
    grants: [
        Grant { source: .Blood, via: ["temporal", "grpc"], caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
        Grant { source: .Git { url: "file://$root", path: "pkg/grpcmtls" }, via: ["temporal", "grpcmtls"], allow_ffi: true, caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
        Grant { source: .Blood, via: ["temporal", "http"], caps: [.Clock, .Fs, .Net, .Process, .Random, .Scheduler] }
        Grant { source: .Blood, via: ["temporal", "http", "schedule"], caps: [.Clock] }
        Grant { source: .Blood, via: ["temporal", "http", "tls.io"], caps: [.Fs, .Net] }
        Grant { source: .Blood, via: ["temporal", "tls"], caps: [.Fs] }
        Grant { source: .Git { url: "file://$root", path: "pkg/wasmtime" }, via: ["temporal", "wasmtime"], allow_ffi: true }
    ]
}
BLOOD
    cat >review.blood <<'BLOOD'
namespace reviewapp

@derive(temporal.workflow)
pub fn Approve(mut _wf: temporal.WorkflowContext, reviewer: str) -> bool { reviewer == "ada" }

@derive(temporal.heartbeat_activity)
pub fn CheckReview(ctx: temporal.ActivityContext, reviewer: str) -> bool {
    ctx.record_heartbeat(reviewer)
    reviewer == "ada"
}

test "the external workflow accepts Ada" {
    let env = temporal.test_workflow(Approve.Registry {}, "Approve", "ada")?
    let approved: bool = env.result()?
    assert approved
}

@derive(Eq, std.Json)
pub struct Review { reviewer: str }

pub fn Review.definition() -> temporal.WorkflowDefinition<Review, str, bool> {
    temporal.WorkflowDefinition { name: "Review" }
}

pub fn Review.rename() -> temporal.SignalDefinition<Review, str> {
    temporal.SignalDefinition { name: "rename" }
}

pub fn Review.approved() -> temporal.QueryDefinition<Review, temporal.Arguments, bool> {
    temporal.QueryDefinition { name: "approved" }
}

pub fn Review.approve() -> temporal.UpdateDefinition<Review, str, bool> {
    temporal.UpdateDefinition { name: "approve" }
}

pub fn drive(mut client: temporal.Client) -> bool needs { temporal.ClientIo, std.sys.Random } {
    let .Ok(handle) = try client.start_workflow(Review.definition(), "bob", temporal.WorkflowStartOptions {
        workflow_id: "review", task_queue: "reviews"
    }) else { return false }
    if (try handle.signal(mut client, Review.rename(), "ada")).is_err() { return false }
    let current = client.get_workflow_handle(Review.definition(), handle.info.workflow_id)
    let .Ok(approved) = try current.query(mut client, Review.approved(), temporal.Arguments.new()) else { return false }
    let update = temporal.WorkflowUpdateOptions { update_id: "approve" }
    let .Ok(accepted) = try current.execute_update(mut client, Review.approve(), "ada", update) else { return false }
    approved && accepted
}

impl temporal.Workflow<str, bool> for Review {
    fn handlers(mut h: temporal.Handlers<Review, str, bool>) {
        h.init { name: str => Review { reviewer: name.clone() } }
        h.signal(Review.rename(), "str", { mut review, name: str => review.reviewer = name.clone() })
        h.query(Review.approved(), { review => review.reviewer == "ada" })
        h.update(Review.approve(), { mut review, name => review.reviewer = name.clone(); name == "ada" })
    }
}

@derive(temporal.registry)
pub struct Workflows {
    @temporal.registry(workflow: "Review")
    review: temporal.WorkflowRegistration<Review, str, bool> = temporal.register_workflow(Review.definition())
}

test "an external workflow handles a signal and a query" {
    let env = temporal.test_workflow(Workflows {}, Review.definition().name, "bob")?
    let before: bool = env.query(Review.approved().name)?
    env.signal(Review.rename().name, "ada")?
    let after: bool = env.query(Review.approved().name)?
    let accepted: bool = env.update(Review.approve().name, "ada")?
    assert !before && after && accepted
}

BLOOD
    cp package.blood review.blood "$run/"
    blood pkg lock
    sed -n '/name: "temporal"/,/^    }/p' package.lock | grep -F "commit: \"$rev\""
    cp package.lock "$run/"
    sed '/"schedule"/d' "$run/package.blood" >package.blood
    if blood check >"$run/denied.log" 2>&1; then
        echo "Missing Clock grant went unnoticed" >&2
        exit 1
    fi
    grep -F 'via temporal -> http -> schedule' "$run/denied.log" | grep -F 'caps: [.Clock]'
    cp "$run/package.blood" .
    blood check
    blood test
}

(
trap 'echo "exit=$?"' EXIT
set -x
case $1 in
    launch)
        mkdir "$work"
        git rev-parse HEAD | tee "$work/revision"
        git status --short
        mkdir "$work/sdk"
        cp -R "${sources[@]}" "$work/sdk/"
        cd "$work/sdk"
        mkdir bin
        blood check
        touch "$work/ready"
        ;;
    doctor)
        test -f "$work/ready"
        test "$(cat "$work/revision")" = "$(git rev-parse HEAD)"
        test -x "$work/sdk/$tests/integ_tests/properties.sh"
        test -x "$work/sdk/$tests/workflows_trybuild/check"
        just --version
        blood --version | grep -F 'blood 0.0.28 '
        "${BLOOD_CC:-clang}" --version
        python3 --version
        command -v temporal || echo 'Live and parity blocked. Missing Temporal CLI.'
        ;;
    integration)
        test -f "$work/ready"
        git clone --no-hardlinks --no-checkout . "$work/integration"
        cd "$work/integration"
        git checkout --detach "$(cat "$work/revision")"
        # Replace entire paths so files deleted before launch stay deleted.
        rm -rf -- "${sources[@]}"
        cd "$work/sdk"
        cp -R "${sources[@]}" "$work/integration/"
        ;;
    offline)
        cd "$work/sdk"
        just checks trybuild
        ;;
    replay)
        cd "$work/sdk"
        just replay
        ;;
    consumer)
        test "$(cat "$work/revision")" = "$(git rev-parse HEAD)"
        consumer
        ;;
    cleanup)
        if [[ -d $work ]]; then
            test -f "$work/revision"
            bin=$work/integration/bin
            for name in parity upgrade; do
                exports=$bin/$name
                if [[ -d $exports ]]; then cp -R "$exports" "$run/"; fi
            done
            shopt -s nullglob
            diagnostics=("$bin"/*.{log,json,history,error,traces})
            if (( ${#diagnostics[@]} )); then
                mkdir -p "$run/live"
                cp "${diagnostics[@]}" "$run/live/"
            fi
            rm -rf -- "$work"
        fi
        ;;
esac
) 2>&1 | tee -a "$run/$1.log"
