#!/bin/bash
set -euo pipefail
umask 077
app=$1
work=$2
here=$(cd "$(dirname "$0")" && pwd -P)
bin="$app/Contents/MacOS"
[[ $app == /* && $work == /* && ! -e $work && ! -L $work ]] || exit 1
"$bin/boombox" --capabilities | jq -e '.fixtures and .approval_events==1' >/dev/null
mkdir -m 700 "$work"
cd "$work"
work=$(pwd -P)
export HOME="$work/home" XDG_CONFIG_HOME="$work/config" XDG_CACHE_HOME="$work/cache" COPYFILE_DISABLE=1
export BOOMBOX_FIXTURE="$work/music" BB_GUI_TEST="$work"
mkdir home input music out broken large
bash "$here/gui-take.sh" generate "$work/music/take.m4a" >take-probe.json
printf 'corrupt' > broken/bad.flac
ffmpeg -nostdin -v error -f lavfi -i sine=frequency=750:duration=0.6 -c:a flac broken/good.flac
touch .new-gui-test
echo isolated > music/library-id
echo '[]' > music/catalog.json
# Exercise actual sheet dismissal, CLI cleanup and process exit before other jobs.
mkdir startup
(
    cd startup
    mkdir home music
    touch .new-gui-test
    export HOME=$PWD/home XDG_CONFIG_HOME=$PWD/config XDG_CACHE_HOME=$PWD/cache
    export BOOMBOX_FIXTURE=$PWD/music BB_GUI_TEST=$PWD BB_GUI_CANCEL_SETUP=1
    "$bin/BoomboxGUI" >gui.stdout 2>gui.stderr
    [[ -s cancel-start && ! -e config/boombox-tools/settings.json ]]
    echo "PASS first setup cancelled, app terminated without saving"
)
for n in 1 3; do
    ffmpeg -nostdin -v error -f lavfi -i sine=frequency=$((200*n)):duration=0.4 -c:a flac "input/$n.flac"
done
ffmpeg -nostdin -v error -f lavfi -i sine=frequency=440:duration=0.4 -c:a libmp3lame -b:a 128k input/2.mp3
chmod 444 input/*
chmod 555 input
shasum -a 256 input/* >sources.sha256
volume=BB$(uuidgen|cut -c1-8)
export BOOMBOX_TEST_VOLUME=$volume
card=/Volumes/$volume
card_image="$work/test.dmg"
[[ ! -e $card && ! -L $card && $volume =~ ^BB[A-F0-9]{8}$ ]] || exit 1
source "$here/image_identity.sh"
cleanup() {
    local rc=$? node
    trap - EXIT
    if [[ -n $pid ]] && kill -0 "$pid" 2>/dev/null; then kill "$pid" || :; fi
    if node=$(image_entity "$card_image" "$card"); then hdiutil detach -quiet "$node" || rc=1; fi
    exit "$rc"
}
pid=
trap cleanup EXIT
hdiutil create -quiet -size 96m -layout MBRSPUD -fs ExFAT -volname "$volume" "$card_image"
[[ ! -e $card && ! -L $card ]] || exit 1
hdiutil attach -quiet -nobrowse "$card_image"
verify_card
node=$(image_entity "$card_image" "$card")
printf '%s\t%s\t%s\t%s\n' "$card_image" "$node" "$card" "$volume" >identity.tsv
cp images.plist mounted.plist
cp card.plist attached.plist
mkdir "$card/subfolder"
printf keep >"$card/neighbor.pdf"
printf previous >"$card/subfolder/previous.mp3"
"$bin/BoomboxGUI" >gui.stdout 2>gui.stderr &
pid=$!
waitfor() {
    for ((i=0;i<6000;i++)); do
        [[ ! -s $1 && ! -f $1 ]] || return 0
        kill -0 "$pid" || { wait "$pid"; exit 1; }
        sleep .1
    done
    exit 1
}
waitfor import.status
jq -se '.[-1].imported==3' import.ndjson
jq '[{kind:"playlist",id:"10",name:"Mix",tracks:map({id,title,seconds:0.4})},
 {kind:"playlist",id:"20",name:"Repeated",tracks:[{id:"r",title:"Example",protected:true,seconds:180},{id:"r",title:"Example",protected:true,seconds:180}]},
 {kind:"playlist",id:"22",name:"Optional recording",tracks:[{id:"r",title:"Example",protected:true,seconds:180},(.[0]|{id,title,seconds:0.4})]},
 {kind:"playlist",id:"21",name:"New recording",tracks:[{id:"new",title:"New",protected:true,seconds:180}]},
 {kind:"playlist",id:"30",name:"Large",tracks:[range(200) as $n | .[$n%2] | {id,title:("同じ曲の長いタイトルと出現位置を確認するテスト曲 — A very long track name "+($n|tostring)),seconds:0.4}]},
 {kind:"album",id:"40",name:"Mix",artist:"A",tracks:[{id:"3",title:"Third",seconds:0.4,track:1}]}]' music/registered.json > music/catalog.json
touch listed
waitfor waiting
verify_card
[[ $(cat "$card/subfolder/previous.mp3") == previous ]] || exit 1
touch authorize-image
wait "$pid"
pid=
verify_card
[[ ! -e "$card/subfolder/previous.mp3" && $(cat "$card/neighbor.pdf") == keep ]] || exit 1
jq -se '.[-1]|.new==2 and .verified==2 and [.items[].operation]==["convert","copy"]' write.ndjson
jq -se '.[-1]|.new==0 and .existing==2 and .verified==2' retry.ndjson
jq -se '.[-1]|.new==2 and .verified==2 and .media_state=="verified"' replace.ndjson
for dir in out "$card"; do
    [[ $(find "$dir" -type f -name '*.mp3' ! -name '._*'|wc -l) -eq 2 ]] || exit 1
done
for n in 0 1; do
    rel=$(jq -sr ".[-1].items[$n].relative_path" write.ndjson)
    cmp "out/$rel" "$card/subfolder/$rel"
    shasum -a 256 "out/$rel" "$card/subfolder/$rel" >>output.sha256
    ffprobe -v error -show_streams -show_format -of json "out/$rel" >"readback$n.json"
done
jq -se '.[-1].recording_duration_seconds==180' recPlan.ndjson
jq -se '.[-1].recording_duration_seconds==0' reuse.ndjson
jq -se 'all(.type!="approval" and .type!="recorded") and (.[-1]|.status=="ok" and .new_recording_count==0 and .reuse_count==1 and .items[0].action=="reuse")' again.ndjson
jq -se '([.[]|select(.type=="approval")|.kind]==["record"]) and ([.[].run_id]|unique|length)==1 and .[-1].status=="cancelled" and .[-1].media_state==null and all(.[];.destination==null) and (.[-1].deleted//0)==0 and (.[-1].written//0)==0' record-only.ndjson
jq -se '.[-1].audio.codec=="alac"' info.ndjson
mkdir standalone
"$bin/boombox" write --selection "$(jq -sr '.[-1].selection_id' select.ndjson)" --profile Test --stage --format json > solo-ready.json
jq -se '[.[]|select(.type=="ready")]|length==1' first-files.ndjson
"$bin/boombox" write --prepared "$(jq -er .prepared_id solo-ready.json)" --output standalone --dry-run --format json > solo-plan.json
bash "$here/folder-client.sh" "$bin/boombox" add "$work/solo" --prepared "$(jq -er .prepared_id solo-ready.json)" --output standalone
cp solo/result solo-result.json
jq -S '.items' solo-plan.json > solo-items.json
jq -sS '.[-1].items' plan.ndjson > gui-items.json
cmp solo-items.json gui-items.json
diff -rq standalone out
jq -se '.[-1].jobs|length>0' jobs.ndjson
test -s reload.pass
jq -se '.[-1].status=="partial"' partial.ndjson
if [[ ${BB_GUI_SCALE:-0} == 1 ]]; then
    jq -se '.[-1].verified==200 and .[-1].new==200' scale.ndjson
    jq -se '.[-1].verified==200 and .[-1].existing==200 and .[-1].new==0' scale-retry.ndjson
    jq -sr '.[-1].items[] | .sha256+"  large/"+.relative_path' scale.ndjson >large.sha256
    shasum -a 256 -c large.sha256 >large.check
fi
shasum -a 256 -c sources.sha256
echo 'PASS GUI import 3 / selected 2 / direct write / retry / prepare / isolated image / readback'
