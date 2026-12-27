#!/bin/bash
# Synthetic audio only. Never play the near-full-scale noise.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
package=${BOOMBOX_TEST_PACKAGE:-"$root/build/dev-current"}
cli="$(cd "$package/bin" && pwd -P)/boombox-convert"
mkdir -p "$root/build/tests"
work=$(mktemp -d "$root/build/tests/mp3-input.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
fail() { cat "$work"/*.log >&2; printf 'FAIL MP3 input: %s\n' "$*" >&2; exit 1; }
export INPUT_FIXTURE="$work" INPUT_PROBE="$(command -v ffprobe)"
mkdir -p "$work/bin" "$work/in/converted"
cd "$work"

# Titles identify each temporary MP3 regardless of discovery order or staging path.
# Let the real duration probe return its own stdout and status, changing the
# original input exactly once after a successful probe and before the CLI resumes.
cat > bin/ffprobe <<'WRAPPER'
#!/bin/bash
set -euo pipefail
mp3=${!#}
if [[ $mp3 != *.mp3 || " $* " != *duration_ts* ]]; then exec "$INPUT_PROBE" "$@"; fi
name=$("$INPUT_PROBE" -v error -show_entries format_tags=title -of csv=p=0 "$mp3")
"$INPUT_PROBE" "$@" || exit $?
cd "$INPUT_FIXTURE"
echo "$name" >> probes
case $name in FIRST|WRITE|QUIET|CLONE|LINK|GONE) ;; *) exit 0 ;; esac
[[ ! -e $name.done ]] || exit 0
src="in/$name.m4a"
case $name in
    FIRST|QUIET|CLONE) mv "$name.next" "$src" ;;
    WRITE) cat WROTE.m4a > "$src"; touch -r WRITE.m4a "$src" ;;
    LINK) mv "$src" LINK.saved; ln -s ../LINK.saved "$src" ;;
    GONE) mv "$src" GONE.saved ;;
esac
touch "$name.done"
WRAPPER
chmod +x bin/ffprobe
noise='anoisesrc=sample_rate=48000:duration=3:color=white:amplitude=0.98:seed=77'
tone='sine=frequency=440:sample_rate=48000:duration=3'
fixture() {
    ffmpeg -nostdin -v error -xerror -n -f lavfi -i "$2" -af 'pan=stereo|c0=c0|c1=c0' \
        -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 -metadata title="$1" "$1.m4a"
}
fixture FIRST "$noise"
for name in SECOND WRITE WROTE CLONE LINK GONE GOOD SKIP; do fixture "$name" "$tone"; done
fixture QUIET 'sine=frequency=997:sample_rate=48000:duration=3'
# WRITE -> WROTE changes one byte in the tag, preserving inode, size and mtime.
touch -t 202001010000 WRITE.m4a CLONE.m4a
diffs=$(cmp -l WRITE.m4a WROTE.m4a || [[ $? == 1 ]])
[[ -n $diffs && $diffs != *$'\n'* ]] || exit 1
changed=(FIRST WRITE QUIET CLONE LINK GONE)
for name in "${changed[@]}" GOOD SKIP; do cp -p "$name.m4a" in/; done
for name in FIRST QUIET; do cp SECOND.m4a "$name.next"; done
cp -p CLONE.m4a CLONE.next
printf 'existing output\n' > existing
cp existing in/converted/SKIP.mp3
cd in
original=$(stat -f '%d:%i:%z:%Fm' WRITE.m4a)
clone=$(stat -f '%i' CLONE.m4a)
status=0
BOOMBOX_TOOLS_PATH="$work/bin:$PATH" "$cli" > ../stdout.log 2> ../first.log || status=$?
for name in "${changed[@]}"; do
    [[ -f ../$name.done ]] || fail "$name fault not injected"
done
[[ $(stat -f '%d:%i:%z:%Fm' WRITE.m4a) == "$original" ]] || fail 'overwrite metadata'
[[ $(stat -f '%i' CLONE.m4a) != "$clone" ]] || fail 'identical replacement inode'
[[ -L LINK.m4a && $(readlink LINK.m4a) == ../LINK.saved ]] || fail 'link modified'
[[ ! -e GONE.m4a && ! -L GONE.m4a ]] || fail 'missing input restored by converter'
cmp ../GONE.m4a ../GONE.saved
cmp ../LINK.m4a ../LINK.saved
check_sources() {
    local name
    for name in FIRST QUIET; do cmp ../SECOND.m4a "$name.m4a"; done
    cmp ../WROTE.m4a WRITE.m4a
    for name in CLONE GOOD SKIP; do cmp "../$name.m4a" "$name.m4a"; done
    cmp ../existing converted/SKIP.mp3
    [[ -z $(find . -name '.boombox-convert.*' -print) ]] || fail 'temporary files left behind'
}
check_sources
[[ $status == 1 ]] || fail "expected exit 1, got $status"
grep -Fxq 'SUMMARY SAVED 1 / EXISTING 1 / EXCLUDED 0 / FAILED 6 / PENDING 0' ../first.log || fail 'first counts'
grep -Eq 'FIRST\.m4a .*attempt 1/4 .*over [1-9][0-9]*/288000' ../first.log || fail 'retry fixture'
grep -Eq 'QUIET\.m4a .*attempt 1/4 .*over 0/288000' ../first.log || fail 'save fixture'
[[ $(wc -l < ../probes) -eq 7 ]] || fail 'unexpected retry after input change'
for name in "${changed[@]}"; do
    [[ ! -e converted/$name.mp3 && ! -L converted/$name.mp3 ]] || fail "$name saved"
    awk -v track="./$name.m4a" '$1 == "START" {active = ($2 == track)}
        active && /^ERROR Input / {found = 1}
        END {exit !found}' ../first.log || fail "$name reason"
done
title() { ffprobe -v error -show_entries format_tags=title -of csv=p=0 "converted/$1.mp3"; }
[[ $(title GOOD) == GOOD ]] || fail 'unaffected track'
cp converted/GOOD.mp3 ../good.mp3
echo 'PASS MP3 input replacement before retry and save, same-inode overwrite, identical copy, link, missing, exit 1'

# Repair only the link and missing path. Re-run on the new inputs without faults.
unlink LINK.m4a
for name in LINK GONE; do mv "../$name.saved" "$name.m4a"; done
"$cli" > ../repeat.log 2>&1 || fail 'recovery'
grep -Fxq 'SUMMARY SAVED 6 / EXISTING 2 / EXCLUDED 0 / FAILED 0 / PENDING 0' ../repeat.log || fail 'recovery counts'
check_sources
cmp ../good.mp3 converted/GOOD.mp3
for name in LINK GONE; do cmp "../$name.m4a" "$name.m4a"; done
for name in FIRST QUIET; do [[ $(title "$name") == SECOND ]] || fail "$name recovery tag"; done
[[ $(title WRITE) == WROTE ]] || fail 'overwrite recovery tag'
for name in CLONE LINK GONE; do [[ $(title "$name") == "$name" ]] || fail "$name recovery tag"; done
echo 'PASS MP3 input recovery, current tags, unchanged inputs and existing outputs'

# Chunked I/O must not retain a whole song's worth of Data objects.
cd "$work"
swiftc -swift-version 5 "$root/tests/test_mp3_input_memory.swift" -o measure
/usr/sbin/mkfile -n 96m large
./measure "${cli%/*}/../libexec/native-io" | tee memory.log
cmp large snapshot
echo 'PASS bounded memory during MP3 input copy and recheck'

# Metadata-only changes between copying, encoding and publication are allowed.
native="${cli%/*}/../libexec/native-io"
cp GOOD.m4a ctime.m4a
token=$("$native" copy-input ctime.m4a private.m4a)
chmod 0400 ctime.m4a
"$native" check-input ctime.m4a "$token"
"$native" save-copy private.m4a retained.m4a ctime.m4a "$token"
cmp retained.m4a GOOD.m4a
echo 'PASS ctime-only change with matching content'
