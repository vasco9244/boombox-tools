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
[[ $path == "$XDG_CONFIG_HOME/boombox-tools/config.json" && ! -e "$XDG_CONFIG_HOME" ]] || exit 1
[[ $(XDG_CONFIG_HOME=relative "$config" --path) == "$HOME/.config/boombox-tools/config.json" ]] || exit 1
"$resolver" resolve convert | check '.format=="mp3" and .quality=="V0" and .volume=="SCR-B2" and .order=="ascending"'
"$config" --list
[[ ! -e "$XDG_CONFIG_HOME" ]] || exit 1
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
(
    export XDG_CONFIG_HOME="$work/interactive"
    store=$("$config" --path)
    copy_mode() { printf 'y\n\n48000\n\n%s\nCARD\nascending\n%s\n' "$1" "$2"; }
    encode_mode() { printf 'n\nmp3\n-\n192\n\n\n\nstereo\nCARD\nascending\n%s\n' "$1"; }
    copy_mode preserve y | "$config" --new Portable >copy.ui
    grep -q '^Copy only y/n' copy.ui
    grep -q 'MP3, AAC, ALAC and FLAC' copy.ui
    if grep -E 'Additional copy formats|New MP3|mp3 / aac|stereo' copy.ui; then exit 1; fi
    "$config" --show | check '.copy_only and .max_sample_rate==48000'
    cp "$store" saved
    copy_mode stereo y | reject "$config" --edit Portable
    encode_mode n | "$config" --edit Portable
    cmp "$store" saved
    encode_mode y | "$config" --edit Portable
    "$config" --show | check '(.copy_only|not) and .channels=="stereo" and .bitrate==192'
    encode_mode y | "$config" --new Stereo
    jq '.language="ja"|.playlist_album_artist="DJ"|.profiles.Portable.volume_uuid="12345678-1234-1234-1234-123456781234"' "$store" >old-settings
    cp old-settings "$store"
    "$config" --preferences | check 'has("language")==false and .playlist_album_artist=="DJ"'
    copy_mode exclude n | "$config" --edit Portable
    cmp "$store" old-settings
    copy_mode exclude y | "$config" --edit Portable
    check 'has("language")==false and .default_profile=="Portable" and .profiles.Portable.copy_only and
        .profiles.Portable.volume_uuid=="12345678-1234-1234-1234-123456781234" and .profiles.Stereo.bitrate==192 and .playlist_album_artist=="DJ"' < "$store"
    mkdir four
    cp mix/* four/
    cd four
    "$convert" --format mp3 --copy-only --dry-run >plan 2>&1
    grep -Fq 'MP3, AAC, ALAC, FLAC' plan
    "$convert" --events --format mp3 --copy-only >events
    for f in low.m4a A.m4a B.mp3 C.flac; do cmp "$f" "converted/$f"; done
    [[ ! -e converted/high.m4a ]] || exit 1
    jq -se '.[-1].data.counts.saved==4 and .[-1].data.counts.excluded==1' events >/dev/null
    echo 'PASS interactive copy-only, switching, cancellation and four unchanged formats'
)
(
    mkdir -p guide excluded/converted
    cp mix/C.flac guide/
    cp mix/A.m4a excluded/
    cp mix/C.flac excluded/converted/old.flac
    name="車 ' "'$(touch UNEXPECTED); *'
    jq -n --arg n "$name" '{schema_version:1,default_profile:"",profiles:{($n):{format:"mp3",bitrate:320}}}' > guide.json
    "$config" --import guide.json
    cd guide
    args=(--format mp3 --passthrough aac,flac --channels preserve --max-bitrate 192 --max-sample-rate 48000 --max-bit-depth 24)
    "$convert" --profile "$name" --bitrate 128 "${args[@]}" >out 2>log
    cmp C.flac converted/C.flac
    [[ ! -s out && ! -e UNEXPECTED ]] || exit 1
    quoted=$(jq -rn --arg n "$name" '$n | @sh')
    grep -Fxq "(cd ./converted && boombox-writesd --dry-run --profile $quoted ${args[*]})" log
    "$resolver" resolve writesd --dry-run --profile "$name" "${args[@]}" |
        check '.max_bitrate==192 and .dry_run and .passthrough==["aac","flac"]'
    "$convert" --copy-only 2>repeat
    grep -Fxq "(cd ./converted && boombox-writesd --dry-run --profile 'HiRes' --copy-only)" repeat
    grep -Fq 'Nothing new saved' repeat
    cd ../excluded
    "$convert" --format flac --passthrough none 2>log
    grep -Fq 'All tracks excluded' log
    if grep -Fq 'boombox-writesd' log; then exit 1; fi
    cmp ../mix/C.flac converted/old.flac
)
echo 'PASS quoted profile, explicit selection and limits, copy-only, skipped and all excluded guidance'
(cd mix; shasum -a 256 * >before; "$convert"; cmp A.m4a converted/A.m4a; cmp B.mp3 converted/B.mp3; cmp C.flac converted/C.flac
ffprobe -v error -show_streams -of json converted/high.flac | check '.streams[0]|.sample_rate=="96000" and .duration_ts==96000 and .bits_per_raw_sample=="24"'
ffprobe -v error -show_streams -of json converted/low.flac | check '.streams[0]|.sample_rate=="44100" and .duration_ts==44100 and .bits_per_raw_sample=="16"'
shasum -a 256 -c before)
for target in alac flac; do
    mkdir "$target"
    cp mix/{A.m4a,B.mp3,C.flac,low.m4a} "$target/"
    (cd "$target"; "$convert" --events --format "$target" --passthrough none >events 2>log
    jq -es '
        (.[-1] | .type=="result" and .data.exit_code==0 and
         .data.counts=={saved:2,excluded:2} and (.data.artifacts|length)==2 and
         all(.data.artifacts[]; .verified==true)) and
        ([.[] | select(.type=="item_finished") | .data |
         select(.state=="excluded" and .reason_code=="convert.lossy_to_lossless") |
         .source | split("/")[-1]] | sort)==["A.m4a","B.mp3"]
    ' events >/dev/null
    [[ ! -e converted/A.m4a && ! -e converted/A.flac && ! -e converted/B.flac && ! -e converted/B.m4a ]] || exit 1
    ext=flac
    if [[ $target == alac ]]; then ext=m4a; fi
    [[ -s converted/low.$ext && -s converted/C.$ext ]] || exit 1)
done
mkdir collision
cp mix/B.mp3 collision/song.mp3; cp mix/C.flac collision/song.flac
(cd collision; "$convert" --format alac --passthrough none; [[ -s converted/song.m4a ]] || exit 1)
mkdir cbr capped passthrough
cp mix/{B.mp3,C.flac} cbr/
media -f lavfi -i sine=r=48000:d=1 -c:a libmp3lame -b:a 128k cbr/quiet.mp3
cp cbr/*.mp3 capped/; cp cbr/*.mp3 passthrough/
(cd cbr; "$convert" --profile One --bitrate 192; cmp B.mp3 converted/B.mp3; cmp quiet.mp3 converted/quiet.mp3
ffprobe -v error -show_streams -of json converted/C.mp3 | check '.streams[0].bit_rate=="192000"')
(cd capped; "$convert" --profile One --bitrate 192 --max-bitrate 192; cmp quiet.mp3 converted/quiet.mp3
ffprobe -v error -show_streams -of json converted/B.mp3 | check '.streams[0].bit_rate=="192000"')
(cd passthrough; "$convert" --copy-only --max-bitrate 192; cmp quiet.mp3 converted/quiet.mp3; [[ ! -e converted/B.mp3 ]] || exit 1)
mkdir channels
media -f lavfi -i 'sine=d=1,pan=5.1|FL=c0|FR=c0|FC=c0|LFE=c0|BL=c0|BR=c0' -c:a flac channels/six.flac
(cd channels; "$convert" --channels exclude; [[ ! -e converted/six.flac ]] || exit 1
"$convert" --channels preserve; cmp six.flac converted/six.flac
"$convert" --format alac --channels stereo
ffprobe -v error -show_streams -of json converted/six.m4a | check '.streams[0]|.channels==2 and .duration_ts==44100')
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
[[ ! -e fat-target/long.mp3 ]] || exit 1
echo 'PASS FAT boundary before copy'

mkdir caponly
cp mix/B.mp3 caponly/song.mp3
(cd caponly; "$convert" --max-bitrate 192
 ffprobe -v error -show_streams -of json converted/song.mp3 | check '.streams[0].bit_rate=="192000"')
media -f lavfi -i 'color=blue:s=32x32:d=1' -i mix/A.m4a -c:a copy -c:v mpeg4 -f mp4 video.m4a
ffprobe -v error -show_streams -show_format -of json video.m4a > probe.json
reject "$resolver" decide "$("$resolver" resolve writesd --format aac)" m4a writesd < probe.json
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
    reject "$tool" --format mp3 --bitrate 320 --max-bitrate 192
    grep -Fq '[config.invalid]' failed
    reject "$tool" --format aac --max-bitrate 192
    grep -Fq '[config.invalid]' failed
done
mkdir vbr small-aac target
media -f lavfi -i anoisesrc=d=4:r=48000:a=0.1:seed=42 -ac 2 target/noise.flac
media -i target/noise.flac -c:a aac -b:a 256k small-aac/song.m4a
cp target/noise.flac vbr/
(cd target; "$convert" --bitrate 192 --max-bitrate 192
 ffprobe -v error -show_streams -of json converted/noise.mp3 | check '.streams[0].bit_rate=="192000"')
(cd vbr; rc=0
 "$convert" --events --max-bitrate 32 >events 2>log || rc=$?
 [[ $rc == 1 ]] || exit 1
 jq -es '
    (.[-1] | .type=="result" and .data.exit_code==1 and .data.counts=={failed:1}
     and .data.artifacts==[]) and
    ([.[] | select(.type=="item_finished") | .data | [.state,.reason_code]]
     ==[["failed","audio.conversion"]])
 ' events >/dev/null
 [[ ! -e converted/noise.mp3 ]] || exit 1)
(cd small-aac; reject "$convert" --format aac --max-bitrate 192
 [[ ! -e converted/song.m4a ]] || exit 1
 "$convert" --events --format aac --copy-only --max-bitrate 192 >events 2>plan.log
 jq -es '
    (.[-1] | .type=="result" and .data.exit_code==0 and .data.counts=={excluded:1}
     and .data.artifacts==[]) and
    ([.[] | select(.type=="item_finished") | .data | [.state,.reason_code]]
     ==[["excluded","audio.bitrate"]])
 ' events >/dev/null
 [[ ! -e converted/song.m4a ]] || exit 1)
echo 'PASS contradictory rates, actual VBR ceiling, AAC target and copy-only'
