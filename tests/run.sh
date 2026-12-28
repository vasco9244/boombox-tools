#!/bin/bash
set -euo pipefail
unset LC_ALL
export LC_MESSAGES=ja_JP.UTF-8
root="$(cd "$(dirname "$0")/.." && pwd -P)"
source "$root/tests/regression.sh"
export BOOMBOX_TEST_PACKAGE="${BOOMBOX_TEST_PACKAGE:-$root/build/dev-current}"
[[ -f $BOOMBOX_TEST_PACKAGE/manifest.json ]] || { echo 'Run bash scripts/ci.sh first' >&2; exit 1; }
mkdir -p "$root/build/tests"
if [[ -z ${BOOMBOX_EVIDENCE:-} ]]; then
    BOOMBOX_EVIDENCE=$(mktemp -d "$root/build/tests/results.XXXXXXXX")
fi
export BOOMBOX_EVIDENCE
report="$BOOMBOX_EVIDENCE/regression"
mkdir -m 700 "$report"
echo "Regression evidence: $report"
supervisor_dir="$(mktemp -d "$root/build/tests/supervisor.XXXXXXXX")"
export XDG_CONFIG_HOME="$supervisor_dir/config"
export CLANG_MODULE_CACHE_PATH="$supervisor_dir/modules" SWIFT_MODULECACHE_PATH="$supervisor_dir/modules"
trap 'rm -rf -- "$supervisor_dir"' EXIT
probe_all full
swiftc -swift-version 5 -O "$root/tests/supervisor.swift" -o "$supervisor_dir/native-io"

run_suite() {
    local name=$1 code=0 limit=300 check state missing='' result=PASS stage=complete reason='' retry=''
    shift
    case $name in
        test_native_apps|test_events|test_event_review|test_event_media) limit=900 ;;
    esac
    # Only the affected parts depend on these checks. Partial runs must never pass.
    local dependencies=''
    case $name in
        test_aac) dependencies='aac44100 aac48000' ;;
        test_orphan_tree) dependencies=adts ;;
        test_event_media) dependencies=exfat ;;
    esac
    for check in $dependencies; do
        state=$(jq -ser --arg n "$check" '[.[]|select(.kind=="CHECK" and .name==$n)]|if length==1 then .[0].status else error("missing check") end' "$report/results.jsonl")
        if [[ $state != PASS ]]; then
            missing="${missing:+$missing }$check"
            set -- "$@" "--without-$check"
            if [[ $state == FAIL ]]; then result=FAIL; elif [[ $result != FAIL ]]; then result=BLOCKED; fi
        fi
    done
    printf '\n=== %s (timeout %ss) ===\n' "$name" "$limit"
    local log="$report/$name.log"
    if [[ -n $missing && $name == test_event_media ]]; then
        echo "No verified virtual image: $missing" > "$log"
        code=77
    elif [[ $name == test_playlist_output ]]; then
        LC_ALL=en_US.UTF-8 "$supervisor_dir/native-io" run "$limit" /bin/bash "$here/$name.sh" \
            --evidence "$supervisor_dir/mobile" > "$log" 2>&1 || code=$?
    else
        BOOMBOX_PARTIAL_DONE="$supervisor_dir/$name.partial" \
            "$supervisor_dir/native-io" run "$limit" /bin/bash "$here/$name.sh" "$@" > "$log" 2>&1 || code=$?
    fi
    cat "$log"
    if [[ -n $missing && $code == 77 && ( $name == test_event_media || -f $supervisor_dir/$name.partial ) ]]; then
        stage=prerequisite
        reason="Unavailable: $missing"
        retry="Restore $missing and rerun $name in full"
        missing="$name: $missing"
    elif [[ $code != 0 || -n $missing ]]; then
        result=FAIL stage=execution
        reason="$name did not complete as expected (exit $code)"
        retry="Inspect $name.log, correct the failure and rerun the suite"
        missing="$name incomplete${missing:+; unavailable: $missing}"
    fi
    record SUITE "$name" "$result" "$code" "$stage" "$reason" "$missing" "$retry"
    case $code in 129|130|143) summarize full > "$report/summary.json"; exit "$code" ;; esac
}
for name in "${suites[@]}"; do run_suite "test_$name"; done
finish_run full
printf 'SUMMARY 全回帰テスト成功\n'
