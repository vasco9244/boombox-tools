#!/bin/bash
# Byte-copy fixtures exercise planning and ordinary directories, never media erasure.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
package=${BOOMBOX_TEST_PACKAGE:-"$root/build/dev-current"}
impl="$(cd "$package/libexec" && pwd -P)/boombox-writesd"
mkdir -p "$root/build/tests"
work=$(mktemp -d "$root/build/tests/shuffle-flat.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
fail() { printf 'FAIL flat shuffle: %s\n' "$*" >&2; exit 1; }
source "$impl"
allocation=4096

reset_plan() {
    planning=1
    plan_sources=() plan_targets=() plan_stats=() plan_dirs=() plan_operations=()
    plan_count=0 plan_bytes=0 plan_dir_count=0 plan_operation_count=0
}

input="$work/input"
dest="$work/dest"
mkdir -p "$input" "$dest" "$work/original"
inputs=('Album A/shared.mp3' 'Album A/UPPER.MP3' $'Album A/深い (日本語)/曲名\n改行.Mp3'
        'Album B/shared.mp3' 'Album B/track 2.mp3' 'Album B/deeper/-last.mp3' 'root.mp3')
for ((i=0; i<${#inputs[@]}; i++)); do
    rel=${inputs[i]}
    if [[ $rel == */* ]]; then mkdir -p "$input/${rel%/*}"; fi
    printf 'track %d: %s\n' "$i" "$rel" > "$input/$rel"
    cp "$input/$rel" "$work/original/$i"
done
mkdir -p "$input/.spotlight-v100" "$input/Album A/.Trashes"
printf excluded > "$input/._hidden.mp3"
printf excluded > "$input/.spotlight-v100/excluded.mp3"
printf excluded > "$input/Album A/.Trashes/excluded.mp3"
printf excluded > "$input/skip.txt"
ln -s 'Album A' "$input/linked-folder"
ln -s root.mp3 "$input/linked.mp3"
ln -s missing "$input/dangling.MP3"

# Fixed draws make a global shuffle cross album boundaries without depending on
# Bash's PRNG sequence. Do not require every ordinary random run to interleave.
unset RANDOM
RANDOM=0
reset_plan
copy_tree "$input" "$dest" shuffle
[[ $plan_count == ${#inputs[@]} && $plan_dir_count == 1 &&
   ${plan_dirs[0]} == "$dest" && ${plan_operations[0]} == d:0 &&
   $plan_operation_count == $((plan_count + 1)) ]] || fail 'not a single flat complete plan'
validate_plan
check_plan_capacity 10000000
previous_album= transitions=0
for ((i=0; i<plan_count; i++)); do
    source_path=${plan_sources[i]}
    printf -v rank '%03d' "$((i + 1))"
    [[ ${plan_targets[i]} == "$dest/$rank ${source_path##*/}" &&
       ${plan_operations[i+1]} == "f:$i" ]] || fail 'target name or operation order differs'
    matches=0
    for rel in "${inputs[@]}"; do
        [[ $source_path != "$input/$rel" ]] || matches=$((matches + 1))
    done
    [[ $matches == 1 ]] || fail 'unexpected input in plan'
    for ((j=0; j<i; j++)); do
        [[ ${plan_sources[j]} != "$source_path" ]] || fail 'input appears more than once'
    done
    relative=${source_path#"$input"/}
    case "$relative" in
        'Album A/'*) album=A ;;
        'Album B/'*) album=B ;;
        *) continue ;;
    esac
    if [[ -n $previous_album && $album != "$previous_album" ]]; then transitions=$((transitions + 1)); fi
    previous_album=$album
done
[[ $transitions -ge 2 ]] || fail 'shuffle keeps each album as a contiguous block'
planned_sources=("${plan_sources[@]}")
planned_targets=("${plan_targets[@]}")
: > "$work/expected.log"
for source_path in "${planned_sources[@]}"; do printf 'COPY %s\n' "$source_path" >> "$work/expected.log"; done
RANDOM=12345
execute_plan > "$work/copy.log"
cmp "$work/expected.log" "$work/copy.log"
for ((i=0; i<plan_count; i++)); do
    [[ ${plan_sources[i]} == "${planned_sources[i]}" && ${plan_targets[i]} == "${planned_targets[i]}" ]] || fail 'plan changed during copying'
    cmp "${planned_sources[i]}" "${planned_targets[i]}"
done
outputs=("$dest"/*)
[[ ${#outputs[@]} == ${#inputs[@]} ]] || fail 'unexpected output count'
for output in "${outputs[@]}"; do [[ -f $output && ! -L $output ]] || fail 'output tree contains a directory or link'; done
for ((i=0; i<${#inputs[@]}; i++)); do cmp "$work/original/$i" "$input/${inputs[i]}"; done
[[ -L "$input/linked-folder" && -L "$input/linked.mp3" && -L "$input/dangling.MP3" ]] || fail 'input links changed'
echo 'PASS global shuffle preserves membership, duplicate basenames, special paths, source bytes and planned copy order'

# Numbering grows at 1000 tracks. Construct a plan to avoid 2000 filesystem reads.
for total in 999 1000; do
    reset_plan
    plan_count=$total
    for ((i=0; i<total; i++)); do
        plan_sources[i]="$input/track-$i.mp3"
        plan_stats[i]="stat-$i"
    done
    shuffle_plan_to_root "$dest"
    width=3
    [[ $total != 1000 ]] || width=4
    for ((i=0; i<total; i++)); do
        printf -v rank '%0*d' "$width" "$((i + 1))"
        source_path=${plan_sources[i]}
        index=${source_path##*/}
        index=${index#track-}
        index=${index%.mp3}
        [[ ${plan_targets[i]} == "$dest/$rank ${source_path##*/}" &&
           ${plan_stats[i]} == "stat-$index" ]] || fail 'padding boundary or source/stat association differs'
    done
    [[ $plan_dir_count == 1 && $plan_operation_count == $((total + 1)) ]] || fail 'padding changed plan cardinality'
done
echo 'PASS shuffle numbering and source metadata at the 999/1000 boundary'

# Inject a nested enumeration error without depending on filesystem permissions
# (the review harness may run as root). Even an if caller must see the failure.
(
    failed_input="$work/failed-input"
    failed_dest="$work/failed-dest"
    mkdir -p "$failed_input/A" "$failed_input/Z" "$failed_dest"
    printf keep > "$failed_input/A/song.mp3"
    eval "$(declare -f copy_tree | sed '1s/copy_tree/copy_tree_before_failure/')"
    copy_tree() {
        [[ $1 != "$failed_input/Z" ]] || return 73
        copy_tree_before_failure "$@"
    }
    reset_plan
    if copy_tree "$failed_input" "$failed_dest" shuffle; then fail 'nested collection failure was accepted'; fi
    [[ $(cat "$failed_input/A/song.mp3") == keep ]] || fail 'failed collection changed input'
    outputs=("$failed_dest"/*)
    [[ ${#outputs[@]} == 0 ]] || fail 'failed collection copied partial output'
)

mkdir -p "$work/empty" "$work/empty-dest" "$work/single/deep" "$work/single-dest"
reset_plan
copy_tree "$work/empty" "$work/empty-dest" shuffle
[[ $plan_count == 0 ]] || fail 'empty source has planned files'
if check_plan_capacity 10000000 2> "$work/empty.log"; then fail 'empty shuffle permits erasure'; fi
printf single > "$work/single/deep/song.mp3"
reset_plan
copy_tree "$work/single" "$work/single-dest" shuffle
[[ $plan_count == 1 && ${plan_targets[0]} == "$work/single-dest/001 song.mp3" ]] || fail 'single input not flattened'
validate_plan
execute_plan > "$work/single.log"
cmp "$work/single/deep/song.mp3" "$work/single-dest/001 song.mp3"

# Adding the rank can exceed the destination filename limit. Reject the plan
# before media erasure and identify the actual input, not its new target name.
mkdir "$work/long" "$work/long-dest" "$work/name-probe"
printf -v long_name '%0251d.mp3' 0
printf long > "$work/long/$long_name"
reset_plan
copy_tree "$work/long" "$work/long-dest" shuffle
if check_name_tree "$work/name-probe" "$work/long-dest" "$work/long" 2> "$work/long.log"; then
    fail 'overlong numbered name was accepted'
fi
grep -Fq "$work/long/$long_name" "$work/long.log" || fail 'name failure lost the actual input path'
[[ $(cat "$work/long/$long_name") == long ]] || fail 'rejected input changed'
outputs=("$work/long-dest"/*)
[[ ${#outputs[@]} == 0 ]] || fail 'name validation wrote to the destination'
echo 'PASS failed collection, empty and single-input shuffle; overlong targets rejected with the correct source path'
