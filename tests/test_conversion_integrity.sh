#!/bin/bash
# Synthetic input only. Exercise the packaged entry and its private snapshot.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
package=${BOOMBOX_TEST_PACKAGE:-"$root/build/dev-current"}
cli="$(cd "$package/bin" && pwd -P)/boombox-convert"
mkdir -p "$root/build/tests"
work=$(mktemp -d "$root/build/tests/integrity.XXXXXXXX")
trap 'rc=$?; if ((rc)); then cat "$work"/*.log >&2 || :; fi; rm -rf -- "$work"' EXIT
cd "$work"
media() { ffmpeg -nostdin -v error -xerror -n "$@"; }
run() {
    local dir=$1 code=$2 saved=$3 kept=$4 failed=$5 rc=0
    shift 5
    local excluded=0
    if [[ ( $dir == mixed || $dir == full ) && ${2:-} == aac ]]; then excluded=2; fi
    (cd "$dir" && "$cli" --events "$@") > "$dir.events" 2> "$dir.log" || rc=$?
    [[ $rc == "$code" && -z $(find "$dir" -name '.boombox-*' -print) ]] || exit 1
    jq -es --argjson rc "$code" --argjson saved "$saved" --argjson kept "$kept" \
        --argjson failed "$failed" --argjson excluded "$excluded" '
        ({saved:$saved,existing:$kept,excluded:$excluded,failed:$failed} |
            with_entries(select(.value>0))) as $expected |
        (.[-1] | .type=="result" and .data.exit_code==$rc and .data.counts==$expected and
            (.data.artifacts | length)==$saved and all(.data.artifacts[]; .verified==true)) and
        ([.[] | select(.type=="item_finished") | .data.state] |
            group_by(.) | map({key:.[0],value:length}) | from_entries)==$expected
    ' "$dir.events" >/dev/null
}

# A demuxer can reach clean EOF at a packet boundary despite an intact index.
mkdir full mixed mixed/converted rates
media -f lavfi -i 'anoisesrc=c=pink:d=8:r=44100:a=0.1:seed=33' \
    -ac 2 -c:a aac -b:a 256k -movflags +faststart full/a.m4a \
    -ac 2 -c:a alac -movflags +faststart full/b.m4a \
    -ac 2 -c:a libmp3lame -q:a 0 full/vbr.mp3 \
    -ac 1 -c:a libmp3lame -b:a 128k full/cbr.mp3
for f in a.m4a b.m4a vbr.mp3 cbr.mp3; do
    n=150
    if [[ $f == b.m4a ]]; then n=45; fi
    offset=$(ffprobe -v error -select_streams a:0 -show_entries packet=pos -of json "full/$f" |
        jq -er --argjson n "$n" '.packets[$n-1].pos | tonumber')
    head -c "$offset" "full/$f" > "mixed/cut-$f"
    head -c "$(( $(stat -f %z "full/$f") - 1 ))" "full/$f" > "mixed/partial-$f"
done
media -f lavfi -i 'sine=d=0.003:r=44100' -c:a aac mixed/short.m4a \
    -c:a libmp3lame -q:a 0 mixed/tiny.mp3
media -f lavfi -i 'sine=d=1.001:r=48000' -c:a libmp3lame -write_xing 0 \
    -metadata title='Xing Info' mixed/untagged.mp3
