#!/bin/bash
# Shared inventory and decision for the runner and the independent CI gate.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
checks=(aac44100 aac48000 adts exfat)
suites=(audio_conversion profiles cover audio_media import_foundation music_bridge file_import video_swift video_download video_lifecycle supervisor generation commands save sd_commands recursive_conversion mp3_peak mp3_peak_failures mp3_input aac conversion_integrity native_apps record_audio flat_output compilation playlist_output playlist_recovery readme_profiles orphan_references orphan_tree orphans album_reconciliation collection_workflow source_format package_audio package language public_archive public_release events event_review event_media preflight)

record() {
    local kind=$1 name=$2 result=$3 code=$4 stage=$5 reason=$6 untested=$7 retry=$8 cleanup=${9:-n/a}
    jq -cn --arg kind "$kind" --arg name "$name" --arg result "$result" --argjson code "$code" \
        --arg stage "$stage" --arg reason "$reason" --arg untested "$untested" --arg retry "$retry" --arg cleanup "$cleanup" \
        '{kind:$kind,name:$name,status:$result,exit:$code,stage:$stage,reason:$reason,untested:$untested,
          retry:$retry,cleanup:$cleanup,log:($name+".log")}' >> "$report/results.jsonl"
    printf '%s %s %s (exit %s) %s %s\n' "$kind" "$result" "$name" "$code" "$stage" "$reason"
}

probe_all() {
    local name file code stage cleanup status reason retry remaining
    for name in "${checks[@]}"; do
        code=0
        file="$report/$name"
        bash "$here/probe.sh" "$name" "$file" > "$file.log" 2>&1 || code=$?
        stage=initialization
        cleanup=unknown
        if [[ -s $file.stage ]]; then stage=$(<"$file.stage"); fi
        if [[ -s $file.cleanup ]]; then cleanup=$(<"$file.cleanup"); fi
        retry="Inspect $name.log and rerun preflight and the full suite"
        remaining="$name prerequisite not verified"
        status=FAIL
        reason="probe failed at $stage"
        if [[ $cleanup != PASS || $stage == initialization ]]; then
            reason="incomplete probe or cleanup ($cleanup)"
        elif [[ $code == 77 && -s $file.blocked ]]; then
            status=BLOCKED
            reason=$(<"$file.blocked")
            retry="Restore $stage and rerun preflight and the affected suite"
        elif [[ $code == 0 && ! -e $file.blocked ]]; then
            status=PASS reason='' remaining='' retry=''
        fi
        record CHECK "$name" "$status" "$code" "$stage" "$reason" "$remaining" "$retry" "$cleanup"
        case $code in 129|130|143) summarize "$1" > "$report/summary.json"; exit "$code" ;; esac
    done
}

# Reject missing, duplicate, unexpected and inconsistent results. Never count log lines.
summarize() {
    local mode=$1
    jq -s --arg mode "$mode" --arg probes "${checks[*]}" --arg suites "${suites[*]}" '
        def counts: group_by(.status) | map({key:.[0].status,value:length}) |
            {PASS:0,FAIL:0,BLOCKED:0} + from_entries;
        ($probes|split(" ")) as $checks |
        (if $mode=="full" then $suites|split(" ")|map("test_"+.) else [] end) as $required |
        map(select(.kind=="CHECK")) as $p |
        map(select(.kind=="SUITE")) as $s |
        (($checks+$required) - map(.name)) as $missing |
        ((map(.name)==($checks+$required)) and ($p|map(.name)==$checks) and ($s|map(.name)==$required)
         and all(.[]; (.stage|length)>0 and
            (if .status=="PASS" then .exit==0 and .untested=="" and (.kind!="CHECK" or .cleanup=="PASS")
             else ((.status=="BLOCKED" and .exit==77) or .status=="FAIL") and
                 (.reason|length)>0 and (.retry|length)>0 and (.untested|length)>0 end))) as $valid |
        (if ($valid|not) or any(.[]; .status=="FAIL") then "FAIL"
         elif any(.[]; .status=="BLOCKED") then "BLOCKED" else "PASS" end) as $status |
        {mode:$mode,status:$status,eligible:($mode=="full" and $status=="PASS"),
         inventoryValid:$valid,missing:$missing,checks:($p|counts),suites:($s|counts),results:.}
    ' "${2:-$report/results.jsonl}"
}
finish_run() {
    summarize "$1" > "$report/summary.json"
    jq -c '{status,checks,suites,eligible,inventoryValid,missing}' "$report/summary.json"
    case $(jq -er .status "$report/summary.json") in
        PASS) return 0 ;; BLOCKED) return 2 ;; *) return 1 ;;
    esac
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    [[ $# == 2 && $2 == /* ]] || exit 1
    report=$2
    case $1 in
        preflight)
            mkdir -m 700 "$report"
            probe_all preflight
            finish_run preflight ;;
        verify)
            # Recompute from the original rows even if the runner returned success.
            summarize full | jq -e --slurpfile saved "$report/summary.json" \
                '.eligible and $saved==[.]' >/dev/null ;;
        verify-record)
            # A private delivery may carry verification.json without the CI log directory.
            jq -scer 'select(length==1 and .[0].automated=="passed") | .[0].regression.results[]' "$report" |
                summarize full - | jq -e --slurpfile ci "$report" '
                    .eligible and .==$ci[0].regression and
                    ([.results[]|select(.kind=="SUITE")|.name]==$ci[0].suites)' >/dev/null ;;
        *) exit 1 ;;
    esac
fi
