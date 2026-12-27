#!/bin/bash
# Simulate Music replies, never touch playback, permissions, or a personal library.
set -euo pipefail
record=$(cd "$BOOMBOX_TEST_PACKAGE/bin" && pwd -P)/boombox-record
if [[ $# == 0 ]]; then
    dest=$(mktemp -d "${TMPDIR:-/tmp}/record-failure.XXXXXXXX")
    trap 'rm -rf -- "$dest"' EXIT
else
    [[ $# == 1 && $1 == /* && ! -e $1 ]] || exit 1
    dest=$1
    mkdir "$dest"
fi
cd "$dest"
export XDG_CONFIG_HOME="$PWD/config"
mkdir fx
fixture="$PWD/fx"
album=00000000000000A1
ffmpeg -nostdin -v error -f lavfi -i 'sine=frequency=550:sample_rate=48000:duration=2.5' -c:a alac fx/Test.m4a
catalog() {
    jq -n --arg album "$album" --argjson n "$1" '[{kind:"album",id:$album,name:"Demo",tracks:[
range(1;$n+1)|{id:("000000000000000"+tostring),title:("Track"+tostring),file:"Test.m4a",
               seconds:2.5,disc:1,track:.,protected:true}]}]' >fx/catalog.json
}
mismatch() { echo '{"seconds":2.5,"start":0.5,"stop":2.5}' > "fx/playback-$1.json"; }
restore() { echo '{"seconds":2.5,"start":0,"stop":2.5}' > "fx/playback-$1.json"; }
call() {
    local expect=$1 log=$2 rc=0
    shift 2
    "$record" "${opts[@]}" --self-test-catalog "$fixture" "$@" </dev/null >"$dir/$log.out" 2>"$dir/$log.err" || rc=$?
    echo "$rc" >"$dir/$log.rc"
    [[ $rc == "$expect" ]] || { cat "$dir/$log.err" >&2; exit 1; }
}
opts=(--events)
for n in 2 3; do
    catalog "$n"
    mismatch 002
    dir=$PWD/$n
    mkdir "$dir"
    call 1 stop --album-id "$album" --output "$dir/out"
    journal=("$dir/out"/record-session-*.json)
    tsv=("$dir/out"/record-log-*.tsv)
    first="$dir/out/001 Track1.m4a"
    stat -f '%d:%i:%m:%z' "$first" >"$dir/first"
    cmp fx/Test.m4a "$first"
    [[ ! -e "$dir/out/002 Track2.m4a" && ! -e "$dir/out/003 Track3.m4a" ]] || exit 1
    jq -e '(.finished|keys)==["001"] and .pending==null' "$journal" >/dev/null
    cut -f1,2 "$tsv" | cmp - <(printf 'number\tstatus\n001\tRECORD\n002\tERROR\n')
    cp "$journal" "$dir/failed.json"
    cp "$tsv" "$dir/failed.tsv"
    jq -se --argjson left "$((n-1))" '.[-1].data.status=="partial" and
        .[-1].data.counts=={saved:1,failed:1} and .[-1].data.summary.remaining==$left and
        ([.[]|select(.type=="error")|.data.code]==["playback.range_mismatch"])' "$dir/stop.out"
    call 0 preview --dry-run --resume "$journal"
    cmp "$journal" "$dir/failed.json"
    cmp "$tsv" "$dir/failed.tsv"
    jq -se --argjson n "$n" '.[-1].data.summary | .matched==1 and .remaining==($n-1)' "$dir/preview.out"
    call 1 again --resume "$journal"
    jq -se '.[-1].data.counts=={failed:1,matched:1}' "$dir/again.out"
    if grep -q '^TEST Play ' "$dir/again.err"; then exit 1; fi
    cmp "$first" fx/Test.m4a
    restore 002
    call 0 retry --resume "$journal"
    jq -se --argjson n "$n" '.[-1].data.counts=={matched:1,saved:($n-1)}' "$dir/retry.out"
    awk '/^TEST Play /{print $3}' "$dir/retry.err" | cmp - <(printf '002\n'; if [[ $n == 3 ]]; then printf '003\n'; fi)
    stat -f '%d:%i:%m:%z' "$first" | cmp - "$dir/first"
    jq -e --argjson n "$n" '(.finished | length)==$n' "$journal" >/dev/null
    for ((i=1;i<=n;i++)); do cmp fx/Test.m4a "$dir/out/00$i Track$i.m4a"; done
    echo "PASS stop/plan/resume $n"
done
dir=$PWD/test
mkdir "$dir"
mismatch 001
call 1 sample --test --album-id "$album" --output "$dir/out"
jq -se '.[-1].data.counts.failed==1' "$dir/sample.out"
jq -e '.finished=={} and .pending==null' "$dir/out"/record-session-*.json >/dev/null
restore 001
echo 'PASS failed sample'
# A take that starts, then fails audio verification, is not a saved sample.
dir=$PWD/silent
mkdir "$dir"
catalog 1
ffmpeg -nostdin -v error -f lavfi -i 'anullsrc=r=48000:cl=stereo' -t 2.5 -c:a pcm_f32le fx/Silent.caf
jq '.[0].tracks[0].file="Silent.caf"' fx/catalog.json > silent.json
mv silent.json fx/catalog.json
call 1 take --test --album-id "$album" --output "$dir/out"
grep -Fx 'TEST Play 001' "$dir/take.err"
jq -se '.[-1].data.counts.failed==1' "$dir/take.out"
jq -e '.finished=={} and .pending==null' "$dir/out"/record-session-*.json >/dev/null
[[ -z $(find "$dir/out" -type f -name '*.m4a' -print) ]] || exit 1
echo 'PASS failed capture never saved as a sample'