cp full/a.m4a mixed/keep.m4a
cp full/b.m4a mixed/ok.m4a
for ext in mp3 m4a; do printf 'untouched' > "mixed/converted/keep.$ext"; done
shasum -a 256 mixed/*.* mixed/converted/* > before
run mixed 1 4 1 8
cmp mixed/untagged.mp3 mixed/converted/untagged.mp3
cmp mixed/tiny.mp3 mixed/converted/tiny.mp3
[[ -s mixed/converted/short.mp3 && -s mixed/converted/ok.mp3 ]] || exit 1
# Even inputs outside the requested output format must pass integrity checks.
run mixed 1 2 1 8 --format aac
jq -es '
    def inputs($state;$code):
        [.[] | select(.type=="item_finished") | .data |
         select(.state==$state and .reason_code==$code) | .source | split("/")[-1]] | sort;
    (inputs("failed";"audio.invalid") | map(select(endswith(".mp3"))))==
        ["cut-cbr.mp3","cut-vbr.mp3","partial-cbr.mp3","partial-vbr.mp3"] and
    inputs("excluded";"convert.mp3_to_aac")==["tiny.mp3","untagged.mp3"]
' mixed.events >/dev/null
[[ ! -e mixed/converted/tiny.m4a && ! -e mixed/converted/untagged.m4a ]] || exit 1
cmp mixed/short.m4a mixed/converted/short.m4a
[[ -s mixed/converted/ok.m4a && -z $(find mixed/converted \( -name 'cut-*' -o -name 'partial-*' \) -print) ]] || exit 1
shasum -a 256 -c before
run full 0 4 0 0
run full 0 2 0 0 --format aac
for f in vbr.mp3 cbr.mp3 a.m4a; do cmp "full/$f" "full/converted/$f"; done
echo 'PASS packet boundary and partial packet truncation, Xing/Info, no Xing, short inputs, continuation, cleanup and skips'

# Fragmented M4A can end on a packet boundary with no stream-wide count.
# Exercise a single fragment and a cut well inside the last of several.
mkdir fragments
flags=+frag_keyframe+empty_moov+default_base_moof
media -f lavfi -i 'anoisesrc=c=pink:d=8:r=44100:a=0.1:seed=33' \
    -ac 2 -c:a aac -b:a 256k -movflags "$flags" fragments/single.m4a
media -i fragments/single.m4a -c:a copy -movflags "$flags" -frag_duration 1500000 fragments/multi.m4a
for name in single multi; do
    f=fragments/$name.m4a
    ffprobe -v error -select_streams a:0 -show_entries packet=pos,size -of json "$f" > packets.json
    if [[ $name == single ]]; then
        offset=$(jq -er '.packets[39].pos | tonumber' packets.json)
    else
        # Require a gap (another fragment header) before the final packets.
        offset=$(jq -er '.packets | map([(.pos|tonumber),(.size|tonumber)]) as $p |
            select(any(range(1;length-3); $p[.][0] > $p[.-1][0]+$p[.-1][1])) |
            $p[-3][0]' packets.json)
    fi
    head -c "$offset" "$f" > "fragments/cut-$name.m4a"
done
shasum -a 256 fragments/*.m4a > fragments.sha
run fragments 1 2 0 2 --format aac
[[ $(grep -c 'mdat size' fragments.log) == 2 ]] || exit 1
run fragments 1 2 0 2
[[ $(grep -c 'mdat size' fragments.log) == 2 ]] || exit 1
for name in single multi; do
    cmp "fragments/$name.m4a" "fragments/converted/$name.m4a"
    [[ -s "fragments/converted/$name.mp3" ]] || exit 1
done
shasum -a 256 fragments/converted/* >> fragments.sha
run fragments 1 0 2 2 --format aac
run fragments 1 0 2 2
[[ -z $(find fragments/converted -name 'cut-*' -print) ]] || exit 1
shasum -a 256 -c fragments.sha
echo 'PASS fragmented AAC, single and later mdat cuts, both modes, continuation and retry'

# Keep the first audio offset fixed. Replace the 8-byte free box immediately
# before mdat with space for its extended size. All packets remain readable,
# including for an invalid declaration of just one byte beyond EOF.
mkdir boxes
first=$(ffprobe -v error -ignore_editlist 1 -select_streams a:0 -show_entries packet=pos -of json full/a.m4a |
    jq -er '.packets[0].pos | tonumber')
base=$((first-16))
size=$(( $(stat -f %z full/a.m4a) - base ))
printf '\000\000\000\010free' | cmp - <(dd if=full/a.m4a bs=1 skip="$base" count=8 2>/dev/null)
for delta in 0 1; do
    if [[ $delta == 0 ]]; then name=extended; else name=overrun; fi
    n=$((size + delta))
    {
        head -c "$base" full/a.m4a
        printf '\000\000\000\001mdat\000\000\000\000'
        for shift in 24 16 8 0; do printf "\\$(printf '%03o' "$((n >> shift & 255))")"; done
        tail -c "+$((first+1))" full/a.m4a
    } > "boxes/$name.m4a"
done
{ head -c "$((first-8))" full/a.m4a; printf '\000\000\000\000mdat'; tail -c "+$((first+1))" full/a.m4a; } > boxes/eof.m4a
# A fake box inside free is payload; an incomplete real header must fail.
cp full/a.m4a boxes/nested.m4a
printf '\000\000\000\020free\377\377\377\377mdat' >> boxes/nested.m4a
for name in overflow undersized partial; do cp full/a.m4a "boxes/$name.m4a"; done
printf '\000\000\000\001mdat\377\377\377\377\377\377\377\377' >> boxes/overflow.m4a
printf '\000\000\000\001mdat\000\000\000\000\000\000\000\010' >> boxes/undersized.m4a
printf '\000\000\000\001mdat\000' >> boxes/partial.m4a
shasum -a 256 boxes/*.m4a > boxes.sha
run boxes 1 3 0 4 --format aac
for name in extended eof nested; do cmp "boxes/$name.m4a" "boxes/converted/$name.m4a"; done
for name in overrun overflow undersized partial; do [[ ! -e "boxes/converted/$name.m4a" ]] || exit 1; done
shasum -a 256 -c boxes.sha
echo 'PASS extended and EOF sizes, embedded marker, one-byte overrun, UInt64 overflow, short headers'

# Exercise both directions of fractional rounding and exact-rate inputs.
for hz in 44100 48000 96000 176400 192000; do
    for delta in 1 41 42; do
        frames=$((hz + delta))
        media -f lavfi -i "sine=r=$hz:d=2,atrim=end_sample=$frames" -ac 2 -c:a flac "rates/$hz-$frames.flac"
    done
done
shasum -a 256 rates/*.flac > rates.sha
run rates 0 15 0 0 --format aac
for f in rates/*.flac; do
    name=${f##*/}; name=${name%.flac}
    hz=${name%-*}; frames=${name#*-}
    out=$hz
    if ((hz > 96000)); then out=96000; fi
    m4a=rates/converted/$name.m4a
    declared=$(ffprobe -v error -select_streams a:0 -show_entries stream=sample_rate,duration_ts -of json "$m4a" |
        jq -er --arg rate "$out" '.streams[0] | select(.sample_rate==$rate) | .duration_ts')
    bytes=$(media -i "$m4a" -map 0:a:0 -f f32le - | wc -c)
    (( bytes == declared * 8 )) || exit 1
    (( declared == frames*out/hz || declared == (frames*out+hz-1)/hz )) || exit 1
    echo "PASS $hz Hz $frames -> $out Hz $declared frames"
done
shasum -a 256 -c rates.sha

# Substitute a valid AAC with a one-frame-short edit list. For 192001 frames
# even the short version fits the mathematical floor. It must still disagree
# with the actual encoder input. Also inject missing PCM after a valid encode.
mkdir hooks
export REAL_MEDIA="$(command -v ffmpeg)"
cat > hooks/ffmpeg <<'HOOK'
#!/bin/bash
set -euo pipefail
if [[ $FAULT == pcm && " $* " == *" -f f32le "* ]]; then
    "$REAL_MEDIA" "$@" > decoded
    head -c "$(( $(stat -f %z decoded) - 8 ))" decoded
    exit
fi
"$REAL_MEDIA" "$@"
if [[ $FAULT == duration && " $* " == *' -profile:a aac_low '* ]]; then
    for output in .boombox-convert.*/output.m4a; do
        n=$(ffprobe -v error -select_streams a:0 -show_entries stream=duration_ts -of csv=p=0 "$output")
        "$REAL_MEDIA" -nostdin -v error -y -f lavfi -i "sine=r=96000:d=2,atrim=end_sample=$((n-1))" \
            -ac 2 -c:a aac -movie_timescale 96000 "$output"
    done
fi
HOOK
chmod +x hooks/ffmpeg
for hz in 96000 192000; do
    for fault in duration pcm; do
        dir=$hz-$fault
        mkdir "$dir"
        cp "rates/$hz-$((hz+1)).flac" "$dir/in.flac"
        BOOMBOX_TOOLS_PATH="$work/hooks:$PATH" FAULT=$fault run "$dir" 1 0 0 1 --format aac
        [[ ! -e "$dir/converted/in.m4a" ]] || exit 1
        if [[ $fault == duration ]]; then
            grep -Fq 'AAC format or length check failed' "$dir.log"
        else
            grep -Fq 'AAC sample count mismatch' "$dir.log"
        fi
    done
done
echo 'PASS reject missing AAC frame in timeline or PCM with and without resampling'
