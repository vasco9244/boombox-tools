#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
bin=$(cd "${BOOMBOX_TEST_PACKAGE:-$root/build/dev-current}/bin" && pwd -P)
mkdir -p "$root/build/tests"
work=$(mktemp -d "$root/build/tests/events.XXXXXXXX")
trap 'rc=$?; if ((rc)); then echo "FAIL events at $work"; else rm -rf -- "$work"; fi' EXIT
trap 'echo "events line $LINENO" >&2' ERR
out=${BOOMBOX_EVIDENCE:-$work}/events
mkdir "$out"
cd "$work"
export XDG_CONFIG_HOME="$work/config"
swiftc "$root/tests/receive.swift" -o receive
call() {
    local name=$1 cmd=$2 rc=$3
    shift 3
    "$work/receive" "$out/$name" "$bin/boombox-$cmd" --events "$@"
    [[ $(cat "$out/$name.rc") == "$rc" ]] || { echo "wrong exit $name"; tail -3 "$out/$name.stderr"; return 1; }
}
assert() { jq -es "$2" "$out/$1.jsonl" >/dev/null || { echo "assert $1 $2"; return 1; }; }
for entry in "$bin"/*; do
    "$entry" --capabilities | jq -e --arg name "${entry##*/}" '.command==$name and .schemas==["1.0","2.0"] and
      ((.events|length>0)==(.command|test("-(tracks|config|record|export|convert|writesd)$")))' >/dev/null
done
for name in orphans info import-file import-ytdlp; do
    rc=0; "$bin/boombox-$name" --events >/dev/null 2>&1 || rc=$?
    [[ $rc == 2 ]]
done
for name in convert writesd; do
    rc=0; "$bin/boombox-$name" --stream-worker >/dev/null 2>&1 || rc=$?
    [[ $rc == 2 ]]
done
call repeated convert 2 --events
assert repeated '.[-1].data.reason=="usage.invalid"'
call unsupported writesd 2
assert unsupported '.[-1].data.effects[0].state=="unchanged"'
call emptyConfig config 0 --list
assert emptyConfig '.[1].data.profiles=={} and .[1].data.selection=="builtin"'
[[ ! -e $XDG_CONFIG_HOME ]]
mkdir -p "$XDG_CONFIG_HOME/boombox-tools"
file=$XDG_CONFIG_HOME/boombox-tools/config.json
echo '{"schema_version":1,"default_profile":"Mix","profiles":{"Mix":{"format":"mp3","volume":"TEST","volume_uuid":"11111111-1111-1111-1111-111111111111","bitrate":192},"Other":{"format":"flac"}}}' > "$file"
cp "$file" original
call standard config 0 --show
assert standard '.[1].data | .resolved.bitrate==192 and .selection=="default" and .medium_status=="unchecked"'
call override config 0 --resolve --format aac --shuffle --volume OTHER
assert override '.[1].data | .default_profile=="Mix" and .resolved.format=="aac" and .resolved.bitrate==256 and .resolved.layout=="flat" and .overrides.order=="shuffle" and .medium_status=="unregistered" and .profiles.Mix.bitrate==192'
call edit config 0 --validate Mix --editing Mix '{"format":"mp3","volume":"TEST"}'
call duplicate config 0 --validate New --duplicate Mix '{"format":"mp3","volume":"TEST","volume_uuid":"11111111-1111-1111-1111-111111111111"}'
assert edit '.[1].data.registered'
assert duplicate '.[1].data.registered==false'
call blank config 2 --validate '' '{}'
call dup config 2 --validate Mix '{}'
call volume config 2 --validate New '{"volume":"a/b"}'
for p in blank:name dup:duplicate volume:volume; do assert "${p%:*}" ".[-1].data.reason==\"config.${p#*:}\""; done
cmp original "$file"
chmod 000 "$file"
call denied config 1 --list
chmod 600 "$file"
assert denied '.[-1].data.reason=="permission.denied"'
jq '.default_profile=""' original > "$file"
call unset config 0 --resolve
assert unset '.[1].data | .resolved.quality=="V0" and .selection=="builtin" and .default_profile==""'
call explicit config 0 --resolve --profile Other
assert explicit '.[1].data | .selection=="explicit" and .resolved.format=="flac"'
echo 'PASS T19 isolated profiles and validation; T20 registration reset'
mkdir fixture single many empty hooks
media() { ffmpeg -nostdin -v error -n "$@"; }
media -f lavfi -i 'sine=d=0.20:r=44100' -c:a alac fixture/plain.m4a
media -f lavfi -i 'color=blue:s=80x80' -frames:v 1 cover.jpg
media -i fixture/plain.m4a -i cover.jpg -map 0:a -map 1:v -c copy -disposition:v attached_pic fixture/art.m4a
media -f lavfi -i 'anullsrc=r=44100:cl=stereo' -t 0.25 -c:a aac silence.m4a
id=00000000000000AA
jq -n --arg id "$id" '[{id:$id,kind:"playlist",name:"仮",tracks:[range(1;202) as $i |
    {id:((if $i==2 then 1 else $i end)|tostring|("0000000000000000"+.)[-16:]),title:"曲",
     seconds:0.2,protected:($i>77),file:(if $i==13 then "plain.m4a" else "art.m4a" end)}]}]' > fixture/catalog.json
