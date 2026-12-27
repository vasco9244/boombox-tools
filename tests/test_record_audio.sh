#!/bin/bash
# Supply Float32 captures to the packaged recorder. No Music, audio device or real files.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
bin=$(cd "$BOOMBOX_TEST_PACKAGE/bin" && pwd -P)
mkdir -p "$root/build/tests"
work=$(mktemp -d "$root/build/tests/record-audio.XXXXXXXX")
trap 'rc=$?; if [[ "$rc" != 0 ]]; then tail -12 ./*.log 2>/dev/null || :; fi; rm -rf -- "$work"' EXIT
cd "$work"
mkdir catalog mock
swiftc "$root/tests/test_record_audio.swift" -o compare
record() { "$bin/boombox-record" --self-test-catalog "$PWD/catalog" "$@" </dev/null; }
generate() {
    ffmpeg -nostdin -v error -f lavfi -i "aevalsrc=$3:s=$2:d=0.25" -c:a pcm_f32le "catalog/$1.caf"
}
generate Over 48000 'pow(10\,1.797127/20)*sin(2*PI*1000*t)|0.4*sin(2*PI*500*t)'
generate Safe 44100 '0.2*sin(2*PI*440*t)|0.3'
generate Positive 96000 '1.25|0.125'
generate Negative 48000 '0.2|-1.5'
generate Bounds 48000 '-1|0.9999998807907104'
generate One 48000 '1|0.125'
generate Tail 48000 '0.25|if(eq(n\,11999)\,-1.5\,0.125)'
catalog() {
    jq -n --args '[{kind:"playlist",name:"Fixture",id:"C1",tracks:[$ARGS.positional[] |
      {id:.,title:.,file:(.+".caf"),seconds:0.25,protected:true}]}]' "$@" > catalog/catalog.json
}
compare_audio() {
    local path=$1 label=$2 rate=$3 mode=$4
    ffprobe -v error -show_streams -of json "$path" | jq -e --arg rate "$rate" '
        [.streams[]|select(.codec_type=="audio")] | length==1 and
        (.[0] | .codec_name=="alac" and .channels==2 and .sample_rate==$rate and .bits_per_raw_sample=="24")' >/dev/null
    ffmpeg -v error -nostdin -xerror -i "catalog/$label.caf" -map 0:a -f f64le - >in.pcm
    ffmpeg -v error -nostdin -xerror -i "$path" -map 0:a -f f64le - >out.pcm
    ./compare "$label" "$((rate/4))" "$mode"
}

catalog Over Safe Positive Negative Bounds One Tail
record --output full --playlist Fixture 2>full.log
grep -F '001 Reducing all channels by 1.897127 dB' full.log
[[ $(grep -c 'prevent clipping' full.log) == 5 ]] || exit 1
[[ $(grep -c 'PCM verified' full/record-details-*.log) == 7 ]] || exit 1
[[ $(grep -c '^peak=.*gain=' full/record-details-*.log) == 7 ]] || exit 1
jq -e '.completed|length==7' full/.playlist-C1.json
compare_audio 'full/001 Over.m4a' Over 48000 reduce
compare_audio 'full/002 Safe.m4a' Safe 44100 unity
compare_audio 'full/003 Positive.m4a' Positive 96000 reduce
compare_audio 'full/004 Negative.m4a' Negative 48000 reduce
compare_audio 'full/005 Bounds.m4a' Bounds 48000 unity
compare_audio 'full/006 One.m4a' One 48000 reduce
compare_audio 'full/007 Tail.m4a' Tail 48000 reduce

for opt in --test '--seconds 1'; do
    dir="$opt-take"
    # shellcheck disable=SC2086
    record $opt --output "./$dir" --playlist Fixture 2>sample.log
    [[ ! -e ./"$dir"/playlist-C1.m3u8 ]] || exit 1
    compare_audio ./"$dir"/.boombox-record-*/'001 Over.m4a' Over 48000 reduce
    record --resume ./"$dir"/record-session-*.json 2>resume.log
    compare_audio ./"$dir"/'001 Over.m4a' Over 48000 reduce
    [[ $(grep -c 'PCM verified' ./"$dir"/record-details-*.log) == 2 ]] || exit 1
    jq -e '.completed["001"].filename=="001 Over.m4a"' ./"$dir"/.playlist-C1.json
done

