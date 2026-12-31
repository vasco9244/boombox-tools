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
pcm() { ffmpeg -nostdin -v error -xerror -i "$1" -map 0:a -c:a pcm_s32le -f hash -hash sha256 -; }
ffmpeg -v error -nostdin -f lavfi -i sine=f=381:d=1 -c:a aac lib/video.m4a
echo '{"id":"item:1","title":"Demo","extractor_key":"Mock","formats":[{"vcodec":"none","acodec":"aac","format_id":"a","abr":128}]}' >lib/video.json
url=https://example.invalid/video
"$b" import "$url" --format json >import.json
jq -e '.imported==1' import.json
registered=$(jq -er '.[0].location' lib/registered.json)
ffprobe -v error -show_format -of json "$registered" >registered.tags
jq -e '.format.tags.comment==null' registered.tags
pcm "$registered" >input.pcm
shasum -a 256 "$registered" lib/video.m4a lib/registered.json >before.sha
cat >lib/catalog.json <<'CAT'
[{"kind":"album","id":"a","artist":"Artist","name":"Album","tracks":[{"id":"1","track":1,"title":"Demo","seconds":1}]},
 {"kind":"playlist","id":"p","name":"Mix","tracks":[{"id":"1","title":"Demo","seconds":1},{"id":"1","title":"Clip","seconds":1,"start":0.1,"stop":0.8}]}]
CAT
for codec in aac mp3; do
    "$b" config profile "$codec" "{\"formats\":[\"$codec\"]}" --format json >"$codec.json"
    for name in Album Mix; do
        dest="$name-$codec"
        mkdir "$dest"
        if [[ $name == Album ]]; then "$b" prepare "$name" --format json >"$dest.prepare"; fi
        approvedWrite "$b" "$name" --profile "$codec" --output "$dest" --format json >"$dest.saved"
        approvedWrite "$b" "$name" --profile "$codec" --output "$dest" --format json >"$dest.retry"
        jq -e '.new==0 and .existing==(.items|length) and .verified==.existing' "$dest.retry"
        for f in "$dest"/*/*; do
            ffprobe -v error -show_format -of json "$f" >"$dest-${f##*/}.json"
            jq -e '(.format.tags.comment//"")==""' "$dest-${f##*/}.json"
            if [[ $codec == aac && $f == *Demo* ]]; then pcm "$f" >"$dest.pcm"; cmp "$dest.pcm" input.pcm; fi
        done
        echo "PASS $dest"
    done
done
"$b" import "$url" --format json >again.json
jq -e '.existing==1 and .imported==0' again.json
shasum -a 256 -c before.sha
# A non-imported file can have a comment resembling an ID. Leave it alone.
ffmpeg -v error -nostdin -f lavfi -i sine=f=422:d=1 -c:a aac -metadata title=Local -metadata album=Local -metadata track=1 -metadata comment=boombox-tools:mock:mine lib/local.m4a
echo '[{"kind":"album","id":"l","name":"Local","tracks":[{"id":"2","title":"Local","track":1,"seconds":1,"file":"local.m4a"}]}]' >lib/catalog.json
for codec in aac mp3; do
    mkdir "$codec"
    approvedWrite "$b" Local --profile "$codec" --output "$codec" --format json >"$codec.saved"
    ffprobe -v error -show_format -of json "$codec"/*/* | jq -e '.format.tags.comment=="boombox-tools:mock:mine"'
done
cmp lib/local.m4a aac/*/*
echo "PASS reimport and user lookalike"
