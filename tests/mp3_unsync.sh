#!/bin/bash
# ID3v2.3 tag-wide unsynchronisation and metadata after APIC.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
cli=$(cd "${BOOMBOX_TEST_PACKAGE:?}/bin" && pwd -P)/boombox-convert
tmp=$(mktemp -d "${TMPDIR:-/tmp}/mp3-unsync.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
cd "$tmp"
export XDG_CONFIG_HOME="$PWD/config"
mkdir encode copy broken shim
ffmpeg -nostdin -v error -f lavfi -i 'sine=d=1:r=44100' -c:a libmp3lame -id3v2_version 0 audio.mp3
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=s=600x600' -frames:v 1 -q:v 3 cover.jpg
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=s=320x320' -frames:v 1 -q:v 3 other.jpg
ffmpeg -nostdin -v error -f lavfi -i 'testsrc2=s=64x64' -frames:v 1 other.gif
swift "$here/mp3_unsync.swift" generate
cp encode/*.mp3 copy/
(cd encode; "$cli" --events --format mp3 --max-sample-rate 32000 > events.jsonl)
(cd copy; "$cli" --events --format mp3 > events.jsonl)
for mode in encode copy; do
    jq -es --arg action "$mode" 'last.data.status=="success" and last.data.counts.saved==62 and
        ([.[]|select(.type=="item_finished" and .data.action==$action)]|length)==62 and
        ([last.data.artifacts[]|select(.verified)]|length)==62 and
        all(.[];.type!="warning" and .type!="error")' "$mode/events.jsonl" >/dev/null
done
swift "$here/mp3_unsync.swift" check
echo 'PASS ID3v2.3 15 plain + 15 unsynchronised + 12 UTF-16, exact JPEG, title, artist, TCMP, AVFoundation, 62 identical copies'
for file in encode/converted/{other-front,front-other,back-front,front-back,only-front,only-other,other-back,back-other,gif-only,gif-front}-{plain,unsync}.mp3;do
    [[ $(ffprobe -v error -select_streams a:0 -show_entries stream=sample_rate -of csv=p=0 "$file") == 32000 ]]
done
echo 'PASS ID3v2.3 ten APIC layouts with and without unsynchronisation at 32 kHz'

# Simulate an encoder dropping either the picture or all mapped text.
# The audio is valid but the output must never reach the final destination.
export ORIGINAL_FFMPEG=$(command -v ffmpeg)
cat > shim/ffmpeg <<'SH'
#!/bin/bash
set -eu
args=()
for arg in "$@";do
    if [[ $DROP == wrong && $arg == 0:2 ]];then
        arg=0:1
        echo wrong > injected
    fi
    if [[ $arg == */output.mp3 && $DROP != wrong ]];then
        case $DROP in
            image) args+=(-vn) ;;
            text) args+=(-metadata title= -metadata artist=) ;;
        esac
        echo "$DROP" > injected
    fi
    args+=("$arg")
done
exec "$ORIGINAL_FFMPEG" "${args[@]}"
SH
chmod +x shim/ffmpeg
cp encode/5-unsync.mp3 broken/
cd broken
for kind in image text;do
    rc=0
    DROP=$kind BOOMBOX_TOOLS_PATH="$tmp/shim:$PATH" "$cli" --events --language en --format mp3 --max-sample-rate 32000 > "$kind.jsonl" 2> "$kind.log" || rc=$?
    [[ $rc == 1 && $(cat injected) == "$kind" && ! -e converted/5-unsync.mp3 ]]
    grep -Fq 'Cannot verify MP3 tags or artwork' "$kind.log"
    jq -es 'last.data.counts=={"failed":1} and last.data.summary.saved==0 and
        last.data.status=="failed" and last.data.artifacts==[] and all(.[];.type!="artifact")' "$kind.jsonl" >/dev/null
    cmp 5-unsync.mp3 ../encode/5-unsync.mp3
    echo "PASS missing MP3 $kind rejected before save"
done

# Force the encoder to emit the first picture instead of the explicit front.
for variant in plain unsync;do
    mkdir "$tmp/wrong-$variant"
    cd "$tmp/wrong-$variant"
    input="other-front-$variant.mp3"
    cp "../encode/$input" .
    rc=0
    DROP=wrong BOOMBOX_TOOLS_PATH="$tmp/shim:$PATH" "$cli" --events --language en --format mp3 --max-sample-rate 32000 >events.jsonl 2>stderr.log || rc=$?
    [[ $rc == 1 && $(cat injected) == wrong && ! -e "converted/$input" ]]
    grep -Fq 'Cannot verify MP3 tags or artwork' stderr.log
    jq -es 'last.data.counts=={"failed":1} and last.data.summary.saved==0 and
        last.data.status=="failed" and last.data.artifacts==[] and all(.[];.type!="artifact")' events.jsonl >/dev/null
    cmp "$input" "../encode/$input"
    echo "PASS wrong MP3 cover rejected before save ($variant)"
done
