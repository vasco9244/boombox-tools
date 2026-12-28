#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
package=${BOOMBOX_TEST_PACKAGE:-"$root/build/dev-current"}
cli="$(cd "$package/bin" && pwd -P)/boombox-convert"
mkdir -p "$root/build/tests"
work=$(mktemp -d "$root/build/tests/peak-failures.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
fail() { cat "$work"/*.log >&2; printf 'FAIL peak: %s\n' "$*" >&2; exit 1; }

export PEAK_FORMAT=MP3
suffix=mp3
if [[ ${1:-} == --aac ]]; then export PEAK_FORMAT=AAC; suffix=m4a; fi
convert() {
    if [[ $PEAK_FORMAT == AAC ]]; then "$cli" --format aac; else "$cli"; fi
}
# Use real encodes. Inject faults only into the decoded measurement stream.
export PEAK_FFMPEG="$(command -v ffmpeg)" PEAK_TRACE="$work/trace"
mkdir "$work/bin" "$work/input" "$PEAK_TRACE"
cat > "$work/bin/ffmpeg" <<'WRAPPER'
#!/bin/bash
set -euo pipefail
case " $* " in
    *' libmp3lame '*|*' -profile:a aac_low '*)
        previous=
        for arg in "$@"; do
            if [[ $previous == -i ]]; then input=$arg; break; fi
            previous=$arg
        done
        [[ $input == ./*/source/*.m4a ]] || exit 90
        if [[ $PEAK_FORMAT == AAC ]]; then
            [[ " $* " == *' -c:a aac -profile:a aac_low -b:a 256k '* ]]
        else
            [[ " $* " == *' -q:a 0 '* ]]
        fi
        name=${input##*/}
        name=${name%.m4a}
        echo "$name" > "$PEAK_TRACE/current"
        echo "$*" >> "$PEAK_TRACE/$name.enc"
        ;;
    *' -f f32le '*)
        if [[ $PEAK_FORMAT == AAC ]]; then
            [[ " $* " == *' -c:a aac '* ]]
        else
            [[ " $* " == *' mp3float '* ]]
        fi
        name=$(< "$PEAK_TRACE/current")
        echo decode >> "$PEAK_TRACE/$name.dec"
        [[ $name != empty ]] || exit 0
        pcm="$PEAK_TRACE/$name.pcm"
        "$PEAK_FFMPEG" "$@" > "$pcm"
        [[ $(stat -f %z "$pcm") == 76800 ]]
        case $name in
            decoder) cat "$pcm"; exit 17 ;; # Valid PCM cannot mask a failed decoder.
            short)   head -c 76792 "$pcm"; exit 0 ;;
            partial) head -c 76799 "$pcm"; exit 0 ;;
            good)    cat "$pcm"; exit 0 ;;
            retry)   if (( $(wc -l < "$PEAK_TRACE/$name.dec") > 2 )); then cat "$pcm"; exit 0; fi ;;
        esac
        # Replace only the very last right-channel sample. A one-ULP
        # overshoot would be rounded away by common peak level meters.
        head -c 76796 "$pcm"
        case $name in
            retry|limit) printf '\001\000\200\277' ;;
            nan)         printf '\000\000\300\177' ;;
            inf)         printf '\000\000\200\177' ;;
            *)           exit 92 ;;
        esac
        exit 0 ;;
esac
exec "$PEAK_FFMPEG" "$@"
WRAPPER
chmod +x "$work/bin/ffmpeg"
ffmpeg -nostdin -v error -f lavfi -i 'sine=frequency=997:sample_rate=48000:duration=0.2' \
    -ac 2 -c:a alac "$work/seed.m4a"
cd "$work/input"
rejected=(limit nan inf partial short empty decoder)
for name in "${rejected[@]}" retry good; do cp "$work/seed.m4a" "$name.m4a"; done
status=0
BOOMBOX_TOOLS_PATH="$work/bin:$PATH" convert > "$work/first.log" 2>&1 || status=$?
[[ $status == 1 ]] || fail "expected exit 1, got $status"
grep -Fxq 'SUMMARY SAVED 2 / EXISTING 0 / EXCLUDED 0 / FAILED 7 / PENDING 0' "$work/first.log" || fail 'first counts'
for reason in Non-finite Incomplete Empty "above 0 dBFS after final attempt" "decode or peak check failed" "${PEAK_FORMAT} sample count mismatch"; do
    grep -Fq "$reason" "$work/first.log" || fail "$reason"
done
[[ $(grep -Fc 'over 1/19200' "$work/first.log") == 6 ]] || fail 'single-sample overshoots'
for name in "${rejected[@]}" retry good; do
    case $name in retry) n=3 ;; limit) n=4 ;; *) n=1 ;; esac
    for phase in enc dec; do
        trace=$PEAK_TRACE/$name.$phase
        [[ -s $trace && $(wc -l < "$trace") -eq $n ]] || fail "$name $phase attempts"
    done
    awk 'NR == 1 && /volume=/ {exit 1}
         NR > 1 && !/ -af volume=[0-9.]+:precision=double / {exit 1}' "$PEAK_TRACE/$name.enc" || fail "$name gain"
    cmp "$work/seed.m4a" "$name.m4a"
done
for name in "${rejected[@]}"; do
    [[ ! -e converted/$name.$suffix && ! -L converted/$name.$suffix ]] || fail "$name saved despite inspection failure"
done
for name in retry good; do
    [[ -s converted/$name.$suffix ]] || fail "$name not saved"
    cp "converted/$name.$suffix" "$work/$name.$suffix"
done
[[ -z $(find . -name '.boombox-convert.*' -print) ]] || fail 'temporary files left behind'
echo "PASS $PEAK_FORMAT peak" 'retry from source (3), upper bound (4), nonfinite/partial/empty/decoder failures, continuation and exit 1'

# Removing the faults must repair only the missing outputs.
convert > "$work/repeat.log" 2>&1 || fail 'recovery'
grep -Fxq 'SUMMARY SAVED 7 / EXISTING 2 / EXCLUDED 0 / FAILED 0 / PENDING 0' "$work/repeat.log" || fail 'recovery counts'
for name in retry good; do cmp "$work/$name.$suffix" "converted/$name.$suffix"; done
for name in "${rejected[@]}" retry good; do
    cmp "$work/seed.m4a" "$name.m4a"
    [[ -s converted/$name.$suffix ]] || fail "$name missing after recovery"
done
echo "PASS $PEAK_FORMAT peak" 'recovery, SKIP and source protection'