select_args=(--self-test-catalog "$work/fixture")
legacy() { "$bin/boombox-tracks" "${select_args[@]}" --format "$1" --playlist-id "$2"; }
legacy json "$id" > "$out/query.json"
legacy tsv "$id" > legacy.tsv 2> legacy.log
legacy text "$id" > legacy.txt
[[ $(wc -l <legacy.tsv) -eq 202 && -s legacy.txt ]]
if legacy json 0000000000000099 > "$out/error.json"; then exit 1; fi
call conflict tracks 2 --format json
call tracks tracks 0 "${select_args[@]}" --playlist-id "$id"
assert tracks '.[-1].data.summary.actions | .export==77 and .record==124'
workflow() {
    local name=$1 cmd=$2 dir=$3 rc=$4
    shift 4
    call "$name" "$cmd" "$rc" "${select_args[@]}" --playlist-id "$id" --output "$dir" "$@"
}
workflow preview export none 0 --dry-run
mkdir partial
printf preserve > "partial/001 曲.m4a"
workflow partial export partial 1
assert partial '.[-1].data | .status=="partial" and .counts.saved==76 and .counts.failed==1 and .summary.playlist_count==76'
[[ $(cat "partial/001 曲.m4a") == preserve ]]
workflow limited record limited-out 0 --from 79 --limit 2
assert limited '.[-1].data.counts.saved==2 and [.[]|select(.type=="item_finished")|.data.ordinal]==[79,80]'
# Simulate an interruption after the second rename, before the session commit.
limitedSession=(limited-out/record-session-*.json)
file=$(jq -er '.finished["080"].filename' "${limitedSession[0]}")
inode=$(/usr/bin/stat -f %i "limited-out/$file")
jq --argjson inode "$inode" '
    .pending={number:"080",file:.finished["080"],inode:$inode} |
    del(.finished["080"]) | .rows |= map(select(.[0]!="080"))' "${limitedSession[0]}" > pending.json
cp pending.json "${limitedSession[0]}"
call pendingPreview record 0 "${select_args[@]}" --dry-run --resume "${limitedSession[0]}"
assert pendingPreview '.[-1].data | .summary.matched==1 and .summary.remaining==1 and .artifacts==[]'
assert pendingPreview '[.[]|select(.type=="item_finished")|[.data.state,.data.reason_code]]==[["skipped","resume.matched"],["skipped","resume.pending"]]'
cmp pending.json "${limitedSession[0]}"
call onlyMatched record 0 "${select_args[@]}" --resume limited-out/record-session-*.json
assert onlyMatched '.[-1].data | .counts=={matched:2} and .summary.remaining==0'
workflow sample record sample-out 0 --test
assert sample '.[-1].data | .counts.sample==1 and .artifacts[0].kind=="sample" and .summary.sample_seconds==10'
workflow export export normal 0
assert export '.[-1].data | .counts.saved==77 and .summary.playlist_count==77'
echo '{"start":0.15,"stop":0.2,"seconds":0.2}' > fixture/playback-141.json
workflow stopped record normal 1
assert stopped '.[-1].data | .counts.saved==63 and .status=="partial" and .summary.playlist_count==140'
mv fixture/playback-141.json oldReply
journal=(normal/record-session-*.json)
jq -e '.version==3' "${journal[0]}"
mv fixture/catalog.json original-catalog
jq '.[0].tracks|=reverse' original-catalog > fixture/catalog.json
call changed record 1 "${select_args[@]}" --resume "${journal[0]}"
assert changed '.[-1].data | .reason=="resume.mismatch" and .artifacts==[]'
mv original-catalog fixture/catalog.json
call checkResume record 0 "${select_args[@]}" --dry-run --resume "${journal[0]}"
assert checkResume '.[-1].data.summary | .matched==63 and .remaining==61'
call resume record 0 "${select_args[@]}" --resume "${journal[0]}"
assert resume '.[-1].data | .counts.matched==63 and .counts.saved==61 and .summary.remaining==0 and .summary.playlist_count==201'
assert resume 'any(.[];.type=="progress" and .data.stage=="record" and .data.total==61 and .data.completed==0)'
workflow record record reverse 0
workflow secondExport export reverse 0
assert record '.[-1].data | .counts.saved==124 and .summary.playlist_count==124'
assert secondExport '.[-1].data.summary.playlist_layout=="compilation" and .[-1].data.summary.playlist_ordinals==[range(1;202)]'
diff <(jq -S . "normal/.playlist-$id.json") <(jq -S . "reverse/.playlist-$id.json")
jq -e '.completed|length==201' "normal/.playlist-$id.json"
[[ -z $(find normal reverse -iname '*.m3u8') ]]
# Exercise the actual Float32-to-ALAC path for a missing recording cover.
mkdir capture
media -f lavfi -i 'aevalsrc=0.25*sin(2*PI*440*t)|0.12*sin(2*PI*400*t):s=48000:d=0.25' -c:a pcm_f32le capture/test.caf
echo '[{"kind":"playlist","name":"Fixture","id":"C1","tracks":[{"id":"X","title":"Fixture","file":"test.caf","seconds":0.25,"protected":true}]}]' > capture/catalog.json
call take record 0 --self-test-catalog "$work/capture" --output audio --playlist Fixture
assert take '.[0].run_id as $id | any(.[];.type=="warning" and .data.code=="artwork.unavailable" and .data.item_id==($id+":1") and .data.details.ordinal==1) and .[-1].data.counts.saved==1'
[[ $(shasum -a 256 'audio/001 Fixture.m4a'|cut -d" " -f1) == $(jq -r 'select(.type=="artifact")|.data.sha256' "$out/take.jsonl") ]]
ffprobe -v error -select_streams a:0 -show_entries stream=codec_name,sample_rate,channels,bits_per_raw_sample -of json 'audio/001 Fixture.m4a' |
    jq -e '.streams[0]|.codec_name=="alac" and .bits_per_raw_sample=="24" and .sample_rate=="48000" and .channels==2' >/dev/null
