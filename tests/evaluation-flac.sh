#!/bin/bash
# Synthetic tracks, private Music stand-in. Run after evaluation.sh.
set -euo pipefail
umask 077
b=$1
base=$2
[[ $b == /* && $base == /* && -x $base/tty && -f $base/passed ]]
"$b" --capabilities | jq -e '.fixtures and .internal' >/dev/null
t=$(mktemp -d "$base/flac.XXXXXXXX")
echo "$t"
cd "$t"
export XDG_CONFIG_HOME="$PWD/config" XDG_CACHE_HOME="$PWD/cache" BOOMBOX_FIXTURE="$PWD/media" HOME="$PWD/home"
mkdir home input media
echo test > media/library-id
echo '[]' > media/catalog.json
ffmpeg -v error -f lavfi -i color=navy:size=384x384 -frames:v 1 art.jpg
for rate in 44100 96000; do
    if [[ $rate == 44100 ]]; then fmt=s16; else fmt=s32;fi
    ffmpeg -v error -f lavfi -i "sine=f=640:d=0.4:r=$rate" -i art.jpg -map 0:a -map 1:v -c:v copy -disposition:v attached_pic -c:a flac -sample_fmt "$fmt" -ac 2 -metadata title="Track $rate" -metadata artist="QA Group" -metadata album=QA -metadata track=1 -metadata disc=1 "input/$rate.flac"
done
cp input/44100.flac input/.ignore.flac
ln -s 96000.flac input/linked.flac
mkdir input/nested
cp input/96000.flac input/nested/skip.flac
chmod 444 input/*.flac
chmod 555 input
find input -print | sort > files.before
find input -type f -exec shasum -a 256 {} + | sort > sha.before
"$b" import input --dry-run --format json > plan.json
jq -e '.planned==2' plan.json
[[ ! -e media/registered.json && ! -e config && ! -e cache ]]
"$b" import input --format json > import.json
jq -e '.imported==2' import.json
"$b" import input --format json > retry.json
jq -e '.imported==0 and .existing==2' retry.json
for rate in 44100 96000; do
    stored=$(jq -er --arg title "Track $rate" '.[]|select(.title==$title)|.location' media/registered.json)
    src=input/$rate.flac
    ffprobe -v error -show_streams -show_format -of json "$stored" > "$rate.json"
    jq -e --arg rate "$rate" '.format.tags.title==("Track "+$rate) and .format.tags.artist=="QA Group" and .format.tags.album=="QA" and .format.tags.track=="1" and .format.tags.disc=="1" and (.streams[]|select(.codec_type=="audio")|.codec_name=="alac" and .channels==2 and .sample_rate==$rate and .bits_per_raw_sample==(if $rate=="44100" then "16" else "24" end))' "$rate.json"
    for input in "$src" "$stored"; do
        ffmpeg -nostdin -v error -i "$input" -map 0:v -c:v copy -f hash -hash sha256 -
        ffmpeg -nostdin -v error -i "$input" -map 0:a -c:a pcm_s32le -f hash -hash sha256 -
    done > "$rate.hash"
    awk 'NR<=2{h[NR]=$0} NR>2 && h[NR-2]!=$0 {exit 1} END{if(NR!=4)exit 1}' "$rate.hash"
done
find input -print |sort |diff files.before -
find input -type f -exec shasum -a 256 {} + |sort|diff sha.before -
echo "PASS 2 FLAC -> ALAC, rate/depth/channels, tags, artwork and PCM, nested/links/hidden"
mkdir partial
printf broken > partial/a.mp3
cp input/44100.flac partial/b.flac
ffmpeg -v error -f lavfi -i sine=f=360:d=0.4 partial/c.flac
if (cd partial; "$b" import . --format json > ../mixed.json); then exit 1;fi
jq -e '.status=="partial" and .existing==1 and .imported==1 and .failed==1' mixed.json
echo 'PASS partial, existing and success'
