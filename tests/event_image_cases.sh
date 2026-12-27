# Sourced only by test_scrb2_image.sh, using its fresh verified exFAT image.
[[ $mode == --events && $volume =~ ^BB[A-F0-9]{8}$ ]]
verify_card
root=$(cd "$here/.." && pwd -P)
plan_event() {
    local dir=$1 name=$2 expected=$3 rc=0
    shift 3
    verify_card
    (cd "$input/$dir" && "$real_cli" --events --dry-run --volume "$volume" "$@") \
        > "$out/$name.jsonl" 2>"$out/$name.stderr" || rc=$?
    echo "$rc" > "$out/$name.rc"
    [[ $rc == "$expected" ]] || { tail -3 "$out/$name.stderr"; fail "$name: wrong exit $rc"; }
}
check_small_plans() {
plan_event empty zero 1
for caseName in zero; do
    jq -se 'all(.[];.data.stage!="media_scan" and .data.stage!="names" and .type!="entry" and .data.required_bytes==null)' "$out/$caseName.jsonl" >/dev/null
done
jq -se '.[-1].data.reason=="empty"' "$out/zero.jsonl"
# Nonmusic and links must be refused. exFAT does not support symlinks.
(cd "$card"; verify_card; printf keep > note.txt)
plan_event valid other 1
jq -se 'any(.[];.data.other>=1) and .[-1].data.reason=="media.unsafe"' "$out/other.jsonl"
(cd "$card"; verify_card; [[ $(cat note.txt) == keep ]]; unlink note.txt)
(
    source "$impl"
    mkdir -p "$input/links"
    ln -s ../valid/track.mp3 "$input/links/alias"
    destination_dir="$input/links"
    original_device=$(/usr/bin/stat -f %d "$destination_dir")
    if card_state plan; then fail 'link accepted'; fi
    [[ -L $destination_dir/alias ]]
    allocation=4096
    plan_count=1
    plan_stats=('0:0:1000:0:0')
    if check_plan_capacity 1 || check_plan_capacity unknown; then fail 'capacity'; fi
)
plan_event files names 1
jq -se '.[-1].data.reason=="media.names"' "$out/names.jsonl"
plan_event library redraw 0 --profile Capped --shuffle
"${real_cli%/*}/boombox-config" --events --resolve --for writesd --dry-run --volume "$volume" --profile Capped --shuffle \
    > "$out/write-settings.jsonl" 2>"$out/write-settings.stderr"
echo 0 > "$out/write-settings.rc"
plan_event library again 0 --profile Capped --shuffle
# Compare actual output SHA and source path against real plans, including an extra file.
(
    mkdir "$input/from"
    cd "$input/from"
    cp "$work/old.mp3" original.mp3
    "${real_cli%/*}/boombox-convert" --events > "$out/from.jsonl" 2>"$out/from.stderr"
    echo 0 > "$out/from.rc"
)
plan_event from/converted same 0
cp "$work/sentinel.mp3" from/converted/old.mp3
plan_event from/converted extra 0
mv from/converted/old.mp3 from/converted/original.mp3
plan_event from/converted different 0
echo 'PASS T06 T08 T09 T10 T11 T20 same-label swap, plans, approvals, changes, independent comparison'
}

# The test copy can create AppleDouble metadata alongside each music file.
# Count all actual deletions, independently from the number of erased songs.
check_large_plans() {
cp "$work/old.mp3" many/A/200.mp3
source "$here/event_probe.sh"
install_probe "$work/hooks"
swiftc "$here/receive.swift" -o "$work/receive"
(
    cd "$input/many"
    verify_card
    TEST_GATE="$work/permit" PATH="$work/hooks:$PATH" "$work/receive" "$out/allExcluded" "$real_cli" --events --dry-run --volume "$volume" --format flac
    [[ -s $work/permit && -d $work/permit.started && $(cat "$out/allExcluded.rc") == 1 && $(wc -c < "$out/allExcluded.stderr") -gt 262144 ]]
    verify_card
)
echo 'PASS T02 writesd 201 received started and inspect while first probe blocked'
jq -se '.[-1].data.counts.excluded==201 and all(.[];.data.stage!="media_scan" and .data.stage!="names" and .type!="entry" and .data.required_bytes==null)' "$out/allExcluded.jsonl"
plan_event many card 0 --shuffle
/usr/bin/osascript -l JavaScript "$here/event_client.js" "$root" "$out" card redraw again from same extra different zero allExcluded names other matched mismatch
expected=$(jq -r 'select(.type=="plan" and .data.erase_files!=null)|.data.erase_files' "$out/card.jsonl")
# Retain the normal TTY prompt, source validation, erase list, byte verification
# and destination checks. Only inject I/O failure in the virtual image process.
cli="$work/interrupted"
{
    echo '#!/bin/bash'
    printf 'source %q\n' "$impl"
    declare -p work card card_image volume out
    declare -f field image_entity verify_card
    (source "$impl"; declare -f erase_entry) | sed '1s/erase_entry/original_erase/'
    cat <<'DRIVER'
verify_card
trap 'printf "%s %s %s\n" "$deleted" "$copied" "$plan_count" > "$out/$FAULT.state"' EXIT
erase_entry() {
    if [[ $FAULT == erase && $deleted == 5 ]]; then return 1; fi
    original_erase "$@"
}
cp() {
    if [[ $FAULT == disconnect && $copied == 83 ]]; then return 1; fi
    /bin/cp "$@"
}
main "$@" 3>&1 >&2
DRIVER
} > "$cli"
chmod 700 "$cli"
export FAULT=disconnect
run_cli "$input/many" connection-loss partial --shuffle
verify_card
read -r deleted copied total < "$out/disconnect.state"
[[ $deleted == "$expected" && $copied == 83 && $total == 201 && $((total-copied)) == 118 ]]
files=("$card"/[0-9]*.mp3)
[[ ${#files[@]} == 83 ]]
saved=$copied
before=$(find "$card" -mindepth 1 -maxdepth 1 -type f | wc -l)
export FAULT=erase
run_cli "$input/many" erase-stop partial --shuffle
verify_card
read -r deleted copied total < "$out/erase.state"
files=("$card"/[0-9]*.mp3)
after=$(find "$card" -mindepth 1 -maxdepth 1 -type f | wc -l)
[[ $deleted == 5 && $copied == 0 && $total == 201 && $((before-after)) == 5 ]]
jq -n --argjson removed "$expected" --argjson partial "$deleted" --argjson verified "$saved" \
    '[{kind:"sd_write",state:"changed",deleted:$removed,copied:$verified},{kind:"sd_write",state:"changed",deleted:$partial,copied:0}]' > "$out/faults.json"
/usr/bin/osascript -l JavaScript "$here/event_client.js" "$root" "$out" --faults
echo "PASS T12 T22 changed, deleted $expected entries (200 tracks), copied 83 unverified 118; erase stopped after 5; reinspection required"
}
