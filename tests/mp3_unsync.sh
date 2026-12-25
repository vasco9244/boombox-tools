#!/bin/bash
# ID3v2.3 tag-wide unsynchronisation and metadata after APIC.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
cli=$(cd "${BOOMBOX_TEST_PACKAGE:?}/bin" && pwd -P)/boombox-convert
tmp=$(mktemp -d "${TMPDIR:-/tmp}/mp3-unsync.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
export XDG_CONFIG_HOME="$PWD/config"
mkdir encode copy shim
ffmpeg -nostdin -v error -f lavfi -i 'sine=d=1:r=44100' -c:a libmp3lame -id3v2_version 0 audio.mp3
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=s=600x600' -frames:v 1 -q:v 3 cover.jpg
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=s=320x320' -frames:v 1 -q:v 3 other.jpg
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=s=64x64' -frames:v 1 other.gif
swift "$here/mp3_unsync.swift" generate
cp encode/*.mp3 copy/
(cd encode; "$cli" --events --format mp3 --max-sample-rate 32000 > events.jsonl)
(cd copy; "$cli" --events --format mp3 > events.jsonl)
for mode in encode copy; do
    jq -es --arg action "$mode" 'last.data.status=="success" and last.data.counts.saved==75 and
        ([.[]|select(.type=="item_finished" and .data.action==$action)]|length)==75 and
        ([last.data.artifacts[]|select(.verified)]|length)==75 and
        all(.[];.type!="warning" and .type!="error")' "$mode/events.jsonl" >/dev/null
done
for file in encode/converted/{other-front,front-other,back-front,front-back,only-front,only-other,other-back,back-other,gif-only,gif-front}-{plain,unsync}.mp3;do
    [[ $(ffprobe -v error -select_streams a:0 -show_entries stream=sample_rate -of csv=p=0 "$file") == 32000 ]]
done
echo 'PASS ID3v2.3 ten APIC layouts with and without unsynchronisation at 32 kHz'

empty_tags=(empty empty-unsync padded padded-unsync)
for name in "${empty_tags[@]}"; do
    [[ $(ffprobe -v error -select_streams a:0 -show_entries stream=sample_rate -of csv=p=0 "encode/converted/$name.mp3") == 32000 ]]
done
echo 'PASS ID3v2.3 empty and padding-only tags with and without unsynchronisation at 32 kHz'

# Simulate an encoder adding, replacing or dropping pictures or text.
# The audio is valid but the output must never reach the final destination.
export ORIGINAL_FFMPEG=$(command -v ffmpeg) EXTRA_COVER="$tmp/cover.jpg"
cat > shim/ffmpeg <<'SH'
#!/bin/bash
set -eu
if [[ " $* " != *" libmp3lame "* ]]; then exec "$ORIGINAL_FFMPEG" "$@"; fi
args=()
added=false
for arg in "$@";do
    if [[ $DROP == extra && $arg == -map && $added == false ]]; then
        args+=(-i "$EXTRA_COVER")
        added=true
    fi
    if [[ $DROP == wrong && $arg == 0:2 ]];then
        arg=0:1
        echo wrong > injected
    fi
    if [[ $arg == */output.mp3 ]];then
        case $DROP in
            image) args+=(-vn) ;;
            extra) args+=(-map 1:v:0 -c:v copy -disposition:v attached_pic -metadata:s:v:0 'comment=Cover (front)') ;;
            title|artist) args+=(-metadata "$DROP=") ;;
            add-title|add-artist) args+=(-metadata "${DROP#add-}=Unexpected") ;;
            text) args+=(-metadata title= -metadata artist=) ;;
        esac
        output=$arg
        if [[ $DROP != wrong ]]; then echo "$DROP" > injected; fi
    fi
    args+=("$arg")
done
"$ORIGINAL_FFMPEG" "${args[@]}"
cp "$output" interim.mp3
SH
chmod +x shim/ffmpeg
# The source lives outside the CLI's output folder. Each injected fault runs
# in its own directory, with a fresh event log and no pre-existing output.
check_rejection() (
    local kind=$1 name=$2 input=$3 rc=0
    mkdir "$tmp/$name"
    cd "$tmp/$name"
    cp "../encode/$input" .
    DROP=$kind BOOMBOX_TOOLS_PATH="$tmp/shim:$PATH" "$cli" --events --language en --format mp3 --max-sample-rate 32000 >events.jsonl 2>stderr.log || rc=$?
    [[ $rc == 1 && $(cat injected) == "$kind" && -s interim.mp3 && ! -e "converted/$input" ]]
    grep -Fq 'Cannot verify MP3 tags or artwork' stderr.log
    jq -es 'last.data.counts=={"failed":1} and last.data.summary.saved==0 and
        last.data.status=="failed" and last.data.artifacts==[] and all(.[];.type!="artifact")' events.jsonl >/dev/null
    cmp "$input" "../encode/$input"
    case $name in
        missing-*) echo "PASS missing MP3 $kind rejected before save" ;;
        wrong-*) echo "PASS wrong MP3 cover rejected before save (${name#wrong-})" ;;
        *) echo "PASS rejected $name before save" ;;
    esac
)
check_rejection image missing-image 5-unsync.mp3
check_rejection text missing-text 5-unsync.mp3
for variant in plain unsync;do
    check_rejection wrong "wrong-$variant" "other-front-$variant.mp3"
done
for name in text private-{plain,unsync} back-{plain,unsync} title-only artist-only neither-{plain,unsync} "${empty_tags[@]}";do
    check_rejection extra "extra-$name" "$name.mp3"
done
for name in "${empty_tags[@]}";do
    check_rejection add-title "add-title-$name" "$name.mp3"
    check_rejection add-artist "add-artist-$name" "$name.mp3"
done
for variant in plain unsync;do
    check_rejection title "drop-title-$variant" "5-$variant.mp3"
    check_rejection artist "drop-artist-$variant" "5-$variant.mp3"
    check_rejection text "drop-text-$variant" "other-front-$variant.mp3"
done
cd "$tmp"
swift "$here/mp3_unsync.swift" check
echo 'PASS ID3v2.3 15 plain + 15 unsynchronised + 12 UTF-16, 20 picture layouts, 13 without front cover, exact JPEG, title, artist, TCMP, AVFoundation, 75 identical copies'