echo 'PASS T01 T04 T07 T17 both 201 occurrence orders, interruption and session 3 resume'
(cd empty; call empty convert 0 --dry-run)
assert empty '.[-1].data.reason=="empty" and any(.[];.type=="progress" and .data.total==null) and any(.[];.data.total==0)'
mkdir mixedFormats
cp silence.m4a mixedFormats/copy.m4a
cp fixture/plain.m4a mixedFormats/encode.m4a
(cd mixedFormats
    call passthrough convert 0 --format flac --passthrough aac
    cmp copy.m4a converted/copy.m4a
    [[ -s converted/encode.flac ]]
)
assert passthrough '.[-1].data.counts=={saved:2} and
    any(.[];.data.action=="encode" and .data.input_format=="ALAC" and .data.output_format=="FLAC") and
    any(.[];.data.action=="copy" and .data.input_format=="AAC" and .data.output_format=="AAC")'
long=$(printf '音%.0s' {1..55})
name="-${long}"$'\n"$(touch BAD)".m4a'
cp silence.m4a "single/$name"
(cd single
    call excluded convert 0 --format flac
    call copy convert 0 --format aac
    call existing convert 0 --format aac
    cmp "./$name" "converted/$name"
    [[ ! -e BAD ]]
    printf broken > broken.m4a
    call broken convert 1 --format aac --dry-run
)
assert excluded '.[-1].data.reason=="all_excluded"'
assert copy 'any(.[];.type=="verification" and .data.over==0 and .data.peak_dbfs==null)'
assert copy '.[-1].data.artifacts[0] | .verified and (.path|contains("\n"))'
assert existing '.[-1].data | .reason=="all_existing" and .artifacts==[]'
assert broken '.[-1].data.counts=={failed:1,existing:1}'
BOOMBOX_TOOLS_PATH=/usr/bin:/bin call missing convert 1 --dry-run
assert missing '.[-1].data.reason=="tool.missing"'
echo 'PASS T05 T14 T15 empty/excluded/existing/broken, literal UTF-8, missing dependency and capabilities'
for ((i=1;i<=201;i++)); do
    if ((i<=77)); then cp silence.m4a "many/$i.m4a"; else cp fixture/plain.m4a "many/$i.m4a"; fi
done
source "$root/tests/event_probe.sh"
install_probe "$work/hooks"
(cd many
    TEST_GATE="$work/open" PATH="$work/hooks:$PATH" call mp3 convert 0 --dry-run
    [[ -s $work/open && -d $work/open.started && $(wc -c < "$out/mp3.stderr") -gt 262144 ]]
    call flac convert 0 --dry-run --format flac
    call mix convert 0 --dry-run --format flac --passthrough aac
    call aac convert 0 --dry-run --format aac
    [[ ! -e converted ]]
    TEST_GATE="$work/int" TEST_SIGNAL=2 call sigint convert 130 --dry-run
    TEST_GATE="$work/term" TEST_SIGNAL=15 call sigterm convert 143 --dry-run
)
assert sigint '.[-1].data.reason=="sigint"'
assert sigterm '.[-1].data.reason=="sigterm"'
assert mp3 '[.[]|select(.type=="item_finished" and .data.action=="encode")]|length==201'
assert flac '.[-1].data.counts=={planned:124,excluded:77}'
for format in mix aac; do
    assert "$format" '[.[]|select(.type=="item_finished")|.data.action]|sort|group_by(.)|map(length)==[77,124]'
done
echo 'PASS T02 T03 T12 first scan observable before completion, 201 decisions x4, INT/TERM'
cd "$out"
names=()
for f in *.jsonl; do names+=("${f%.jsonl}"); done
/usr/bin/osascript -l JavaScript "$root/tests/event_client.js" "$root" "$out" "${names[@]}"
