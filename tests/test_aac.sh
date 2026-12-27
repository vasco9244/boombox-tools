#!/bin/bash
# Real synthetic codecs and the packaged CLI; no playback or library access.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
package=${BOOMBOX_TEST_PACKAGE:-"$root/build/dev-current"}
cli="$(cd "$package/bin" && pwd -P)/boombox-convert"
mkdir -p "$root/build/tests"
work=$(mktemp -d "$root/build/tests/aac.XXXXXXXX")
trap 'rc=$?; if ((rc && rc != 77)); then tail -20 "$work"/*.log >&2 || :; fi; rm -rf -- "$work"' EXIT
cd "$work"
media() { ffmpeg -nostdin -v error -xerror -n "$@"; }
mkdir -p in/album bad/converted hooks
media -f lavfi -i color=red:size=100x100 -frames:v 1 -c:v png cover.png
tags=(-metadata title=耳 -metadata artist=Fixture -metadata album=Stereo -metadata track=3)
picture=(-i cover.png -map 0:a -map 1:v -c:v copy -disposition:v attached_pic)
for rate in 44100 48000; do
    # Distinct channels, non-integral packet count, signal at both ends.
    if [[ $rate == 44100 ]]; then codec=flac; ext=FLAC; else codec=alac; ext=m4a; fi
    media -f lavfi -i "anoisesrc=r=$rate:d=10.0002:a=0.15:seed=177,pan=stereo|c0=c0|c1=-0.7*c0" \
        "${picture[@]}" -c:a "$codec" "${tags[@]}" "in/album/$rate.$ext"
