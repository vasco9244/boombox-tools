#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
mkdir -p "$root/build/tests"
work="$(mktemp -d "$root/build/tests/native-io.XXXXXXXX")"
output_dir="$work"
pids=()
cleanup() {
    for pid in "${pids[@]:-}"; do [[ -z "$pid" ]] || kill -TERM "$pid" 2>/dev/null || true; done
    for pid in "${pids[@]:-}"; do [[ -z "$pid" ]] || kill -KILL "$pid" 2>/dev/null || true; done
    for pid in "${pids[@]:-}"; do [[ -z "$pid" ]] || wait "$pid" 2>/dev/null || true; done
    if [[ "$output_dir" != "$work" ]]; then rm -rf -- "$output_dir"; fi
    rm -rf -- "$work"
}
trap cleanup EXIT
# Keep FIFOs and symlinks on the normal test filesystem. The actual output
# and any replacements can live on a disposable non-POSIX filesystem.
if [[ -n ${BOOMBOX_TEST_SAVE_VOLUME:-} ]]; then
    output_dir=$(mktemp -d "$BOOMBOX_TEST_SAVE_VOLUME/boombox-save.XXXXXXXX")
fi
h="$BOOMBOX_TEST_PACKAGE/libexec/native-io"
reject() { if "$@"; then printf 'FAIL expected error: %s\n' "$*" >&2; exit 1; fi; }
wait_content() {
    local i
    for ((i=0;i<200;i++)); do [[ -s "$1" ]] && return; sleep .05; done
    printf 'FAIL no content: %s\n' "$1" >&2; exit 1
}
printf music > "$work/source"
"$h" save "$work/source" "$output_dir/target"
cmp "$work/source" "$output_dir/target"
: > "$work/empty"
"$h" save "$work/empty" "$output_dir/empty-output"
cmp "$work/empty" "$output_dir/empty-output"
printf existing > "$output_dir/target"
reject "$h" save "$work/source" "$output_dir/target"
[[ "$(cat "$output_dir/target")" == existing ]]
reject "$h" save "$work/missing" "$output_dir/partial"
[[ ! -e "$output_dir/partial" ]]
ln -s "$work/source" "$work/link"
reject "$h" save "$work/source" "$work/link"
[[ -L "$work/link" && "$(cat "$work/source")" == music ]]
printf 'PASS exclusive save and existing output protection\n'
# Feed one byte and keep the writer open, ensuring cancellation occurs after a partial write.
mkfifo "$work/fifo"
"$h" save "$work/fifo" "$output_dir/interrupted" & p=$!; pids+=("$p")
(printf x; exec sleep 15) > "$work/fifo" & q=$!; pids+=("$q")
wait_content "$output_dir/interrupted"
kill -TERM "$p"; code=0; wait "$p" || code=$?
[[ "$code" == 143 && ! -e "$output_dir/interrupted" ]]
kill "$q" 2>/dev/null || true; wait "$q" 2>/dev/null || true
pids=()
printf 'PASS interrupted partial save cleanup\n'
# A real write failure (not just a missing input) must remove only our output.
dd if=/dev/zero of="$work/large-source" bs=8192 count=1 2>/dev/null
reject /bin/bash -c 'ulimit -f 1; exec "$1" save "$2" "$3"' test "$h" "$work/large-source" "$output_dir/full"
[[ ! -e "$output_dir/full" ]]
printf 'PASS partial write failure cleanup\n'
# Replacing a pathname while its original inode is open must protect the replacement.
for mode in interrupted complete; do
    fifo="$work/replaced-$mode.fifo"; target="$output_dir/replaced-$mode"
    release="$work/release-$mode"
    mkfifo "$fifo"
    "$h" save "$fifo" "$target" & p=$!; pids+=("$p")
    (printf x; while [[ ! -e "$release" ]]; do sleep .05; done; printf y) > "$fifo" & q=$!; pids+=("$q")
    wait_content "$target"
    mv "$target" "$target-owned"
    printf keep > "$target"
    code=0
    if [[ "$mode" == interrupted ]]; then
        kill -TERM "$p"; wait "$p" || code=$?
        [[ "$code" == 143 ]]
        kill -TERM "$q"; wait "$q" 2>/dev/null || true
    else
        touch "$release"; wait "$q"; wait "$p" || code=$?
        [[ "$code" == 1 && "$(cat "$target-owned")" == xy ]]
    fi
    [[ "$(cat "$target")" == keep ]]
    pids=()
done
printf 'PASS replaced output inode protection and final identity check\n'

# Change the original after save-conversion has verified it and started writing.
# The controlled stream holds the write open without timing a real encoder.
cd "$work"
printf first > original
token=$("$h" copy-input original protected)
mkfifo pending
target="$output_dir/pending.mp3"
"$h" save-conversion pending "$target" original "$token" & p=$!; pids+=("$p")
(printf x; while [[ ! -e resume ]]; do sleep .05; done; printf y) >pending & q=$!; pids+=("$q")
wait_content "$target"
printf other > replacement
mv replacement original
touch resume
code=0; wait "$q"; wait "$p" || code=$?
pids=()
[[ $code == 1 && ! -e $target && $(cat original) == other && $(cat protected) == first ]]
printf 'PASS input replaced during MP3 save, partial output discarded\n'
