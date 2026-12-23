#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/cover.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$work"
export XDG_CONFIG_HOME="$work/config"
swiftc "$root/src/common/messages.swift" -parse-as-library "$root"/src/common/{cover,compilation_flag}.swift "$root/tests/test_cover.swift" -o inspect
ff() { ffmpeg -nostdin -v error -xerror -n "$@"; }
art() { ff -i "$1" -map "0:v:${2:-0}" -c:v copy -frames:v 1 -f image2pipe -; }
audio() { ff -i "$1" -map 0:a:0 -c:a copy -f hash -hash sha256 -; }
front() {
    ffprobe -v error -show_streams -of json "$1" | jq -e '
        [.streams[]|select(.disposition.attached_pic==1 and .codec_name=="mjpeg" and .width==80 and .height==64)]|length==1' >/dev/null
    case "$1" in *.mp3|*.flac) ffprobe -v error -select_streams v:0 -show_streams -of json "$1" |
        jq -e '.streams[0].tags.comment=="Cover (front)"' >/dev/null ;; esac
}
ff -f lavfi -i 'color=blue:s=80x64' -frames:v 1 pic.jpg
ff -f lavfi -i 'color=red@0.0:s=80x64,format=rgba' -frames:v 1 pic.png
# Build one constant transparent VP8L raster (80x64, five single-symbol Huffman trees).
printf 'RIFF\024\000\000\000WEBPVP8L\010\000\000\000\057\117\300\017\020\210\210\010' > pic.webp
mkdir plain input
for c in aac alac flac mp3; do
    ext=$c
    case $c in aac|alac) ext=m4a ;; esac
    file="$c.$ext"
    ff -f lavfi -i sine=r=44100:d=1 -metadata title=Same -metadata artist="$c" -metadata date=2022 -c:a "$c" "plain/$file"
    cp "plain/$file" "$file"
    ./inspect "$file" - unavailable 1
    cmp "plain/$file" "$file"
    ./inspect "$file" pic.jpg added 1
    front "$file"; art "$file" | cmp - pic.jpg
    cp "$file" "input/$file"
    ./inspect "$file" pic.png preserved 0
    cmp "$file" "input/$file"
    [[ $(audio "$file") == "$(audio "plain/$file")" ]]
    for image in png webp; do
        variant="$image-$file"
        cp "plain/$file" "$variant"
        ./inspect "$variant" "pic.$image" added 1 "$variant.jpg"
        front "$variant"; art "$variant" | cmp - "$variant.jpg"
        ff -i "$variant.jpg" -f rawvideo -pix_fmt rgb24 - | od -An -tu1 -v |
          awk '{for(i=1;i<=NF;i++)if($i<245)exit 1}'
        [[ $(audio "$variant") == "$(audio "plain/$file")" ]]
        ffprobe -v error -show_format -of json "$variant" | jq -e --arg c "$c" '.format.tags|.artist==$c and .title=="Same" and .date=="2022"' >/dev/null
    done
    ff -i "plain/$file" -i pic.png -map 0:a -map 1:v -c copy -metadata:s:v:0 'comment=Cover (front)' -disposition:v attached_pic "embedded-$file"
    ./inspect "embedded-$file" - jpeg 0
    art "embedded-$file" | cmp - "png-$file.jpg"
    [[ $(audio "$file") == "$(audio "embedded-$file")" ]]
done
printf invalid > invalid
cp plain/aac.m4a broken.m4a
./inspect broken.m4a invalid invalid 1
cmp plain/aac.m4a broken.m4a
ff -i plain/mp3.mp3 -i pic.webp -i pic.jpg -map 0:a -map 1:v -map 2:v -c copy \
  -metadata:s:v:0 'comment=Cover (front)' -metadata:s:v:1 'comment=Cover (back)' -disposition:v attached_pic dual.mp3
./inspect dual.mp3 - jpeg 0
art dual.mp3 | cmp - webp-mp3.mp3.jpg
art dual.mp3 1 | cmp - pic.jpg
echo 'PASS images, passthrough, alpha, tags, audio, corrupt cover and multiple pictures'
for fmt in mp3 aac flac alac; do
    mkdir "$fmt"
    if [[ $fmt == alac ]]; then cp input/flac.flac "$fmt/song.flac"; else cp input/alac.m4a "$fmt/song.m4a"; fi
    (cd "$fmt"; "$BOOMBOX_TEST_PACKAGE/bin/boombox-convert" --format "$fmt"
     front converted/song.*; art converted/song.* | cmp - ../pic.jpg)
done
(cd input; "$BOOMBOX_TEST_PACKAGE/bin/boombox-convert" --copy-only
 for file in *.m4a *.mp3 *.flac; do cmp "$file" "converted/$file"; done)
echo 'PASS JPEG unchanged across all target formats and whole-file copies'

# Exercise the packaged exporter with a non-JPEG artwork atom, then repeat.
mkdir catalog exported
ff -i plain/alac.m4a -i pic.png -map 0:a -map 1:v -c copy -disposition:v attached_pic catalog/First.m4a
cp plain/alac.m4a catalog/Second.m4a
cp input/alac.m4a catalog/Third.m4a
for attempt in 1 2; do
    code=0
    "$BOOMBOX_TEST_PACKAGE/bin/boombox-export" --self-test-flat-output "$PWD/catalog" --output "$PWD/exported" --playlist Fixture || code=$?
    [[ $code == $((attempt - 1)) ]]
    if [[ $attempt == 1 ]]; then shasum -a 256 exported/*.m4a > original; else shasum -a 256 -c original; fi
    front 'exported/001 First.m4a'
    art 'exported/001 First.m4a' | cmp - png-alac.m4a.jpg
    [[ $(audio 'exported/003 Third.m4a') == "$(audio input/alac.m4a)" ]]
    art 'exported/003 Third.m4a' | cmp - pic.jpg
done
echo 'PASS packaged export JPEG, unchanged copy and repeat'