done
noise='anoisesrc=r=48000:d=3:a=0.98:seed=77,pan=stereo|c0=c0|c1=c0'
media -f lavfi -i "$noise" -c:a alac in/hot.m4a
media -f lavfi -i "$noise" "${picture[@]}" -c:a aac -b:a 128k "${tags[@]}" in/pass.M4A
media -f lavfi -i "$noise" "${picture[@]}" -c:a libmp3lame -q:a 0 "${tags[@]}" in/keep.MP3
media -f lavfi -i 'sine=duration=0.003:sample_rate=44100' -c:a flac in/short.flac
shasum -a 256 in/*.* in/album/* > before
(cd in && "$cli" --events --format aac) > aac.jsonl 2> aac.log

cmp in/pass.M4A in/converted/pass.m4a
[[ ! -e in/converted/keep.m4a && -z $(find in/converted -iname '*.mp3' -print) ]]
for rate in 44100 48000; do
    audio=in/converted/album/$rate.m4a
    frames=$(ffprobe -v error -select_streams a:0 -show_entries stream=duration_ts -of csv=p=0 in/album/"$rate".*)
    ffprobe -v error -show_streams -show_format -of json "$audio" | jq -er --arg rate "$rate" --argjson frames "$frames" '
        .format.tags as $t | select($t.title=="耳" and $t.album=="Stereo" and $t.artist=="Fixture" and $t.track=="3") |
        .streams[] | select(.codec_type=="audio" and .codec_name=="aac" and .profile=="LC" and .channels==2
          and .sample_rate==$rate and .start_pts==0 and .duration_ts==$frames
          and (.bit_rate|tonumber)>230000 and (.bit_rate|tonumber)<280000) |
        "PASS AAC-LC \(.sample_rate) Hz \(.duration_ts) frames \(.bit_rate) bps"'
    media -i "$audio" -map 0:v:0 -c:v copy -frames:v 1 -f image2pipe - | cmp - cover.png
    media -i "$audio" -map 0:a:0 -f f32le decoded
    [[ $(stat -f %z decoded) == $((frames * 8)) ]]
    for end in head tail; do
        "$end" -c 4096 decoded | od -An -v -t f4 | awk '{for(i=1;i<=NF;i++) if ($i>0.01 || $i< -0.01) signal=1} END {exit !signal}'
    done
    unlink decoded
done
[[ $(media -i in/converted/short.m4a -map 0:a:0 -f f32le - | wc -c) -eq 528 ]]
media -i in/converted/hot.m4a -map 0:a:0 -f f32le - | od -An -v -t f4 |
    awk '{for(i=1;i<=NF;i++) if($i>1 || $i< -1) bad=1; n+=NF} END {exit (bad || n!=288000)}'
shasum -a 256 in/converted/*.m4a in/converted/album/*.m4a > aac.sha
(cd in && "$cli" --events) > mp3.jsonl 2> mp3.log

cmp in/keep.MP3 in/converted/keep.mp3
[[ -s in/converted/pass.mp3 && -s in/converted/album/44100.mp3 ]]
shasum -a 256 in/converted/*.mp3 in/converted/album/*.mp3 > mp3.sha
(cd in && "$cli" --events --format aac && "$cli" --events) > repeat.jsonl 2> repeat.log

[[ ! -e in/converted/converted ]]
shasum -a 256 -c before aac.sha mp3.sha
mkdir quiet
media -f lavfi -i 'sine=r=44100:d=1.0002' -c:a aac -b:a 96k quiet/calm.m4a
media -f lavfi -i 'sine=r=48000:d=1.0002' -c:a libmp3lame -b:a 128k -write_xing 0 quiet/steady.mp3
(cd quiet && "$cli" --events --format aac && "$cli" --events) > quiet.jsonl 2> quiet.log

cmp quiet/calm.m4a quiet/converted/calm.m4a
cmp quiet/steady.mp3 quiet/converted/steady.mp3
rc=0; (cd quiet && "$cli" --format aac --format aac) > usage.log 2>&1 || rc=$?
[[ $rc == 2 ]]
echo 'PASS full decode, edges, tags, cover, AAC/MP3 passthrough, over warnings, coexistence and repeat'

cp in/pass.M4A bad/A.m4a
cp in/album/44100.FLAC bad/A.flac
cp in/pass.M4A bad/link.m4a
ln -s ../A.m4a bad/converted/link.m4a
pos=$(ffprobe -v error -select_streams a:0 -show_entries packet=pos -of csv=p=0 bad/A.flac | sed -n '4p')
head -c "$pos" bad/A.flac > bad/cut.flac
cp in/hot.m4a bad/valid.m4a
rc=0; (cd bad && "$cli" --events --format aac) > bad.jsonl 2> bad.log || rc=$?
[[ $rc == 1 && -L bad/converted/link.m4a && -s bad/converted/valid.m4a && ! -e bad/converted/A.m4a && ! -e bad/converted/cut.m4a ]]

cmp in/pass.M4A bad/A.m4a
# Core Audio can put priming + trailing padding in duration_ts. Its valid
# decoder output is shorter. Compare the entire file and the PCM frame count.
# Only the runner can request a partial check. Report it explicitly, never as success.
enabled44100=1 enabled48000=1
for arg in "$@"; do
    case "$arg" in
        --without-aac44100) enabled44100=0 ;;
        --without-aac48000) enabled48000=0 ;;
        *) exit 1 ;;
    esac
done
set --
if ((enabled44100)); then set -- "$@" 44100; fi
if ((enabled48000)); then set -- "$@" 48000; fi
if (($#)); then
    mkdir core
    for rate in "$@"; do
        media -f lavfi -i "sine=sample_rate=$rate:duration=1.0027" -ac 2 "$rate.wav"
        /usr/bin/afconvert -f m4af -d aac -b 128000 "$rate.wav" "core/$rate.m4a"
    done
    (cd core && "$cli" --events --format aac) > core.jsonl 2> core.log

    for rate in "$@"; do
        cmp "core/$rate.m4a" "core/converted/$rate.m4a"
        frames=$(ffprobe -v error -select_streams a:0 -show_entries stream=duration_ts -of csv=p=0 "$rate.wav")
        jq -se --argjson n "$((frames*2))" 'any(.[];.type=="verification" and .data.over==0 and .data.samples==$n)' core.jsonl >/dev/null
    done
    echo 'PASS Core Audio AAC priming and padding, file identity and complete PCM'
fi
mkdir conflict
cp in/keep.MP3 conflict/A.mp3
cp in/pass.M4A conflict/A.m4a
rc=0; (cd conflict && "$cli" --events) > conflict.jsonl 2> conflict.log || rc=$?
[[ $rc == 1 && ! -e conflict/converted/A.mp3 ]]
cmp in/keep.MP3 conflict/A.mp3
cmp in/pass.M4A conflict/A.m4a

echo 'PASS same-stem MP3, AAC collisions, link and cut FLAC'

# Interpose only on the full float decode after encoding or while inspecting
# a passthrough copy. Leave the original and its replacement for comparison.
export REAL_FFMPEG="$(command -v ffmpeg)"
cat > hooks/ffmpeg <<'HOOK'
#!/bin/bash
set -eu
if [[ " $* " == *' -f f32le '* ]]; then
    case "$ACTION" in
        short) "$REAL_FFMPEG" "$@" > /dev/null; printf '\000\000\000\000'; exit 0 ;;
        change) mv "$SRC" saved; cp saved "$SRC" ;;
        temp) for f in .boombox-convert.*/source/*; do printf x >> "$f"; done ;;
        interrupt) kill -TERM "$RUNNER" ;;
    esac
fi
exec "$REAL_FFMPEG" "$@"
HOOK
chmod +x hooks/ffmpeg
for mode in encode copy mp3; do
    case $mode in
        encode) src=album/48000.m4a; ext=m4a ;;
        copy) src=pass.M4A; ext=m4a ;;
        mp3) src=keep.MP3; ext=mp3 ;;
    esac
    for action in change interrupt temp short; do
        if [[ $action == short && $mode == encode ]]; then continue; fi
        if [[ $mode == encode && $action == temp ]]; then continue; fi
        dir=$mode-$action
        mkdir "$dir"
        cp "in/$src" "$dir/input.$ext"
        rc=0
        (cd "$dir" && export BOOMBOX_TOOLS_PATH="$work/hooks:$PATH" ACTION="$action" SRC="input.$ext" &&
            /bin/bash -c 'export RUNNER=$$; if [[ $SRC == *.mp3 ]]; then exec "$1"; else exec "$1" --format aac; fi' check "$cli") \
              > "$dir.log" 2>&1 || rc=$?
        if [[ $action == interrupt ]]; then [[ $rc == 143 ]]; else [[ $rc == 1 ]]; fi
        [[ ! -e "$dir/converted/input.$ext" && -z $(find "$dir" -name '.boombox-*' -print) ]]
        cmp "in/$src" "$dir/input.$ext"
        # Separate check for the diagnostic wording, after status and file assertions.
        if [[ $action == short ]]; then grep -Fq 'decoded sample count mismatch' "$dir.log"; fi
        if [[ $action == change ]]; then cmp "in/$src" "$dir/saved"; fi
    done
done
echo 'PASS input replacement, copy digest mismatch, interrupt and cleanup'
bash "$root/tests/test_mp3_peak_failures.sh" --aac

# Functional acceptance uses typed results and independently decoded audio.
jq -se '.[-1].data.counts.saved==5 and any(.[];.type=="warning" and .data.code=="audio.peak") and
    any(.[];.type=="verification" and .data.attempt>1 and .data.over==0)' aac.jsonl >/dev/null
jq -se '.[-1].data.counts.saved==6 and any(.[];.type=="warning" and .data.code=="audio.peak")' mp3.jsonl >/dev/null
jq -se '[.[]|select(.type=="result")|.data.counts.existing]==[5,6]' repeat.jsonl >/dev/null
jq -se 'all(.[];.type!="warning")' quiet.jsonl >/dev/null
jq -se '.[-1].data.counts=={saved:1,failed:4}' bad.jsonl >/dev/null
if (($#)); then jq -se --argjson expected "$#" '.[-1].data.counts.saved==$expected' core.jsonl >/dev/null; fi
jq -se '.[-1].data.counts.failed==2' conflict.jsonl >/dev/null
echo 'PASS typed AAC verification, warnings, retry, skip and failure counts'

# Terminal text regression only.
grep -Fx 'SUMMARY SAVED 5 / EXISTING 0 / EXCLUDED 1 / FAILED 0 / PENDING 0' aac.log
grep -Fxq '(cd ./converted && boombox-writesd --dry-run --format aac)' aac.log
grep -E '^WARN .*pass.M4A .*0 dBFS' aac.log
grep -E '^INFO .*hot.m4a .*attempt [234]/4 .*over 0/' aac.log
grep -Fx 'SUMMARY SAVED 6 / EXISTING 0 / EXCLUDED 0 / FAILED 0 / PENDING 0' mp3.log
grep -E '^WARN .*keep.MP3 .*0 dBFS' mp3.log
grep -Fx 'SUMMARY SAVED 0 / EXISTING 5 / EXCLUDED 1 / FAILED 0 / PENDING 0' repeat.log
grep -Fx 'SUMMARY SAVED 0 / EXISTING 6 / EXCLUDED 0 / FAILED 0 / PENDING 0' repeat.log
[[ $(grep -c '^WARN' quiet.log || :) == 0 ]]
grep -Fx 'SUMMARY SAVED 1 / EXISTING 0 / EXCLUDED 0 / FAILED 4 / PENDING 0' bad.log
grep -F 'FLAC sample count mismatch' bad.log
if (($#)); then grep -Fx "SUMMARY SAVED $# / EXISTING 0 / EXCLUDED 0 / FAILED 0 / PENDING 0" core.log; fi
grep -Fx 'SUMMARY SAVED 0 / EXISTING 0 / EXCLUDED 0 / FAILED 2 / PENDING 0' conflict.log
echo 'PASS English AAC diagnostics'
if (($# < 2)); then
    touch "${BOOMBOX_PARTIAL_DONE:?}"
    exit 77
fi
