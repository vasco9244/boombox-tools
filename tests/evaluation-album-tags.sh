#!/bin/bash
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd -P)
source "$here/approved-write.sh"
b=$1
out=$2
[[ $b == /* && $out == /* && ! -e $out && ! -L $out ]]
"$b" --capabilities | jq -e '.internal and .fixtures and .version=="1.9.1-dev"' >/dev/null
mkdir "$out"
cd "$out"
sandbox() {
    export HOME=$PWD/home BOOMBOX_FIXTURE=$PWD/lib XDG_CONFIG_HOME=$PWD/config XDG_CACHE_HOME=$PWD/cache
    mkdir home lib
    echo sandbox >lib/library-id
    echo '[]' >lib/catalog.json
}
sandbox
swiftc -module-cache-path "$here/../build/evaluation-modules" "$here/evaluation_terminal.swift" -o tty
pcm() { ffmpeg -nostdin -v error -xerror -i "$1" -map 0:a -c:a pcm_s32le -f hash -hash sha256 -; }
fail=0
for initial in 2 0; do
    mkdir "$initial"
    cd "$initial"
    sandbox
    for codec in alac flac aac mp3; do
        "$b" config profile "$codec" "{\"formats\":[\"$codec\"]}" --format json >"$codec.json"
    done
    "$b" config default alac --format json >default.json
    cat >lib/catalog.json <<EOF
[{"kind":"album","name":"Album","id":"1","artist":"Band","tracks":[{"id":"a","title":"Test","track":4,"disc":$initial,"seconds":1,"protected":true}]}]
EOF
    cp lib/catalog.json original.json
    ffmpeg -nostdin -v error -f lavfi -i sine=f=411:d=1 -ac 2 -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 \
        -metadata title=Test -metadata album=Album -metadata artist=Band -metadata album_artist=Band \
        -metadata track=4 -metadata disc="$initial" lib/take.m4a
    "$out/tty" yes "$b" prepare Album >approval
    mkdir prior
    approvedWrite "$b" Album --output prior --format json >prior.json
    pcm lib/take.m4a >input.pcm
    shasum -a 256 lib/take.m4a prior/*/* cache/boombox-tools/recordings/* >before.sha
    for current in 0 3; do
        jq --argjson d "$current" '.[0].tracks[0].disc=$d' original.json >lib/catalog.json
        for codec in alac flac aac mp3; do
            name=$initial-$current-$codec
            mkdir "$name"
            approvedWrite "$b" Album --profile "$codec" --output "$name" --events >"$name.events"
            jq -se --argjson d "$current" --arg codec "$codec" '.[-1] | .status=="ok" and .new_recording_count==0 and .verified==1 and
              (.items[0]|.disc==$d and .track==4 and .operation==(if $codec=="alac" then "copy" else "convert" end) and .state=="saved_verified")' "$name.events" >/dev/null
            file="$name/$(jq -sr '.[-1].items[0].relative_path' "$name.events")"
            ffprobe -v error -show_format -of json "$file" >"$name.tags"
            shasum -a 256 "$file" >"$name.sha"
            pcm "$file" >"$name.pcm"
            if [[ $codec == alac || $codec == flac ]]; then cmp input.pcm "$name.pcm"; fi
            approvedWrite "$b" Album --profile "$codec" --output "$name" --format json >"$name.retry"
            jq -e '.existing==1 and .new==0 and .new_recording_count==0 and .items[0].state=="existing_verified"' "$name.retry" >/dev/null
            shasum -a 256 -c "$name.sha" >/dev/null
            if jq -e --arg d "$current" '.format.tags|with_entries(.key|=ascii_downcase)|
              .title=="Test" and .album=="Album" and .artist=="Band" and .album_artist=="Band" and .track=="4" and
              (if $d=="0" then has("disc")|not else .disc==$d end)' "$name.tags" >/dev/null; then
                echo "PASS $name"
            else echo "FAIL $name"; fail=1; fi
        done
        if [[ $initial == 2 && $current == 0 ]]; then
            mkdir -p 'stale/Band - Album'
            stale="stale/$(jq -r .items[0].relative_path prior.json)"
            cp lib/take.m4a "$stale"
            rc=0
            approvedWrite "$b" Album --output stale --format json >stale.json || rc=$?
            cmp lib/take.m4a "$stale"
            if [[ $rc == 1 ]] && jq -e '.items[0]|.state=="conflict" and .reason=="output.tags"' stale.json >/dev/null; then
                echo 'PASS invalid existing take'
            else echo 'FAIL invalid existing take'; fail=1; fi
            converted="2-0-mp3"
            file="$converted/$(jq -er '.items[0].relative_path' "$converted.retry")"
            hash=$(jq -er '.items[0].sha256' "$converted.retry")
            ticket=$(grep -l "$hash" config/boombox-tools/jobs/check-*.json)
            cp "$file" new.mp3
            ffmpeg -nostdin -v error -i new.mp3 -c copy -metadata disc=2 old.mp3
            cp old.mp3 "$file"
            jq --arg hash "$(shasum -a 256 old.mp3 |cut -d' ' -f1)" '.output=$hash' "$ticket" >receipt
            cp receipt "$ticket"
            rc=0
            approvedWrite "$b" Album --profile mp3 --output "$converted" --format json >stale-mp3.json || rc=$?
            cmp old.mp3 "$file"
            cmp receipt "$ticket"
            if [[ $rc == 1 ]] && jq -e '.items[0].state=="conflict" and .items[0].reason=="output.tags"' stale-mp3.json >/dev/null; then
                echo "PASS stale converted receipt"
            else echo "FAIL stale converted receipt"; fail=1; fi
        fi
    done
    jq 'del(.[0].artist)' original.json >lib/catalog.json
    mkdir cleared
    approvedWrite "$b" Album --output cleared --format json >cleared.json
    ffprobe -v error -show_format -of json cleared/*/* >cleared.tags
    if jq -e '.format.tags|.artist==null and .album_artist==null' cleared.tags >/dev/null; then
        echo "PASS clear artist $initial"
    else echo "FAIL clear artist $initial"; fail=1; fi
    shasum -a 256 -c before.sha >/dev/null
    cd ..
done
exit "$fail"
