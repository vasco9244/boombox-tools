#!/bin/bash
# Short synthetic audio only. Never play the full-scale noise.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
package=${BOOMBOX_TEST_PACKAGE:-"$root/build/dev-current"}
bin=$(cd "$package/bin" && pwd -P)
mkdir -p "$root/build/tests"
work=$(mktemp -d "$root/build/tests/mp3-peak.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$work"
swiftc "$root/tests/test_mp3_peak.swift" -o compare
mkdir in
media() { ffmpeg -nostdin -v error -xerror -n "$@"; }

# Exactly +1 and -1 are valid. Full-length silence is distinct from EOF.
helper="$bin/../libexec/native-io"
edges=$(printf '\000\000\200\077\000\000\200\277' | "$helper" audio-peak 1 1)
[[ $edges == '2 0 '* ]]
if printf '\000\000\000\000' | "$helper" audio-peak 0.5 2; then exit 1; fi
mkdir silent
media -f lavfi -i 'anullsrc=r=48000:cl=mono:d=0.5' -c:a alac silent/quiet.m4a
(cd silent && "$bin/boombox-convert") 2>&1 | tee silent.log
grep -Fq -- '-inf (silent) dBFS / over 0/24000' silent.log
[[ -s silent/converted/quiet.mp3 ]]

media -f lavfi -i 'color=blue:size=64x64' -frames:v 1 -c:v png cover.png
media -f lavfi -i 'anoisesrc=sample_rate=48000:duration=3:color=white:amplitude=0.98:seed=77' \
    -i cover.png -map 0:a -map 1:v -ac 2 -af 'pan=stereo|c0=c0|c1=c0' \
    -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 -c:v copy -disposition:v attached_pic \
    -metadata title=White -metadata artist=Fixture -metadata album=Peaks -metadata track=1 in/001.m4a
media -f lavfi -i 'anoisesrc=sample_rate=96000:duration=3:color=white:amplitude=0.98:seed=77' \
    -f lavfi -i 'sine=sample_rate=96000:duration=3:frequency=1000' \
    -filter_complex '[1][0]amerge=inputs=2' -c:a flac -sample_fmt s32 in/002.flac
media -f lavfi -i 'sine=sample_rate=44100:duration=1:frequency=500' -ac 2 -c:a alac in/003.m4a

shasum -a 256 in/*.m4a in/*.flac >sources.sha256
(cd in && "$bin/boombox-convert") 2>&1 | tee first.log
grep -Fxq 'SUMMARY SAVED 3 / EXISTING 0 / EXCLUDED 0 / FAILED 0 / PENDING 0' first.log
shasum -a 256 -c sources.sha256

# Encode the original V0 independently, then inspect all decoded samples without integer clipping.
compare_audio() {
    local label=$1 src=$2 rate=$3 frames=$4 input_frames=$5 name=${2##*/}
    local result="in/converted/${name%.*}.mp3"
    media -abort_on empty_output_stream -i "$src" -map 0:a:0 -map '0:v?' -map_metadata 0 \
        -c:a libmp3lame -q:a 0 -id3v2_version 3 -c:v copy -disposition:v attached_pic "$label.mp3"
    ffprobe -v error -select_streams a -show_streams -of json "$result" | jq -e --arg rate "$rate" '
        .streams | length==1 and (.[0] | .codec_name=="mp3" and .channels==2 and .sample_rate==$rate)' >/dev/null
    media -i "$src" -map 0:a:0 -f f32le "$label.source"
    media -c:a mp3float -i "$label.mp3" -map 0:a:0 -f f32le "$label.v0"
    media -c:a mp3float -i "$result" -map 0:a:0 -f f32le "$label.result"
    ./compare "$label" "$frames" "$input_frames" "$name"
}
compare_audio white in/001.m4a 48000 144000 144000
compare_audio right in/002.flac 48000 144000 288000
compare_audio safe in/003.m4a 44100 44100 44100
cmp safe.mp3 in/converted/003.mp3
ffprobe -v error -of json -show_format in/converted/001.mp3 | jq -e '
    .format.tags | .title=="White" and .artist=="Fixture" and .album=="Peaks" and .track=="1"' >/dev/null
media -i in/converted/001.mp3 -map 0:v:0 -c:v copy -frames:v 1 -f image2pipe - | cmp - cover.png
shasum -a 256 in/converted/*.mp3 >results.sha256
(cd in && "$bin/boombox-convert") 2>&1 | tee retry.log
grep -Fxq 'SUMMARY SAVED 0 / EXISTING 3 / EXCLUDED 0 / FAILED 0 / PENDING 0' retry.log
shasum -a 256 -c sources.sha256 results.sha256
echo 'PASS MP3 decoded peaks, stereo gain, unmodified V0, duration, tags, cover and SKIP'
