#!/bin/bash
# Offline recording-store regression. No live library, no real recording.
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd -P)
source "$here/approved-write.sh"
b=$1
[[ $b == /* && $2 == /* && ! -e $2 && ! -L $2 ]] || exit 2
"$b" --capabilities | jq -e '.internal and .fixtures and .version=="1.9.1-dev"' >/dev/null
mkdir "$2"; cd "$2"
root=$PWD
"$b" --capabilities >build.json
ffmpeg -nostdin -v error -f lavfi -i sine=frequency=220:sample_rate=44100:duration=180 -c:a alac a16.m4a
ffmpeg -nostdin -v error -i a16.m4a -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 a24.m4a
for n in 16 24; do
    ffprobe -v error -show_streams -of json "a$n.m4a" >"$n.json"
    jq -e --argjson n "$n" '.streams|length==1 and (.[0]|.codec_name=="alac" and (.bits_per_raw_sample|tonumber)==$n and (.duration|tonumber)==180)' "$n.json" >/dev/null
    ffmpeg -nostdin -v error -xerror -i "a$n.m4a" -c:a pcm_s32le -f hash -hash sha256 - >"$n.pcm"
done
cmp 16.pcm 24.pcm
bash "$here/gui-take.sh" check "$root/a24.m4a" >take24.json
if bash "$here/gui-take.sh" check "$root/a16.m4a" >take16.json 2>take16.err; then exit 1; fi
grep -q '24-bit ALAC' take16.err
db=cache/boombox-tools/cache.sqlite3
rec=cache/boombox-tools/recordings
sql() { sqlite3 -readonly "$db" "$1"; }
start() {
    cd "$root"
    mkdir "$1"; cd "$1"
    export HOME=$PWD/home BOOMBOX_FIXTURE=$PWD/lib XDG_CONFIG_HOME=$PWD/config XDG_CACHE_HOME=$PWD/cache
    mkdir home lib output
    echo synthetic >lib/library-id
    echo '[{"kind":"playlist","id":"21","name":"Recording","tracks":[{"id":"r","title":"Test tone","protected":true,"seconds":180}]}]' >lib/catalog.json
    "$b" config profile Audio '{"formats":["alac"]}' --format json >profile.json
    "$b" config default Audio --format json >default.json
    shasum -a 256 config/boombox-tools/settings.json lib/{library-id,catalog.json} >protected.sha
}
snapshot() {
    if [[ -d $rec ]]; then find "$rec" -mindepth 1 -print | sort; fi >"$1.files"
    if [[ -f $db ]]; then sql '.dump'; fi >"$1.sql"
    shasum -a 256 -c protected.sha >"$1.protected"
}
prepare() {
    local name=$1 answer=$2 rc=0 i=0
    shift 2
    # Force rollback tests through an actually missing indexed take, then
    # reconnect that exact file before checking the previous row and audio.
    if [[ $PWD == "$root/existing" && $name != good && $name != reuse ]];then
        saved=$(cat good.files)
        mv "$saved" ../offline.m4a
    fi
    mkfifo "$name.pipe"
    exec 3<>"$name.pipe"
    "$b" prepare Recording "$@" --events --approval-events <&3 3>&- >"$name.events" 2>"$name.err" &
    local pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if grep -q '"type":"approval"' "$name.events" 2>/dev/null; then
            jq -ec --arg answer "$answer" 'select(.type=="approval" and .kind=="record") | {run_id,request_id,kind,answer:$answer}' "$name.events" >&3
            break
        fi
        i=$((i+1))
        if (( i>500 )); then kill "$pid"; wait "$pid" || :; exit 1; fi
        sleep .02
    done
    exec 3>&-
    wait "$pid" || rc=$?
    unlink "$name.pipe"
    if [[ -f ../offline.m4a ]];then mv ../offline.m4a "$saved";fi
    echo "$rc" >"$name.rc"
    jq -se 'select(map(.sequence)==[range(1;length+1)] and (map(.run_id)|unique|length)==1 and ([.[]|select(.type=="result")]|length)==1 and .[-1].type=="result")|last' "$name.events" >"$name.json"
    "$b" tracks Recording --format json >"$name.next"
    snapshot "$name"
    printf '%s %s exit=%s files=%d ' "${PWD##*/}" "$name" "$rc" "$(wc -l <"$name.files")"
    jq -cs '[.[0].status,.[0].reason,.[1].new_recording_count,.[1].recording_duration_seconds,.[1].items[0].reason]' "$name.json" "$name.next"
}
for scenario in fresh imports control existing; do
    start "$scenario"
    if [[ $scenario == imports ]]; then
        ffmpeg -v error -nostdin -f lavfi -i sine=d=0.3 input.flac
        "$b" import input.flac --format json >import.json
        sql 'select * from imports' >imports.before
        test -s imports.before
    fi
    snapshot initial
    if [[ $scenario == fresh || $scenario == imports ]]; then
        cp ../a16.m4a lib/take.m4a
        prepare rejected yes
    fi
    cp ../a24.m4a lib/take.m4a
    prepare good yes
    if [[ $scenario == imports ]]; then sql "select * from imports" >imports.after; fi
    if [[ $scenario == existing ]]; then
        approvedWrite "$b" Recording --output output --format json >saved.json
        shasum -a 256 output/*/* "$rec"/*.m4a >>protected.sha
        cp ../a16.m4a lib/take.m4a
        prepare reuse yes --items 1 --rerecord
        jq -se 'all(.type!="approval") and .[-1].reuse_count==1 and .[-1].status=="ok"' reuse.events
        prepare rejected yes --items 1 --rerecord
        cp ../a24.m4a lib/take.m4a
        prepare cancel no --items 1 --rerecord
        sqlite3 "$db" "CREATE TRIGGER reject BEFORE INSERT ON takes BEGIN SELECT RAISE(ABORT,'test'); END;"
        prepare fault yes --items 1 --rerecord
        # Exercise the read-back failure after a successful INSERT OR REPLACE.
        sqlite3 "$db" 'DROP TRIGGER reject; CREATE TRIGGER invalidate AFTER INSERT ON takes BEGIN UPDATE takes SET verified=0 WHERE id=new.id; END;'
        prepare mismatch yes --items 1 --rerecord
    fi
done
# Keep measuring all cases before assertions, so older binaries show the
# failed retry as well as the leftover file.
reused() {
    jq -e '.status=="ok" and .new_recording_count==0 and .recording_duration_seconds==0 and .items[0].action=="reuse" and .items[0].reason=="recording.verified"' "$1.next" >/dev/null
}
for scenario in control fresh imports existing; do
    cd "$root/$scenario"
    if [[ $scenario != control ]]; then
        test "$(cat rejected.rc)" = 1
        jq -e '.status=="failed" and .reason=="cache.review" and .new_recording_count==1 and .recording_duration_seconds==180' rejected.json >/dev/null
        find cache/boombox-tools/work -type f -name '*.m4a' -exec shasum -a 256 {} + >recovery.sha
        grep -q "^$(shasum -a 256 ../a16.m4a | cut -d ' ' -f1) " recovery.sha
        if [[ $scenario != existing ]]; then
            test ! -s rejected.files
            cmp initial.sql rejected.sql
            test -f "config/boombox-tools/jobs/$(jq -r .run_id rejected.json).json"
            jq -e '.new_recording_count==1 and .recording_duration_seconds==180' rejected.next >/dev/null
            test "$(jq -r .selection_id rejected.json)" = "$(jq -r .selection_id good.json)"
        fi
    fi
    test "$(cat good.rc)" = 0
    jq -e '.status=="ok" and .recorded==1' good.json >/dev/null
    reused good
    test "$(wc -l <good.files)" -eq 1
    f=$(cat good.files)
    cmp ../a24.m4a "$f"
    test "$(sql 'select count(*) from takes')" = 1
    test "$(sql 'select file,hash,inode,verified from takes')" = "${f##*/}|$(shasum -a 256 "$f" | cut -d ' ' -f1)|$(stat -f %i "$f")|1"
    test "$(sql 'pragma integrity_check')" = ok
    if [[ $scenario == imports ]]; then cmp imports.before imports.after; fi
    if [[ $scenario == existing ]]; then
        test "$(cat cancel.rc)" = 130
        jq -e '.status=="cancelled"' cancel.json >/dev/null
        for failure in fault mismatch; do
            test "$(cat "$failure.rc")" = 1
            jq -e '.status=="failed" and .reason=="cache.review"' "$failure.json" >/dev/null
        done
        for phase in rejected cancel fault mismatch; do
            cmp good.files "$phase.files"
            grep '^INSERT INTO takes' "$phase.sql" >"$phase.row"
            grep '^INSERT INTO takes' good.sql | cmp - "$phase.row"
            reused "$phase"
        done
    fi
    echo "PASS $scenario"
done
# A file that predates this invocation must not be removed or ignored.
for scenario in fresh imports; do
    start "foreign-$scenario"
    if [[ $scenario == imports ]]; then
        "$b" import "$root/imports/input.flac" --format json >history.json
        test "$(sql 'select count(*) from imports')" = 1
    fi
    mkdir -p "$rec"
    cp ../a24.m4a "$rec/unknown.m4a"
    cp ../a24.m4a lib/take.m4a
    shasum -a 256 "$rec/unknown.m4a" >>protected.sha
    snapshot initial
    prepare blocked yes
    test "$(cat blocked.rc)" = 1
    jq -e '.items[0].reason=="cache.review" and .new_recording_count==null' blocked.next >/dev/null
    cmp initial.files blocked.files
    cmp initial.sql blocked.sql
    echo "PASS foreign-$scenario"
done
