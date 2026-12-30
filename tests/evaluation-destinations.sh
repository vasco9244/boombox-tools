#!/bin/bash
# Independent paths from registration to output. The only media here are
# fresh, uniquely labelled images, verified against the backing file.
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd -P)
b=$1
qa=$2
[[ $b == /* && $qa == /* && -x $qa/tty && -f $qa/passed ]]
"$b" --capabilities | jq -e '.fixtures and .internal and .full_replace' >/dev/null
source "$here/image_identity.sh"
work=$(mktemp -d "$qa/destinations.XXXXXXXX")
cd "$work"
volume=BB$(uuidgen | cut -c1-8)
card=/Volumes/$volume
export COPYFILE_DISABLE=1 BOOMBOX_TEST_VOLUME=$volume
[[ $volume =~ ^BB[A-F0-9]{8}$ && ! -e $card && ! -L $card ]]
card_image=$work/first.dmg
cleanup() {
    local rc=$? node
    trap - EXIT
    cd "$work"
    if node=$(image_entity "$card_image" "$card"); then hdiutil detach -quiet "$node" || rc=1; fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
identity() {
    verify_card
    local node
    node=$(image_entity "$card_image" "$card")
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$card_image" "$node" "$card" "$volume" "$(field "$work/card.plist" VolumeUUID)" >>"$work/identity.tsv"
    cp "$work/images.plist" "$work/$1-images.plist"
    cp "$work/card.plist" "$work/$1-card.plist"
}
attach() {
    [[ ! -e $card && ! -L $card && ! -e $card_image ]]
    hdiutil create -quiet -size 96m -layout MBRSPUD -fs ExFAT -volname "$volume" "$card_image"
    [[ ! -e $card && ! -L $card ]]
    hdiutil attach -quiet -nobrowse "$card_image"
    identity "$1"
}
wait_for() {
    local i
    for ((i=0; i<1500; i++)); do
        if [[ -f $1 ]]; then return; fi
        sleep 0.02
    done
    return 1
}
pcm() { ffmpeg -v error -nostdin -xerror -i "$1" -map 0:a:0 -c:a pcm_s32le -f hash -hash sha256 -; }
mkdir input
ffmpeg -v error -nostdin -f lavfi -i sine=f=410:d=1 -c:a flac input/1.flac
ffmpeg -v error -nostdin -f lavfi -i sine=f=530:d=1 -c:a libmp3lame -b:a 128k -metadata comment="User text" input/2.mp3
ffmpeg -v error -nostdin -f lavfi -i sine=f=650:d=1 -c:a flac input/3.flac
chmod 444 input/*
chmod 555 input
shasum -a 256 input/* >before.sha256
for mode in cold warm; do
    mkdir "$work/$mode"
    cd "$work/$mode"
    export HOME=$PWD/home BOOMBOX_FIXTURE=$PWD/lib XDG_CONFIG_HOME=$PWD/config XDG_CACHE_HOME=$PWD/cache
    mkdir home lib saved
    echo "$mode" >lib/library-id
    echo '[]' >lib/catalog.json
    [[ ! -e config && ! -e cache && ! -e lib/registered.json ]]
    "$b" import "$work/input" --events >import.ndjson
    jq -se '.[-1].imported==3' import.ndjson
    jq -e 'length==3 and ([.[].id]|unique|length)==3' lib/registered.json
    jq '[{kind:"playlist",name:"Pair",id:"list",tracks:[.[]|{id,title,seconds:1}]}]' lib/registered.json >lib/catalog.json
    "$b" config profile Test '{"formats":["mp3"],"max_bitrate":192}' --format json >profile
    "$b" config default Test --format json >default
    if [[ $mode == cold ]]; then
        echo untouched >saved/unrelated
        [[ ! -d config/boombox-tools/jobs ]]
        for pass in first retry; do
            "$b" write Pair --items 1,2 --output saved --format json >"$pass.json"
            jq -e '.verified==2 and .mode=="folder" and [.items[].operation]==["convert","copy"]' "$pass.json"
            (cd saved; shasum -a 256 Pair/* unrelated) >"$pass.sha256"
        done
        jq -e '.new==2' first.json
        jq -e '.new==0 and .existing==2' retry.json
        cmp first.sha256 retry.sha256
        [[ $(cat saved/unrelated) == untouched ]]
        ffmpeg -v error -nostdin -i "$(jq -er '.[0].location' lib/registered.json)" -map 0:a:0 -c:a libmp3lame -b:a 192k ref.mp3
        pcm ref.mp3 >1.expected
        pcm "$(jq -er '.[1].location' lib/registered.json)" >2.expected
    else
        "$b" prepare Pair --items 1,2 --format json >prepare.json
        jq -e '.selected==2 and .new_recording_count==0' prepare.json
        attach first
        (cd "$card"; verify_card; echo "old" >previous)
        shasum -a 256 "$card/previous" >old.sha256
        # A recording confirmation does not authorize replacement.
        cp lib/catalog.json saved-list
        cp "$qa/music/take.m4a" lib/
        jq '.+[{kind:"playlist",name:"Take",id:"r",tracks:[{id:"r1",title:"Tone",protected:true,seconds:0.4}]}]' saved-list >lib/catalog.json
        verify_card
        rc=0
        "$qa/tty" RECORD-ONLY "$b" write Take --volume "$volume" >record-only.log || rc=$?
        [[ $rc == 130 ]]
        grep -q 'Type yes to continue' record-only.log
        grep -q 'exact volume name' record-only.log
        grep -q 'Cancelled. No erase' record-only.log
        verify_card
        shasum -a 256 -c old.sha256
        [[ $(find cache/boombox-tools/recordings -name '*.m4a' | wc -l) -eq 1 ]]
        cp saved-list lib/catalog.json
        # Exchange two independently created images at the actual confirmation.
        BB_TEST_GATE="$PWD/gate" "$qa/tty" "$volume" "$b" write Pair --items 1,2 --volume "$volume" >swap.log &
        pid=$!
        wait_for gate.ready
        identity waiting
        shasum -a 256 -c old.sha256
        for n in 0 1; do
            file=$(jq -er ".items[$n].relative_path" "$work/cold/first.json")
            staged=$(find cache -name "output-$n.mp3" | while read -r candidate; do
                if cmp -s "$candidate" "$work/cold/saved/$file"; then echo "$candidate"; fi
            done)
            [[ -s $staged ]]
            shasum -a 256 "$staged" >>waiting.sha256
        done
        verify_card
        node=$(image_entity "$card_image" "$card")
        # The writer pins the volume with an open descriptor.
        hdiutil detach -quiet -force "$node"
        card_image=$work/second.dmg
        attach second
        [[ $(field "$work/first-card.plist" VolumeUUID) != "$(field "$work/second-card.plist" VolumeUUID)" ]]
        (cd "$card"; verify_card; echo second >other)
        shasum -a 256 "$card/other" >second.sha256
        touch gate.continue
        rc=0
        wait "$pid" || rc=$?
        [[ $rc == 1 ]]
        identity refused
        grep -q 'ERROR' swap.log
        shasum -a 256 -c second.sha256
        [[ ! -e "$card/Pair" ]]
        echo 'PASS C10 preapproval bytes, recording only, hot swap'
        "$qa/tty" "$volume" "$b" write Pair --items 1,2 --volume "$volume" >write.log
        identity readback
        [[ ! -e "$card/other" && $(find "$card/Pair" -type f|wc -l) -eq 2 ]]
        (cd "$card"; shasum -a 256 Pair/*) >readback.sha256
        (cd "$work/cold/saved"; shasum -a 256 -c "$work/warm/readback.sha256")
    fi
    for i in 1 2; do
        f=$(jq -er ".items[$((i-1))].relative_path" "$work/cold/first.json")
        path=$PWD/saved/$f
        if [[ $mode == warm ]]; then path=$card/$f; fi
        cmp "$path" "$work/cold/saved/$f"
        ffprobe -v error -show_format -show_streams -of json "$path" >"$i.probe"
        jq -e --arg i "$i" '.format.tags|.album=="Pair" and .title==$i and .track==($i+"/2")' "$i.probe"
        jq -e --arg i "$i" '(.format.tags.comment//"")== (if $i=="2" then "User text" else "" end)' "$i.probe"
        registered=$(jq -er ".[$((i-1))].location" lib/registered.json)
        ffprobe -v error -show_format -of json "$registered" >"$i.registration"
        jq -e --arg i "$i" '(.format.tags.comment//"")== (if $i=="2" then "User text" else "" end)' "$i.registration"
        pcm "$path" >"$i.pcm"
        cmp "$work/cold/$i.expected" "$i.pcm"
    done
done
(cd "$work"; shasum -a 256 -c before.sha256)
echo 'PASS C05 direct and prepared paths, tags, PCM and all bytes'

# Same medium, non-destructive folder output. Check unselected references.
identity folder
(cd "$card"; verify_card; mkdir target; echo keep >target/unrelated)
shasum -a 256 "$card/target/unrelated" "$card"/Pair/* >prior.sha256
"$b" write Pair --items 1,2 --output "$card/target" --events >folder.ndjson
jq -se '.[-1]|.verified==2 and .mode=="folder" and .erase==null' folder.ndjson
verify_card
shasum -a 256 -c prior.sha256
for f in "$card"/Pair/*; do cmp "$f" "$card/target/Pair/${f##*/}"; done
cp lib/registered.json initial.json
jq --arg p "$card/Pair/001 1.mp3" '.+[{id:"other",location:$p}]' initial.json >lib/registered.json
if "$b" write Pair --output "$card/Pair" --format json >protected.json; then exit 1; fi
jq -e '.reason=="storage.protected"' protected.json
cp initial.json lib/registered.json
if "$b" write Pair --output "$XDG_CONFIG_HOME" --format json >managed.json; then exit 1; fi
jq -e '.reason=="storage.protected"' managed.json
identity folderSwap
(cd "$card"; verify_card; mkdir empty; echo initial >empty/sentinel)
"$b" write Pair --output "$card/empty" --events >folder-swap.ndjson &
pid=$!
for ((i=0;i<1000;i++)); do
    if grep -q '"stage":"stage"' folder-swap.ndjson; then break; fi
    sleep 0.01
done
[[ $i -lt 1000 ]]
(cd "$card"; mv empty moved; mkdir empty; echo new >empty/sentinel)
rc=0
wait "$pid" || rc=$?
[[ $rc == 1 ]]
jq -se '.[-1]|.reason=="output.changed" and .mode=="folder" and .erase==null' folder-swap.ndjson
identity preserved
[[ $(cat "$card/moved/sentinel") == initial && $(cat "$card/empty/sentinel") == new ]]
[[ ! -e "$card/moved/Pair" && ! -e "$card/empty/Pair" ]]
shasum -a 256 -c prior.sha256
node=$(image_entity "$card_image" "$card")
hdiutil detach -quiet "$node"
if "$b" write Pair --output "$card/target" --format json >offline.json; then exit 1; fi
[[ ! -e $card && ! -L $card ]]
jq -e '.reason=="output.unavailable" and .erase==null' offline.json
# Read back the original image after the swap, independently of the replacement.
card_image=$work/first.dmg
hdiutil attach -quiet -nobrowse -readonly "$card_image"
identity original
shasum -a 256 -c old.sha256 >original-readback.log
[[ ! -e "$card/Pair" && ! -e "$card/Take" ]]
echo 'PASS C11 folder write, protection, swap and offline destination'