# Keep a successful first track. Neither a bad take nor a partially encoded file
# may be published, including on cancellation during the result decoder.
generate Silent 48000 '0|0'
generate Tiny 48000 '0.000000001|0.000000001'
generate Nan 48000 '0.2|nan'
generate Infinite 48000 'inf|0.2'
: >catalog/Empty.caf
printf 'not audio' > catalog/Broken.caf
export REAL_FFMPEG
REAL_FFMPEG=$(command -v ffmpeg)
cat >mock/ffmpeg <<'MOCK'
#!/bin/bash
set -eu
if [[ "$*" == *"/002.caf"* && "$*" == *"-c:a alac"* && $FAULT == mismatch ]]; then
    exec "$REAL_FFMPEG" -v error -nostdin -n -f lavfi -i 'anullsrc=r=48000:cl=stereo:d=0.25' \
        -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 "${!#}"
fi
if [[ "$*" == *"/002 Over.m4a"* && "$*" == *"pcm_f64le"* && $FAULT == interrupt ]]; then
    kill -INT "$PPID"
    exec /bin/sleep 10
fi
exec "$REAL_FFMPEG" "$@"
MOCK
chmod +x mock/ffmpeg
for fault in Silent Tiny Nan Infinite Empty Broken mismatch interrupt; do
    label=$fault
    expected=1
    case "$fault" in mismatch) label=Over ;; interrupt) label=Over; expected=130 ;; esac
    catalog Safe "$label"
    rc=0
    FAULT=$fault BOOMBOX_TOOLS_PATH="$PWD/mock:$PATH" record --output "$fault" --playlist Fixture 2>failure.log || rc=$?
    if [[ $rc != "$expected" ]]; then cat failure.log; exit 1; fi
    [[ -s "$fault/001 Safe.m4a" && ! -e "$fault/002 $label.m4a" ]] || exit 1
    cmp "catalog/$label.caf" "$fault"/.boombox-record-*/raw/002.caf
    jq -e '(.finished|keys)==["001"] and .pending==null' "$fault"/record-session-*.json >/dev/null
    jq -e '[.completed[].filename]==["001 Safe.m4a"]' "$fault/.playlist-C1.json"
    grep -Eq 'ERROR (Input PCM check|ALAC verification)' "$fault"/record-details-*.log
    case "$fault" in
        mismatch) grep -q 'Audio waveforms differ' failure.log ;;
        interrupt) grep -q INTERRUPTED failure.log ;;
        Silent|Tiny) grep -iq 'silent' failure.log ;;
        Nan|Infinite) grep -q 'non-finite' failure.log ;;
    esac
    echo "PASS $fault: status=$rc, raw retained, previous publication intact"
done
shasum -a 256 'mismatch/001 Safe.m4a' > first.sha256
record --resume mismatch/record-session-*.json 2>retry.log
shasum -a 256 -c first.sha256
cmp catalog/Over.caf mismatch/.boombox-record-*/recovery/*/002.caf
compare_audio 'mismatch/002 Over.m4a' Over 48000 reduce
jq -e '([.completed[].filename]|sort)==["001 Safe.m4a","002 Over.m4a"]' mismatch/.playlist-C1.json
echo 'PASS verified retry, recovery and tagged playlist'

# MP3 is lossy. Compare the decoded duration, tags, number and copied picture,
# never the amplitudes, and ensure the ALAC source stays byte-identical.
mkdir conversion
ffmpeg -v error -nostdin -f lavfi -i 'color=blue:size=64x64' -frames:v 1 -c:v png cover.png
ffmpeg -v error -nostdin -i 'full/001 Over.m4a' -i cover.png -map 0:a -map 1:v -c copy \
    -disposition:v attached_pic -metadata artist=Fixture -metadata album=Range 'conversion/001 Over.m4a'
(
    cd conversion
    shasum -a 256 '001 Over.m4a' >before
    "$bin/boombox-convert"
    shasum -a 256 -c before
    mp3='converted/001 Over.mp3'
    ffprobe -v error -of json -show_format -show_streams "$mp3" | jq -e '
        .format.tags | .title=="Over" and .artist=="Fixture" and .album=="Range" and .track=="1/7" and .disc=="1/1" and .compilation=="1" and .album_artist=="Various Artists"' >/dev/null
    ffmpeg -v error -xerror -nostdin -i "$mp3" -map 0:v:0 -c:v copy -frames:v 1 -f image2pipe - | cmp - ../cover.png
    ffmpeg -v error -xerror -nostdin -i "$mp3" -map 0:a:0 -f s16le - >decoded
    [[ $(wc -c <decoded) -eq $((12000*2*2)) ]] || exit 1
)
echo 'PASS MP3 source, decode, duration, numbering, tags and cover'
bash "$root/tests/record_failure.sh"
