#!/bin/bash
# #43: a copy-only exclusion has a source format but no conversion target.
set -Eeuo pipefail
bin=$(cd "${BOOMBOX_TEST_PACKAGE:?}/bin" && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/copy-only.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'echo "FAIL copy-only: line $LINENO in $PWD" >&2' ERR
cd "$work"
export HOME="$PWD/home" XDG_CONFIG_HOME="$PWD/config"
mkdir inputs
cd inputs
fixture() {
    local file=$1 rate=$2 layout=$3
    shift 3
    ffmpeg -nostdin -v error -f lavfi -i "anullsrc=r=$rate:cl=$layout:d=0.5" "$@" "$file"
}
fixture rate.flac 96000 stereo -c:a flac -sample_fmt s16
fixture depth.flac 48000 stereo -c:a flac -sample_fmt s32
fixture channels.flac 48000 5.1 -c:a flac -sample_fmt s16
fixture bitrate.mp3 48000 stereo -c:a libmp3lame -b:a 320k
fixture ok.m4a 48000 stereo -c:a alac -sample_fmt s16p
fixture ok.mp3 48000 stereo -c:a libmp3lame -b:a 128k
fixture ok.flac 48000 stereo -c:a flac -sample_fmt s16
fixture aac.m4a 48000 stereo -c:a aac -b:a 96k
cd ..

check_details() {
    grep -Fq 'copy-only (MP3, AAC, ALAC, FLAC' log
    grep -Fxq 'EXCLUDED ./bitrate.mp3 [audio.bitrate] MP3' log
    for reason in rate depth channels; do
        grep -Fxq "EXCLUDED ./$reason.flac [audio.$reason] FLAC" log
    done
    if grep -E '(^EXCLUDED .*→|target format)' log; then exit 1; fi
}

check_events() {
    /usr/bin/jq -es --arg state "$1" '
        [ .[] | select(.type=="item_finished") | .data ] as $items |
        [ .[] | select(.type=="artifact") | .data | del(.display_key) ] as $outputs |
        [ $items[] | select(.state=="excluded") ] as $excluded |
        [ $items[] | select(.state==$state) ] as $copies |
        ($items|length)==8 and ($copies|length)==4 and
        all($items[]; .output_format==.input_format and (.input_format|type)=="string") and
        all($copies[]; .action=="copy" and .decision=="audio.compatible") and
        ([$copies[].input_format]|sort)==["AAC","ALAC","FLAC","MP3"] and
        ([$excluded[].decision]|sort)==["audio.bitrate","audio.channels","audio.depth","audio.rate"] and
        all($excluded[]; .action=="exclude" and .reason_code==.decision and (has("target")|not)
            and .input_format==(if .decision=="audio.bitrate" then "MP3" else "FLAC" end)) and
        ([$outputs[].item_id]|sort)==(if $state=="planned" then [] else [$copies[].item_id]|sort end) and
        all($outputs[]; .verified==true) and .[-1].type=="result" and
        (.[-1].data | .status=="success" and .exit_code==0 and .counts.excluded==4 and
            .counts[$state]==4 and .artifacts==$outputs)
    ' events >/dev/null
}

limits=(--max-sample-rate 48000 --max-bitrate 192 --max-bit-depth 16 --channels exclude)
for format in mp3 aac alac flac; do
    mkdir "$format"
    cd "$format"
    cp ../inputs/* .
    args=(--copy-only --format "$format" "${limits[@]}")
    "$bin/boombox-convert" --events --dry-run "${args[@]}" >events 2>log
    check_details
    check_events planned
    test ! -e converted
    for file in ../inputs/*; do cmp "$file" "${file##*/}"; done
    "$bin/boombox-convert" --events "${args[@]}" >events 2>log
    check_details
    check_events saved
    for file in ../inputs/*; do cmp "$file" "${file##*/}"; done
    for file in ok.mp3 ok.m4a ok.flac aac.m4a; do cmp "$file" "converted/$file"; done
    test "$(find converted -type f | wc -l)" -eq 4
    cd ..
done

# A normal conversion still identifies its encoder target and encodes eligible audio.
mkdir ordinary
cd ordinary
cp ../inputs/{ok.m4a,bitrate.mp3} .
"$bin/boombox-convert" --events --format flac >events 2>log
grep -Fxq 'EXCLUDED ./bitrate.mp3 [convert.lossy_to_lossless] MP3 → FLAC' log
/usr/bin/jq -es '
    [ .[] | select(.type=="item_finished") | .data ] as $items |
    any($items[]; .action=="exclude" and .output_format=="FLAC" and .state=="excluded") and
    any($items[]; .action=="encode" and .input_format=="ALAC" and .output_format=="FLAC" and .state=="saved")
' events >/dev/null
test -s converted/ok.flac
test ! -e converted/bitrate.flac

# The resolved profile also applies without an explicit --copy-only or --events.
cd ../inputs
mkdir -p "$XDG_CONFIG_HOME/boombox-tools"
echo '{"schema_version":1,"default_profile":"Copy","profiles":{"Copy":{"format":"mp3","copy_only":true}}}' >"$XDG_CONFIG_HOME/boombox-tools/config.json"
"$bin/boombox-convert" --dry-run "${limits[@]}" 2>log
check_details
test ! -e converted
echo 'PASS copy-only exclusions, events, input preservation and ordinary encoding'
