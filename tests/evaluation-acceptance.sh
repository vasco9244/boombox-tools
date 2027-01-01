#!/bin/bash
# Offline regression cases for the unified CLI. Never use a system library.
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd -P)
b=$1
out=$2
[[ $b == /* && $out == /* && ! -e $out && ! -L $out ]]
"$b" --capabilities | jq -e '.internal and .fixtures and .version=="1.9.0-dev"' >/dev/null
mkdir "$out"
cd "$out"
out=$PWD
swiftc -module-cache-path "$here/../build/evaluation-modules" "$here/evaluation_terminal.swift" -o tty
tone() { ffmpeg -nostdin -v error -f lavfi -i "sine=f=$1:d=$2" -ac 2 "${@:3}"; }
tone 320 0.5 source.flac
tone 410 1 -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 -metadata title=Old take.m4a
pcm() { ffmpeg -nostdin -v error -xerror -i "$1" -map 0:a -c:a pcm_s32le -f hash -hash sha256 -; }
run() {
    local name=$1 rc=0
    shift
    "$b" "$@" >"$name.out" 2>"$name.err" || rc=$?
    echo "$rc" >"$name.rc"
}
check() {
    [[ $(cat "$1.rc") == "$2" ]] || return 1
    jq -se --argjson rc "$2" '
      ([.[].run_id]|unique|length)==1 and map(.sequence)==[range(1;length+1)] and
      ([.[]|select(.type=="result")]|length)==1 and .[-1].type=="result" and
      (.[-1].status | if $rc==0 then .=="ok" elif $rc==130 then .=="cancelled" else .=="failed" or .=="partial" end)
    ' "$1.out" >/dev/null
    jq -se ".[-1] | ($3)" "$1.out" >/dev/null
}
catalog() {
    jq -n --argjson n "$1" '[{kind:"playlist",name:"Set",id:"set",tracks:[range($n)|{id:"s",title:"Synthetic",protected:true,seconds:180}]}]' > lib/catalog.json
}
profile() {
    "$b" config profile Player '{"formats":["alac"]}' --format json >profile.json
    "$b" config default Player --format json >default.json
}
case50() {
    dir="lib/File Imports"
    mkdir "$dir"
    cp "$out/source.flac" "$dir/input.flac"
    shasum -a 256 "$dir/input.flac" >before.sha
    find "$dir" | sort >before
    run plan import "$dir" --dry-run --format json
    run actual import "$dir" --events
    find "$dir" | sort >after
    diff before after
    shasum -a 256 -c before.sha
    [[ ! -e lib/registered.json ]]
    for n in plan actual; do check "$n" 1 '.status=="failed" and .items[0].reason!=null'; done
    cp "$out/source.flac" lib/other.flac
    run parent import lib --format json
    check parent 1 '.failed==1'
    [[ ! -e lib/registered.json ]]
}
case51() {
    cp "$out/source.flac" a.flac
    run first import a.flac --format json
    check first 0 '.imported==1'
    mv a.flac b.flac
    run rename import b.flac --format json
    check rename 0 '.existing==1 and .imported==0'
    file=$(jq -er '.[0].location' lib/registered.json)
    [[ $file == "$PWD/lib/File Imports/"* && -s $file ]]
    shasum -a 256 b.flac lib/registered.json >before.sha
    mv "$file" good
    run missing import b.flac --format json
    : >"$file"
    run empty import b.flac --format json
    run preview import b.flac --dry-run --events
    echo damage >"$file"
    run corrupt import b.flac --events
    cp good "$file"
    run restored import b.flac --format json
    check restored 0 '.existing==1'
    shasum -a 256 -c before.sha
    for n in missing empty preview corrupt; do check "$n" 1 '.existing==0 and .failed==1 and .imported==0'; done
}
case52() {
    mkdir -p config/boombox-tools
    file=config/boombox-tools/config.json
    uuid=$(uuidgen)
    for n in number text nullvalue orphan disk label valid; do
        case "$n" in
            number) p='{"volume":"CARD","volume_uuid":123}' ;;
            text) p='{"volume":"CARD","volume_uuid":"x"}' ;;
            nullvalue) p='{"volume_uuid":null}' ;;
            orphan) p="{\"disk_uuid\":\"$uuid\"}" ;;
            disk) p="{\"volume_uuid\":\"$uuid\",\"disk_uuid\":false}" ;;
            label) p='{"volume":"../bad"}' ;;
            valid) p="{\"volume\":\"CARD\",\"volume_uuid\":\"$uuid\",\"disk_uuid\":\"$uuid\"}" ;;
        esac
        jq -n --argjson p "$p" '{schema_version:1,default_profile:"P",profiles:{P:({format:"mp3"}+$p)}}' >"$file"
        cp "$file" "$n.before"
        run "$n" config migrate --format json
        cp "$file" "$n.after"
    done
    check valid 0 '.migration_pending==false'
    jq -e --arg u "$uuid" '.schema_version==2 and .profiles.P.volume_uuid==$u and .profiles.P.disk_uuid==$u' "$file"
    cp valid.before "$file"
    chmod 500 config/boombox-tools
    run locked config migrate --format json
    chmod 700 config/boombox-tools
    cmp valid.before "$file"
    check locked 1 '.status=="failed"'
    for n in number text nullvalue orphan disk label; do
        cmp "$n.before" "$n.after"
        check "$n" 2 '.status=="failed"'
    done
    run create config profile Broken '{"formats":["mp3"],"volume_uuid":123}' --events
    check create 2 '.status=="failed"'
    cmp valid.before "$file"
}
case53() {
    profile
    echo '[{"kind":"album","artist":"Band","name":"Album","id":"1","tracks":[{"id":"a","title":"Old","seconds":1,"protected":true,"track":1,"disc":1}]}]' >lib/catalog.json
    cp "$out/take.m4a" lib/
    "$out/tty" yes "$b" prepare Album >approval
    mkdir prior converted
    "$b" write Album --output prior --format json >old.json
    shasum -a 256 prior/*/* cache/boombox-tools/recordings/* >before.sha
    sed 's/"Old"/"New"/' lib/catalog.json >current
    cp current lib/catalog.json
    run now write Album --output saved --events
    check now 0 '.verified==1 and .new_recording_count==0 and .items[0].operation=="copy"'
    f='saved/Band - Album/001 New.m4a'
    pcm "$f" >output.pcm
    pcm lib/take.m4a >source.pcm
    cmp output.pcm source.pcm
    ffprobe -v error -show_format -of json "$f" >tags
    shasum -a 256 -c before.sha
    jq -e '.format.tags.title=="New" and .format.tags.album=="Album" and .format.tags.track=="1" and .format.tags.disc=="1"' tags
    run retry write Album --output saved --format json
    check retry 0 '.existing==1 and .new==0'
    "$b" config profile MP '{"formats":["mp3"]}' --format json >mp.json
    run mp write Album --profile MP --output converted --format json
    check mp 0 '.verified==1 and .items[0].operation=="convert"'
    ffprobe -v error -show_format -of json converted/*/* | jq -e '.format.tags.title=="New"'
    mkdir -p 'stale/Band - Album'
    cp lib/take.m4a 'stale/Band - Album/001 New.m4a'
    run stale write Album --output stale --format json
    check stale 1 '.items[0].state=="conflict"'
    cmp lib/take.m4a 'stale/Band - Album/001 New.m4a'
    shasum -a 256 -c before.sha
}
case54() {
    catalog 1
    profile
    tone 540 180 -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 lib/take.m4a
    run first tracks Set --format json
    check first 0 '.recording_duration_seconds==180'
    "$out/tty" yes "$b" prepare Set >capture
    run hit tracks Set --format json
    check hit 0 '.recording_duration_seconds==0'
    db=cache/boombox-tools/cache.sqlite3
    sqlite3 "$db" 'UPDATE takes SET verified=0; SELECT verified FROM takes;' >rows
    [[ $(cat rows) == 0 ]]
    shasum -a 256 "$db" cache/boombox-tools/recordings/* >before.sha
    run tracks tracks Set --format json
    run prep prepare Set --dry-run --events
    run write write Set --output saved --dry-run --format json
    run real prepare Set --format json
    shasum -a 256 -c before.sha
    for n in tracks prep write real; do
        rc=1
        if [[ $n == tracks ]]; then rc=0; fi
        check "$n" "$rc" '.items[0].reason=="cache.review" and .items[0].action=="review" and .new_recording_count==null and .recording_duration_seconds==null'
    done
    sqlite3 "$db" 'UPDATE takes SET verified=1;'
    mv cache/boombox-tools/recordings/*.m4a missing
    run lost tracks Set --format json
    check lost 0 '.items[0].reason=="recording.missing" and .new_recording_count==1 and .recording_duration_seconds==180'
}
case55() {
    catalog 1
    tone 400 3 -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 lib/take.m4a
    run plan prepare Set --test 3 --dry-run --format json
    "$out/tty" yes "$b" prepare Set --test 3 >short
    [[ ! -e cache/boombox-tools/cache.sqlite3 ]]
    ffprobe -v error -show_format -of json cache/boombox-tools/work/*/*.m4a | jq -e '(.format.duration|tonumber)==3'
    grep -q '3.0 seconds? Type yes' short
    grep -q 'recording_duration_seconds  3.0' short
    check plan 0 '.sample_only and .recording_duration_seconds==3 and .known_recording_seconds==3 and .total_duration_seconds==180'
    run cap prepare Set --test 61 --dry-run --events
    check cap 2 '.reason=="arguments.invalid"'
    run normal prepare Set --dry-run --format json
    check normal 0 '.known_recording_seconds==180'
    sed 's/180/2/' lib/catalog.json >small
    cp small lib/catalog.json
    run small prepare Set --test 60 --dry-run --format json
    check small 0 '.known_recording_seconds==2 and .recording_duration_seconds==2'
}
select_set() {
    catalog 4
    run pin tracks select Set --format json
    check pin 0 '.selected==4'
    id=$(jq -er '.selection_id' pin.out)
}
case56() {
    select_set
    for n in 3 0; do
        catalog "$n"
        run "cut$n" prepare --selection "$id" --events
    done
    catalog 4
    run invalid prepare --selection "$id" --items 5 --events
    check invalid 2 '.reason=="arguments.invalid"'
    for n in 3 0; do check "cut$n" 1 '.reason=="selection.changed"'; done
}
case57() {
    select_set
    run full tracks --selection "$id" --format json
    check full 0 ".selection_id==\"$id\""
    run subset tracks --selection "$id" --items 1,3 --format json
    run preview prepare --selection "$id" --items 1,3 --dry-run --events
    if unsaved=$(jq -er .selection_id subset.out); then
        run unusable prepare --selection "$unsaved" --dry-run --format json
    fi
    [[ $(find config -name 'selection-*'|wc -l) -eq 1 ]]
    for n in subset preview; do check "$n" 0 '.selected==2 and .selection_id==null'; done
    run fixed tracks select --selection "$id" --items 1,3 --format json
    part=$(jq -er .selection_id fixed.out)
    [[ $part != "$id" ]]
    run replay prepare --selection "$part" --dry-run --format json
    check replay 0 ".selected==2 and .selection_id==\"$part\""
    run known tracks --selection "$id" --items 1,3 --format json
    check known 0 ".selected==2 and .selection_id==\"$part\""
}
case58() {
    mkdir broken
    echo broken >broken/a.mp3
    echo invalid >broken/b.flac
    run file import broken/a.mp3 --format json
    run multi import broken --events
    run flac import broken/b.flac --events
    cp "$out/source.flac" broken/ok.flac
    run mixed import broken --format json
    run retry import broken --events
    check mixed 1 '.status=="partial" and .imported==1 and .failed==2'
    check retry 1 '.status=="partial" and .existing==1 and .failed==2'
    for n in file flac multi; do check "$n" 1 '.status=="failed" and .reason=="import.failed" and .failed>0 and .existing==0 and .imported==0'; done
}
case59() {
    mkdir batch
    for n in 1 2 3 4; do tone "$((330+n*50))" "$n" "batch/$n.flac"; done
    time run timed import batch --events
    check timed 0 '.imported==4'
    jq -se '[.[]|select(.type=="progress" and .completed>0)] |
        map(.completed)==[1,2,3,4] and (map(.elapsed_seconds) as $t | $t[0]>0 and $t==($t|sort|unique))' timed.out
}
signal_after_start() {
    local n=$1 delay=$2 sig=$3 pid rc=0 i
    shift 3
    "$b" "$@" --events >"$n.out" 2>"$n.err" &
    pid=$!
    for ((i=0; i<500; i++)); do
        if grep -q '"type":"start"' "$n.out"; then break; fi
        sleep 0.01
    done
    [[ $i -lt 500 ]]
    sleep "$delay"
    kill -"$sig" "$pid"
    wait "$pid" || rc=$?
    echo "$rc" >"$n.rc"
}
case60() {
    catalog 3000
    signal_after_start first 0.05 TERM tracks select Set
    signal_after_start second 0.05 TERM tracks select Set
    signal_after_start immediate 0 INT tracks select Set
    [[ ! -e config/boombox-tools/jobs ]]
    for n in first second immediate; do check "$n" 130 '.status=="cancelled" and .reason=="interrupted" and .selection_id==null'; done
    run control tracks select Set --events
    check control 0 '.selected==3000 and .selection_id!=null'
    signal_after_start importing 0.03 TERM import "$out/source.flac"
    check importing 130 '.status=="cancelled"'
}
local_set() {
    profile
    cp "$out/take.m4a" lib/local.m4a
    jq -n '[{kind:"playlist",name:"Local",id:"list",tracks:[range(12)|{id:"a",title:"Copy",seconds:1,file:"local.m4a"}]}]' >lib/catalog.json
}
case61() {
    local_set
    echo before >saved/keep
    "$b" write Local --output saved --events >swap.out 2>swap.err &
    pid=$!
    for ((i=0; i<1000; i++)); do
        if grep -q '"stage":"stage"' swap.out; then break; fi
        sleep 0.01
    done
    [[ $i -lt 1000 ]]
    mv saved old
    mkdir saved
    echo after >saved/keep
    rc=0
    wait "$pid" || rc=$?
    echo "$rc" >swap.rc
    [[ $(cat old/keep) == before && $(cat saved/keep) == after && $(find old saved -mindepth 1 |wc -l) -eq 2 ]]
    check swap 1 '.mode=="folder" and .reason=="output.changed" and .erase==null and (.message|contains("exFAT")|not)'
}
case62() {
    local_set
    cp lib/local.m4a saved/other.m4a
    jq -n --arg p "$PWD/saved/other.m4a" '[{id:"unselected",location:$p}]' >lib/registered.json
    shasum -a 256 saved/other.m4a >before.sha
    run unsafe write Local --items 1 --output saved --format json
    shasum -a 256 -c before.sha
    check unsafe 1 '.reason=="storage.protected"'
    [[ $(find saved -mindepth 1|wc -l) -eq 1 ]]
}
fail=0
for n in 50 51 52 53 54 55 56 57 58 59 60 61 62; do
    mkdir "$n"
    set +e
    (
        set -ex
        trap 'echo "failed line $LINENO" >&2; exit 1' ERR
        cd "$n"
        export HOME=$PWD/home BOOMBOX_FIXTURE=$PWD/lib XDG_CONFIG_HOME=$PWD/config XDG_CACHE_HOME=$PWD/cache
        mkdir home lib saved
        echo sandbox > lib/library-id
        echo '[]' > lib/catalog.json
        "case$n"
    ) >"$n/run.log" 2>&1
    rc=$?
    set -e
    if [[ $rc -eq 0 ]]; then echo "PASS $n"; else echo "FAIL $n"; fail=1; fi
done
exit "$fail"
