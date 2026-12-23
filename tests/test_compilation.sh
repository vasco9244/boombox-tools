#!/bin/bash
# Exercise both packaged producers, the config file and the actual encoders.
set -euo pipefail
bin=$(cd "${BOOMBOX_TEST_PACKAGE:?}/bin" && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/compilation.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'echo "compilation failed at $LINENO" >&2' ERR
cd "$work"
export XDG_CONFIG_HOME=$PWD/config
mkdir -p config/boombox-tools fixtures
cfg() { "$bin/boombox-config" "$@"; }
file=config/boombox-tools/config.json
echo '{"schema_version":1,"profiles":{"A":{"format":"mp3"},"B":{"format":"flac"}},"default_profile":"A"}' > "$file"
cfg --preferences | jq -e '.language=="auto" and .playlist_album_artist=="Various Artists" and (.artist_configured|not)'
artist='DJ "One" 夏'
album='春 / 夏 #1'
cfg --playlist-album-artist "$artist"
cfg --set-language en
cfg --use B
cfg --preferences | jq -e --arg a "$artist" '.language=="en" and .playlist_album_artist==$a'
cfg --clear-language
cfg --use A
jq -e '(.profiles|length)==2 and .default_profile=="A" and .playlist_album_artist!=null' "$file"
ff() { ffmpeg -nostdin -v error -xerror -n "$@"; }
for i in 1 2 3 4; do
    ff -f lavfi -i "color=0x${i}03456:s=80x80" -frames:v 1 "fixtures/$i.jpg"
    ff -f lavfi -i "sine=frequency=$((200*i)):duration=1" -i "fixtures/$i.jpg" -map 0:a -map 1:v \
      -c:a alac -c:v copy -disposition:v attached_pic -metadata title="Song $i" -metadata artist="Artist $i" \
      -metadata album="Album $i" -metadata track=9 -metadata disc=2 "fixtures/$i.m4a"
done
shasum -a 256 fixtures/*.m4a >before
jq -n --arg album "$album" '[{id:"AB",kind:"playlist",name:$album,tracks:[(1,2,3,4,1) as $i |
    {id:($i|tostring),title:"Song \($i)",seconds:1,file:"\($i).m4a",protected:($i%2==0)}]}]' >original
run() { "$bin/boombox-$1" --self-test-catalog "$work/fixtures" --playlist-id AB --output "$2"; }
audio() { ff -i "$1" -map 0:a -c copy -f hash -hash sha256 -; }
tags() {
    local path=$1 num=$2 i=$3
    ffprobe -v error -show_entries format_tags -of json "$path" | jq -e --arg a "$artist" --arg b "$album" --arg n "$num/5" --arg i "$i" '
       .format.tags|with_entries(.key|=ascii_downcase)|
       .album==$b and .album_artist==$a and .compilation=="1" and .disc=="1/1" and .track==$n and
       .title=="Song "+$i and .artist=="Artist "+$i' >/dev/null
    ff -i "$path" -map 0:v -c copy -frames:v 1 -f image2pipe - | cmp - "fixtures/$i.jpg"
}
for dir in forward reverse; do
    mkdir "$dir"; cp original fixtures/catalog.json
    echo 'old list' > "$dir/playlist-AB.m3u8"
    cfg --playlist-album-artist "$artist"
    for producer in export record; do
        "$bin/boombox-$producer" --verbose --self-test-catalog "$work/fixtures" --dry-run --playlist-id AB --output "$dir" >preview 2>details
        [[ $(grep -Fc '] ID ' details) == 5 ]]
    done
    if [[ $dir == forward ]]; then run export "$dir"; else run record "$dir"; fi
    jq '.[0].name="renamed"' original >fixtures/catalog.json
    cfg --playlist-album-artist Other
    if [[ $dir == forward ]]; then run record "$dir"; else run export "$dir"; fi
    [[ $(cat "$dir/playlist-AB.m3u8") == 'old list' && $(find "$dir" -name '*.m3u8'|wc -l) -eq 1 ]]
    for n in {1..5}; do
        i=$n; if (( n==5 )); then i=1; fi
        path="$dir/00$n Song $i.m4a"
        tags "$path" "$n" "$i"
        [[ $(audio "$path") == "$(audio fixtures/$i.m4a)" ]]
        [[ $(shasum -a 256 <"$path") == "$(jq -r --arg k "00$n" '.completed[$k].sha256' "$dir/.playlist-AB.json")  -" ]]
    done
done
for f in forward/*.m4a; do cmp "$f" "reverse/${f#*/}"; done
cfg --clear-playlist-album-artist
for fmt in mp3 aac flac alac; do
    mkdir "$fmt"; cp 'forward/001 Song 1.m4a' "$fmt/song.m4a"
    (cd "$fmt"; "$bin/boombox-convert" --format "$fmt")
    tags "$fmt"/converted/song.* 1 1
    if [[ $fmt == alac ]]; then cmp "$fmt/song.m4a" "$fmt/converted/song.m4a"; fi
done
shasum -a 256 -c before
mkdir legacy
echo '{"format":1,"playlistID":"AB"}' > legacy/.playlist-AB.json
if run export legacy; then exit 1; fi
[[ -z $(find legacy -name '*.m4a') ]]
echo 'PASS five occurrences, dual order, frozen names, settings, packets, cover, hash, four formats, legacy refusal'
