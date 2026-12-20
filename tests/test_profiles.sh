#!/bin/bash
set -euo pipefail
package=${BOOMBOX_TEST_PACKAGE:?}
config="$package/bin/boombox-config"
convert="$package/bin/boombox-convert"
card="$package/bin/boombox-writesd"
resolver="$package/libexec/boombox-config"
work=$(mktemp -d "${TMPDIR:-/tmp}/profiles.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$work"
export HOME="$PWD/home" XDG_CONFIG_HOME="$PWD/config"
reject() { if "$@" >failed 2>&1; then echo "Unexpected success $*" >&2; exit 1; fi; }
check() { /usr/bin/jq -e "$1" >/dev/null; }
path=$("$config" --path)
[[ $path == "$XDG_CONFIG_HOME/boombox-tools/config.json" && ! -e "$XDG_CONFIG_HOME" ]]
[[ $(XDG_CONFIG_HOME=relative "$config" --path) == "$HOME/.config/boombox-tools/config.json" ]]
"$resolver" resolve convert | check '.format=="mp3" and .quality=="V0" and .volume=="SCR-B2" and .order=="ascending"'
"$config" --list
[[ ! -e "$XDG_CONFIG_HOME" ]]
cat > import.json <<'EOF'
{"schema_version":1,"default_profile":"One","profiles":{
"One":{"format":"mp3","order":"shuffle","layout":"flat","volume":"TEST","volume_uuid":"12345678-1234-1234-1234-123456781234"},
"HiRes":{"format":"flac","passthrough":["aac","mp3"],"max_sample_rate":96000,"max_bit_depth":24,"volume":"MUSIC"}}}
EOF
"$config" --import import.json
"$config" --show | check 'has("volume_uuid")|not'
cp "$path" original
reject "$config" --import import.json
reject "$convert" --profile Gone
reject "$card" --profile Gone --dry-run
"$resolver" resolve writesd --ascending | check '.layout=="preserve" and .order=="ascending"'
"$resolver" resolve writesd | check '.layout=="flat" and .order=="shuffle"'
"$resolver" resolve writesd --profile HiRes --descending | check '.volume=="MUSIC" and .format=="flac" and .layout=="preserve"'
cmp "$path" original
"$config" --export exported
reject "$config" --export exported
for bad in '.schema_version=true' '.default_profile="Missing"' '.profiles.One.layout="preserve"' \
  '.profiles.One.allow_erase=true' '.profiles.One.volume="../TEST"' '.profiles.One.bitrate="192"' \
  '.profiles.One.channels="stereo"|.profiles.One.copy_only=true' '.profiles.One.order=null'; do
    jq "$bad" original > "$path"
    reject "$convert"; grep -Fq config.invalid failed
    reject "$card" --dry-run; grep -Fq config.invalid failed
    reject "$config" --show
done
cp original "$path"
printf 'n\n' | "$config" --reset
cmp "$path" original
"$config" --use HiRes
"$config" --show | check '.format=="flac"'
echo 'PASS profile validation, missing names, CLI priority, order, transfer, no implicit media trust'
media() { ffmpeg -nostdin -v error -xerror -n "$@"; }
mkdir mix
media -f lavfi -i sine=r=192000:d=1 -c:a alac -sample_fmt s32p mix/high.m4a
media -f lavfi -i sine=r=44100:d=1 -c:a alac -sample_fmt s16p mix/low.m4a
media -f lavfi -i sine=r=48000:d=1 -c:a aac mix/A.m4a
media -f lavfi -i sine=r=48000:d=1 -c:a libmp3lame -b:a 320k mix/B.mp3
media -f lavfi -i sine=r=48000:d=1 -c:a flac mix/C.flac
(cd mix; shasum -a 256 * >before; "$convert"; cmp A.m4a work/A.m4a; cmp B.mp3 work/B.mp3; cmp C.flac work/C.flac
ffprobe -v error -show_streams -of json work/high.flac | check '.streams[0]|.sample_rate=="96000" and .duration_ts==96000 and .bits_per_raw_sample=="24"'
ffprobe -v error -show_streams -of json work/low.flac | check '.streams[0]|.sample_rate=="44100" and .duration_ts==44100 and .bits_per_raw_sample=="16"'
shasum -a 256 -c before)
for target in alac flac; do
    mkdir "$target"
    cp mix/{A.m4a,B.mp3,C.flac,low.m4a} "$target/"
    (cd "$target"; "$convert" --format "$target" --passthrough none 2>log
    [[ $(grep -c '^EXCLUDE .*convert.lossy_to_lossless' log) == 2 ]]
    [[ ! -e work/A.m4a && ! -e work/A.flac && ! -e work/B.flac && ! -e work/B.m4a ]]
    if [[ $target == flac ]]; then [[ -s work/low.flac ]]; else [[ -s work/C.m4a ]]; fi)
done
mkdir collision
cp mix/B.mp3 collision/song.mp3; cp mix/C.flac collision/song.flac
(cd collision; "$convert" --alac --passthrough none; [[ -s work/song.m4a ]])
mkdir cbr capped passthrough
cp mix/{B.mp3,C.flac} cbr/
media -f lavfi -i sine=r=48000:d=1 -c:a libmp3lame -b:a 128k cbr/quiet.mp3
cp cbr/*.mp3 capped/; cp cbr/*.mp3 passthrough/
(cd cbr; "$convert" --profile One --bitrate 192; cmp B.mp3 work/B.mp3; cmp quiet.mp3 work/quiet.mp3
ffprobe -v error -show_streams -of json work/C.mp3 | check '.streams[0].bit_rate=="192000"')
(cd capped; "$convert" --profile One --bitrate 192 --max-bitrate 192; cmp quiet.mp3 work/quiet.mp3
ffprobe -v error -show_streams -of json work/B.mp3 | check '.streams[0].bit_rate=="192000"')
(cd passthrough; "$convert" --copy-only --max-bitrate 192; cmp quiet.mp3 work/quiet.mp3; [[ ! -e work/B.mp3 ]])
mkdir channels
media -f lavfi -i 'sine=d=1,pan=5.1|FL=c0|FR=c0|FC=c0|LFE=c0|BL=c0|BR=c0' -c:a flac channels/six.flac
(cd channels; "$convert" --channels exclude; [[ ! -e work/six.flac ]]
"$convert" --channels preserve; cmp six.flac work/six.flac
"$convert" --alac --channels stereo
ffprobe -v error -show_streams -of json work/six.m4a | check '.streams[0]|.channels==2 and .duration_ts==44100')
printf 'RESET\n' | "$config" --reset
check '.profiles=={} and .default_profile==""' <"$path"
printf 'new\nTest\n\n\n\n\n\n\n\n\n\n\ny\n' | "$config"
"$config" --show Test | check '.quality=="V0"'
printf 'y\n' | "$config" --delete Test
reject "$config" --show Test
echo 'PASS lossless rate/depth/PCM, passthrough, lossy prohibition, collision, CBR, channels and reset'

# A sparse file exercises the FAT size check without writing 4 GiB.
mkdir fat-source fat-target
/usr/sbin/mkfile -n 4g fat-source/long.mp3
(
    source "$package/libexec/boombox-writesd"
    planning=1 inspected=1 filesystem='MS-DOS FAT32'
    if copy_tree "$PWD/fat-source" "$PWD/fat-target" ascending 2>size.log; then exit 1; fi
    grep -F '[media.file_size]' size.log
)
[[ ! -e fat-target/long.mp3 ]]
echo 'PASS FAT boundary before copy'

mkdir caponly
cp mix/B.mp3 caponly/song.mp3
(cd caponly; "$convert" --max-bitrate 192
 ffprobe -v error -show_streams -of json work/song.mp3 | check '.streams[0].bit_rate=="192000"')
media -f lavfi -i 'color=blue:s=32x32:d=1' -i mix/A.m4a -c:a copy -c:v mpeg4 -f mp4 video.m4a
ffprobe -v error -show_streams -show_format -of json video.m4a > probe.json
reject "$resolver" decide "$("$resolver" resolve writesd --aac)" m4a writesd < probe.json
grep -Fq audio.invalid failed
echo 'PASS MP3 ceiling without a separate encoding target and movie rejection'

# The encoder target and the ceiling on playable files are distinct.
printf '%s\n' '{"schema_version":1,"default_profile":"","profiles":{"Bad":{"format":"mp3","bitrate":320,"max_bitrate":192}}}' >bad.json
cp "$path" initial.json
reject "$config" --import bad.json
grep -Fq '[config.invalid]' failed
reject "$config" --new Bad <<< $'mp3\n-\nn\n320\n192\n\n\n\n\n\ny'
grep -Fq '[config.invalid]' failed
cmp "$path" initial.json
for tool in "$card" "$convert";do
    reject "$tool" --mp3 --bitrate 320 --max-bitrate 192
    grep -Fq '[config.invalid]' failed
    reject "$tool" --aac --max-bitrate 192
    grep -Fq '[config.invalid]' failed
done
mkdir vbr small-aac target
media -f lavfi -i anoisesrc=d=4:r=48000:a=0.1:seed=42 -ac 2 target/noise.flac
media -i target/noise.flac -c:a aac -b:a 256k small-aac/song.m4a
cp target/noise.flac vbr/
(cd target; "$convert" --bitrate 192 --max-bitrate 192
 ffprobe -v error -show_streams -of json work/noise.mp3 | check '.streams[0].bit_rate=="192000"')
(cd vbr; reject "$convert" --max-bitrate 32
 grep -Fq '[audio.bitrate]' failed
 grep -Fq 'SUMMARY 成功 0件 / スキップ 0件 / 失敗 1件' failed
 [[ ! -e work/noise.mp3 ]])
(cd small-aac; reject "$convert" --aac --max-bitrate 192
 [[ ! -e work/song.m4a ]]
 "$convert" --aac --copy-only --max-bitrate 192 2>plan.log
 grep -Fq '[audio.bitrate]' plan.log; [[ ! -e work/song.m4a ]])
echo 'PASS contradictory rates, actual VBR ceiling, AAC target and copy-only'
