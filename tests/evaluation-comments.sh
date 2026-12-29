#!/bin/bash
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd -P)
b=$1
out=$2
[[ $b == /* && $out == /* && ! -e $out && ! -L $out ]]
"$b" --capabilities | jq -e '.internal and .fixtures and .version=="1.9.0-dev"' >/dev/null
mkdir "$out"
cd "$out"
sandbox() {
    export HOME=$PWD/home BOOMBOX_FIXTURE=$PWD/lib XDG_CONFIG_HOME=$PWD/config XDG_CACHE_HOME=$PWD/cache
    mkdir home lib
    echo sandbox >lib/library-id
    echo '[]' >lib/catalog.json
}
sandbox
pcm() { ffmpeg -nostdin -v error -xerror -i "$1" -map 0:a -c:a pcm_s32le -f hash -hash sha256 -; }
comment() { ffprobe -v error -show_format -of json "$1" | jq -r '.format.tags|with_entries(.key|=ascii_downcase)|.comment//""'; }
fail=0
for note in empty text; do
    for mode in cold prepared; do
        mkdir "$note-$mode"
        cd "$note-$mode"
        sandbox
        mkdir input
        expected=
        if [[ $note == text ]]; then expected=$'Notes\nboombox-tools:file:abc\nboombox-tools:mock:keep'; fi
        ffmpeg -v error -nostdin -f lavfi -i sine=f=401:d=1 -metadata comment="$expected" -c:a flac input/1.flac
        ffmpeg -v error -nostdin -f lavfi -i sine=f=502:d=1 -metadata comment="$expected" -c:a libmp3lame -b:a 128k input/2.mp3
        shasum -a 256 input/* >input.sha
        "$b" import input --format json >import.json
        jq -e '.imported==2' import.json >/dev/null
        jq '[{kind:"playlist",name:"Pair",id:"p",tracks:[.[]|{id,title,seconds:1}]},
             {kind:"album",name:"Album",artist:"Test",id:"a",tracks:[.[]|{id,title,seconds:1,track:(.id|tonumber)}]}]' lib/registered.json >lib/catalog.json
        "$b" config profile P '{"formats":["mp3"],"max_bitrate":192}' --format json >profile.json
        "$b" config default P --format json >default.json
        shasum -a 256 lib/registered.json lib/*/*/* >registered.sha
        for group in Pair Album; do
            mkdir "$group"
            if [[ $mode == prepared ]]; then "$b" prepare "$group" --format json >"$group.prepare"; fi
            "$b" write "$group" --output "$group" --events >"$group.events"
            jq -se '.[-1]|.verified==2 and .new==2 and [.items[].operation]==["convert","copy"]' "$group.events" >/dev/null
            shasum -a 256 "$group"/*/* >"$group.sha"
            "$b" write "$group" --output "$group" --format json >"$group.retry"
            jq -e '.existing==2 and .new==0 and .verified==2' "$group.retry" >/dev/null
            shasum -a 256 -c "$group.sha" >/dev/null
            for i in 0 1; do
                file="$group/$(jq -er ".items[$i].relative_path" "$group.retry")"
                registered=$(jq -er ".[$i].location" lib/registered.json)
                marker="boombox-tools:file:$(awk -v n=$((i+1)) 'NR==n{print $1}' input.sha)"
                [[ $(jq -er ".[$i].marker" lib/registered.json) == "$marker" ]]
                [[ $(comment "$registered") == "$expected"${expected:+$'\n'}"$marker" ]]
                ffprobe -v error -show_format -of json "$file" >"$group.$i.tags"
                pcm "$file" >"$group.$i.pcm"
                if [[ $i == 1 ]]; then pcm "$registered" >source.pcm; cmp "$group.$i.pcm" source.pcm; fi
                if [[ $(comment "$file") == "$expected" ]]; then echo "PASS $note $mode $group $i"
                else echo "FAIL $note $mode $group $i"; fail=1; fi
            done
        done
        "$b" import input --format json >retry.json
        jq -e '.existing==2 and .imported==0' retry.json >/dev/null
        shasum -a 256 -c input.sha registered.sha >/dev/null
        cd ..
    done
done
# Do not accept an exact copy of a marked input, even without a receipt.
cd text-cold
export HOME=$PWD/home BOOMBOX_FIXTURE=$PWD/lib XDG_CONFIG_HOME=$PWD/config XDG_CACHE_HOME=$PWD/cache
mkdir -p 'existing/Test - Album'
marked=$(jq -er '.[1].location' lib/registered.json)
stale="existing/$(jq -er '.items[1].relative_path' Album.retry)"
cp "$marked" "$stale"
rc=0
"$b" write Album --output existing --format json >stale.json || rc=$?
cmp "$marked" "$stale"
if [[ $rc == 1 && $(find existing -type f | wc -l) -eq 1 ]] && jq -e '.items[1].state=="conflict"' stale.json >/dev/null; then
    echo "PASS stale"
else echo "FAIL stale"; fail=1; fi
# Simulate an old, matching receipt for a playlist with a leaked comment.
# Only edit test-owned copies, never the registration or archived evidence.
file="Pair/$(jq -er '.items[1].relative_path' Pair.retry)"
hash=$(jq -er '.items[1].sha256' Pair.retry)
ticket=$(grep -l "$hash" config/boombox-tools/jobs/check-*.json)
cp "$file" good.mp3
ffmpeg -v error -nostdin -i good.mp3 -c copy -metadata "comment=$(comment "$marked")" old.mp3
cp old.mp3 "$file"
jq --arg hash "$(shasum -a 256 old.mp3 |cut -d' ' -f1)" '.output=$hash' "$ticket" >ticket
cp ticket "$ticket"
rc=0
"$b" write Pair --output Pair --format json >leaked.json || rc=$?
cmp old.mp3 "$file"
cmp ticket "$ticket"
if [[ $rc == 1 ]] && jq -e '.items[1].state=="conflict" and .items[1].reason=="output.tags"' leaked.json >/dev/null; then
    echo "PASS leaked receipt"
else echo "FAIL leaked receipt"; fail=1; fi
cd ..
exit "$fail"
