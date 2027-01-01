#!/bin/bash
# An isolated fixture Mix, profile and an unused destination on the test volume.
set -euo pipefail
umask 077
b=$1 log=$2 base=$3
client=$(cd "$(dirname "$0")" && pwd -P)/folder-client.sh
[[ $b == /* && $log == /* && $base == /* && ! -e $base && ! -e $log && -n ${BOOMBOX_FIXTURE:-} ]]
"$b" --capabilities |jq -e '.fixtures and .internal'
mkdir "$log" "$base"
echo guard >"$base/guard"
"$b" write Mix --stage --dry-run --format json >"$log/dry"
jq -e '.phase=="preparation" and .destination==null and .file_bytes==null and .planned_conversions==2' "$log/dry"
stage(){
    "$b" write Mix --stage --plan-id "$(jq -r .plan_id "$log/dry")" --format json >"$log/$1-stage"
    id=$(jq -er .prepared_id "$log/$1-stage")
    jq -e '.phase=="ready" and .file_bytes==([.items[].bytes]|add) and .selected==3 and .total_duration_seconds==6 and .converted==2 and .destination==null' "$log/$1-stage" >/dev/null
}
run(){
    local rc=0
    bash "$client" "$b" "$2" "$log/$1" --prepared "$id" --output "$out" || rc=$?
    [[ $rc == "$3" && $(cat "$base/guard") == guard ]]
    result=$log/$1/result
    jq -e '.prepared_reused and .converted==0' "$result" >/dev/null
    jq -r --arg key "$1" '[$key,.status,.reason,.capacity_phase,.total_bytes,.available_bytes,.required_bytes,.shortfall_bytes,.deleted,.written,.verified]|@tsv' "$result"
    if [[ $rc == 0 ]];then
      (cd "$out"; jq -r '.items[]|.sha256+"  "+.relative_path' "$result" | shasum -a 256 -c - >"$log/$1/check")
      jq -e '.verified==3' "$result" >/dev/null
    else
      jq -e '.written==0' "$result" >/dev/null
    fi
}
for k in lowTotal unknownTotal lowFree unknownFree afterLow afterUnknown exact above addLow addExact addAbove emptyExact emptyAbove;do
    out=$base/$k
    mkdir "$out"
    op=empty
    case $k in lowFree|unknownFree|empty*) op=add;; *) echo old >"$out/.hidden";;esac
    stage "$k"
    "$b" write --prepared "$id" --output "$out" --dry-run --format json >"$log/$k-plan"
    need=$(jq -er '.empty.required_bytes' "$log/$k-plan")
    [[ $need -gt 0 ]]
    case $k in
       lowTotal) BB_TEST_TOTAL=$((need-1)) run "$k" empty 1;;
       unknownTotal) BB_TEST_TOTAL=unknown run "$k" empty 1;;
       lowFree|addLow) BB_TEST_FREE=$((need-1)) run "$k" add 1;;
       unknownFree) BB_TEST_FREE=unknown run "$k" add 1;;
       afterLow) BB_TEST_AFTER_FREE=$((need-1)) run "$k" empty 1;;
       afterUnknown) BB_TEST_AFTER_FREE=unknown run "$k" empty 1;;
       exact|above)
        n=$need; if [[ $k == above ]];then n=$((n+1));fi
        BB_TEST_TOTAL=$n BB_TEST_FREE=0 BB_TEST_AFTER_FREE=$n run "$k" empty 0
        jq -e --argjson n "$n" '.total_remaining_bytes==$n-.required_bytes and .available_bytes==$n and .deleted>0' "$result" >/dev/null
        continue;;
       *Exact|*Above)
        n=$need; if [[ $k == *Above ]];then n=$((n+1));fi
        BB_TEST_FREE=$n run "$k" add 0
        jq -e --argjson n "$n" '.deleted==0 and .available_bytes==$n and .written==3' "$result" >/dev/null
        continue;;
    esac
    case $k in
        after*) jq -e '.media_state=="erased" and .deleted>0 and .capacity_phase=="after_erase"' "$result" >/dev/null
                [[ ! -e "$out/.hidden" ]];;
        *) jq -e '.deleted==0' "$result" >/dev/null
           if [[ $op == empty || $k == addLow ]];then test "$(cat "$out/.hidden")" = old;fi;;
    esac
    case $k in
       *[Uu]nknown*) jq -e '.reason=="capacity.unknown" and .shortfall_bytes==null' "$result" >/dev/null;;
       *) jq -e '.reason=="capacity.insufficient" and .shortfall_bytes==1' "$result" >/dev/null;;
    esac
    out=$base/$k-retry; mkdir "$out"; echo keep >"$out/pdf"
    run "$k-cancel" cancel 130
    run "$k-retry" add 0
    [[ $(cat "$out/pdf") == keep ]]
done
stage cleanup
"$b" write --prepared "$id" --discard --format json >"$log/discard"
jq -e '.phase=="discarded"' "$log/discard"
if "$b" write --prepared "$id" --output "$out" --format json >"$log/stale";then exit 1;fi
echo "PASS staged writes"
