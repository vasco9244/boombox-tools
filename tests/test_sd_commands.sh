#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
mkdir -p "$root/build/tests"
work="$(mktemp -d "$root/build/tests/commands.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
cd "$work"
export HOME="$work/home"
mkdir -p "$HOME"
expect() {
    local expected="$1" code=0
    shift
    "$@" || code=$?
    if [[ "$code" != "$expected" ]]; then printf 'FAIL expected %s got %s: %s\n' "$expected" "$code" "$*" >&2; exit 1; fi
}
"$BOOMBOX_TEST_PACKAGE/bin/boombox-convert"
expect 2 "$BOOMBOX_TEST_PACKAGE/bin/boombox-convert" unexpected
ffmpeg -v error -nostdin -f lavfi -i 'sine=duration=0.1' -c:a flac A.FLAC
ffmpeg -v error -nostdin -i A.FLAC -c:a alac B.m4a
shasum -a 256 A.FLAC B.m4a > sources.sha256
"$BOOMBOX_TEST_PACKAGE/bin/boombox-convert"
shasum -a 256 -c sources.sha256
[[ -s work/A.mp3 && -s work/B.mp3 && ! -e A.mp3 && ! -e B.mp3 ]]
cp work/A.mp3 original.mp3.backup
printf bad > broken.flac
expect 1 "$BOOMBOX_TEST_PACKAGE/bin/boombox-convert" 2> skip.log
grep -q SKIP skip.log
cmp work/A.mp3 original.mp3.backup
[[ ! -e work/broken.mp3 && ! -e broken.mp3 && -z "$(find . -maxdepth 1 -name '.boombox-convert.*' -print)" ]]
printf 'PASS converters, failed input cleanup and existing output\n'
(
    # A failed per-folder name probe must not abort other folders. Use real
    # permissions, and restore them even when an assertion fails.
    mkdir -p readonly/sub readonly/work/sub
    cp A.FLAC readonly/sub/A.flac
    cp A.FLAC readonly/B.flac
    cp original.mp3.backup readonly/work/sub/A.mp3
    cd readonly
    trap 'chmod 755 work/sub' EXIT
    chmod 0555 work/sub
    [[ ! -w work/sub ]] || { echo 'FAIL read-only test requires an unprivileged user' >&2; exit 1; }
    convert="$BOOMBOX_TEST_PACKAGE/bin/boombox-convert"
    "$convert" > existing.log 2>&1
    grep -Fxq 'SUMMARY 成功 1件 / スキップ 1件 / 失敗 0件' existing.log
    [[ -s work/B.mp3 ]]
    cmp ../original.mp3.backup work/sub/A.mp3

    cp ../A.FLAC sub/missing.flac
    cp ../B.m4a C.m4a
    expect 1 "$convert" > mixed.log 2>&1
    grep -Fxq 'SUMMARY 成功 1件 / スキップ 2件 / 失敗 1件' mixed.log
    [[ -s work/C.mp3 && ! -e work/sub/missing.mp3 ]]
    grep -Fq 'work/sub/missing.mp3' mixed.log

    # Still reject both claims on a pre-existing name, even when the
    # containing folder cannot be used to create temporary markers.
    cp ../B.m4a sub/A.m4a
    expect 1 "$convert" > conflict.log 2>&1
    grep -Fq '出力先の競合' conflict.log
    grep -Fxq 'SUMMARY 成功 0件 / スキップ 2件 / 失敗 3件' conflict.log
    cmp ../original.mp3.backup work/sub/A.mp3
    cmp ../A.FLAC sub/A.flac
    cmp ../A.FLAC sub/missing.flac
    cmp ../B.m4a sub/A.m4a
)
echo 'PASS read-only existing output, new output, conflicting claims and independent conversions'
mkdir -p source dest
printf bb > source/b.MP3; printf a > source/a.mp3
printf skip > source/skip.txt; printf keep > dest/keep
/bin/bash -e -c '
source "$1"
planning=1
copy_tree "$2" "$3" descending
[[ "$plan_count" == 2 && "$plan_bytes" == 3 && "${plan_sources[0]}" == "$2/b.MP3" ]]
validate_plan
allocation=4096
if check_plan_capacity 1; then exit 90; fi
check_plan_capacity 10000000
chmod 000 "$2/a.mp3"
if validate_plan; then chmod 600 "$2/a.mp3"; exit 93; fi
chmod 600 "$2/a.mp3"
printf x >> "$2/a.mp3"
if validate_plan; then exit 91; fi
plan_count=0
if check_plan_capacity 10000000; then exit 92; fi
' test "$BOOMBOX_TEST_PACKAGE/libexec/boombox-writesd" "$work/source" "$work/dest"
[[ "$(cat dest/keep)" == keep ]]
contents=(dest/*)
[[ "${#contents[@]}" == 1 ]]
printf 'PASS SD planning, capacity and mutation checks (no device writes)\n'
mkdir -p ordered/Z ordered-dest
printf first > ordered/A.mp3
printf nested > ordered/Z/b.mp3
printf last > ordered/z.mp3
/bin/bash -e -c '
source "$1"
planning=1
copy_tree "$2" "$3" ascending
[[ "${plan_operations[*]}" == "d:0 f:0 d:1 f:1 f:2" ]]
[[ "${plan_sources[0]}" == "$2/A.mp3" && "${plan_sources[1]}" == "$2/Z/b.mp3" ]]
execute_plan
' test "$BOOMBOX_TEST_PACKAGE/libexec/boombox-writesd" "$work/ordered" "$work/ordered-dest"
cmp ordered/A.mp3 ordered-dest/A.mp3
cmp ordered/Z/b.mp3 ordered-dest/Z/b.mp3
cmp ordered/z.mp3 ordered-dest/z.mp3
printf 'PASS SD planned directory and file order (ordinary folders only)\n'
mkdir -p swap-src/A swap-dest escaped
printf one > swap-src/A/1.mp3
printf two > swap-src/A/2.mp3
/bin/bash -e -c '
    source "$1"
    planning=1
    copy_tree "$2" "$3" ascending
    cp() {
        /bin/cp "$@" || return 1
        if [[ $2 == */1.mp3 ]]; then
            mv swap-dest/A swap-dest/old
            ln -s "$PWD/escaped" swap-dest/A
        fi
    }
    if execute_plan; then exit 81; fi
    cmp swap-src/A/1.mp3 swap-dest/old/1.mp3
    [[ ! -e escaped/2.mp3 ]]
    # Write different bytes without changing the file size or inode.
    sleep 0.05
    printf new > "$2/A/1.mp3"
    if validate_plan; then exit 82; fi
' test "$BOOMBOX_TEST_PACKAGE/libexec/boombox-writesd" "$work/swap-src" "$work/swap-dest"
echo 'PASS SD parent replacement and equal-size source changes stop copying'
# Exercise shuffle planning/copying only in ordinary disposable folders.
bash "$root/tests/test_shuffle_flat.sh"

# Give the deletion primitive a fixed inventory of synthetic paths, even
# those rejected by normal eligibility (non-audio and link fixtures).
fixture_inventory() {
    local phase=plan cursor=0 other=0
    erase_root=$1
    erase_identity=$(stat -f '%d:%i' "$1")
    original_device=${erase_identity%%:*}
    probe_song() { return 0; }
    card_entries "$1"
    erase_count=$cursor
}
export -f fixture_inventory
mkdir -p card/old/.Spotlight-V100 card/.personal outside
system_dirs=(.Spotlight-V100 .Trashes .fseventsd .TemporaryItems .DocumentRevisions-V100)
for name in "${system_dirs[@]}"; do
    mkdir "card/$name"
    printf system > "card/$name/sentinel"
done
printf old > card/old/.Spotlight-V100/song.mp3
printf old > card/.personal/data
printf old > card/.DS_Store
printf old > card/._sidecar
printf old > card/song.mp3
printf keep > outside/sentinel
(
    trap 'chmod 700 card/.Spotlight-V100' EXIT
    chmod 000 card/.Spotlight-V100
    /bin/bash -e -c 'source "$1"; fixture_inventory "$2"; clear_card_contents "$2"' test "$BOOMBOX_TEST_PACKAGE/libexec/boombox-writesd" "$work/card"
)
for name in "${system_dirs[@]}"; do [[ $(cat "card/$name/sentinel") == system ]]; done
[[ ! -e card/old && ! -e card/.personal && ! -e card/.DS_Store && ! -e card/._sidecar && ! -e card/song.mp3 ]]

mkdir card-links
ln -s "$work/outside" card-links/.Spotlight-V100
ln -s "$work/missing" card-links/.Trashes
printf old > card-links/.fseventsd
/bin/bash -e -c 'source "$1"; fixture_inventory "$2"; clear_card_contents "$2"' test "$BOOMBOX_TEST_PACKAGE/libexec/boombox-writesd" "$work/card-links"
[[ ! -L card-links/.Spotlight-V100 && ! -L card-links/.Trashes && ! -e card-links/.fseventsd ]]
[[ $(cat outside/sentinel) == keep ]]
echo 'PASS erasure preserves only real root-level system directories and never follows links'

mkdir -p locked-card/locked
printf old > locked-card/locked/old.mp3
mkdir -p next
printf replacement > next/new.mp3
(
    trap 'chmod 700 locked-card/locked' EXIT
    chmod 500 locked-card/locked
    expect 1 /bin/bash -e -c '
        source "$1"
        planning=1
        copy_tree "$2" "$3" ascending
        fixture_inventory "$3"
        if clear_card_contents "$3"; then execute_plan; else exit 1; fi
    ' test "$BOOMBOX_TEST_PACKAGE/libexec/boombox-writesd" "$work/next" "$work/locked-card" 2> erase-error.log
)
[[ -f locked-card/locked/old.mp3 && ! -e locked-card/new.mp3 && -s erase-error.log ]]
echo 'PASS an ordinary erase error aborts before the first planned copy'

mkdir -p nearly-full/.TRASHES
/bin/dd if=/dev/urandom of=nearly-full/.TRASHES/retained bs=65536 count=32 2>/dev/null
/bin/bash -e -c '
    source "$1"
    available_bytes() { echo 0; }
    allocation=4096 plan_count=1 plan_dir_count=1
    plan_stats=("1:1:1:0:0")
    fixture_inventory "$2"
    if check_cleanup_capacity "$2"; then exit 1; fi
    mv "$2/.TRASHES/retained" "$2/old.mp3"
    fixture_inventory "$2"
    check_cleanup_capacity "$2"
' test "$BOOMBOX_TEST_PACKAGE/libexec/boombox-writesd" "$work/nearly-full"
echo 'PASS capacity only counts space reclaimable from ordinary data'

mkdir -p collisions/album collision-dest/album
printf music > collisions/album/song.mp3
expect 1 /bin/bash -e -c '
    source "$1"
    planning=1
    copy_tree "$2" "$3" ascending
    execute_plan
' test "$BOOMBOX_TEST_PACKAGE/libexec/boombox-writesd" "$work/collisions" "$work/collision-dest"
[[ ! -e collision-dest/album/song.mp3 ]]
echo 'PASS copying stops if a planned directory resolves to a retained directory'

# A removable old symlink can occupy a planned directory. The dry plan must
# not inspect or modify its referent, and the copy must use a new directory.
mkdir -p symlink-src/album symlink-dest symlink-out
printf local > symlink-src/album/track.mp3
mkdir symlink-out/track.mp3
printf preserve > symlink-out/track.mp3/sentinel
ln -s "$work/symlink-out" symlink-dest/album
/bin/bash -eu -c '
    source "$1"
    planning=1
    copy_tree "$2" "$3" ascending
    [[ -L "$3/album" ]]
    fixture_inventory "$3"
    clear_card_contents "$3"
    execute_plan
' test "$BOOMBOX_TEST_PACKAGE/libexec/boombox-writesd" "$work/symlink-src" "$work/symlink-dest"
[[ ! -L symlink-dest/album && $(cat symlink-out/track.mp3/sentinel) == preserve ]]
cmp symlink-src/album/track.mp3 symlink-dest/album/track.mp3
echo 'PASS replaced directory symlink without following it'

(
    source "$BOOMBOX_TEST_PACKAGE/libexec/boombox-writesd"
    plan_count=200 plan_dir_count=1
    for ((i=0;i<200;i++));do plan_stats[i]="1:$i:4195328:0:0";done
    for allocation in 65536 131072 262144;do
        check_plan_capacity $((870*1024*1024))
        if check_plan_capacity $((805*1024*1024));then exit 1;fi
        if (( allocation == 65536 ));then
            check_plan_capacity $((816*1024*1024))
        elif check_plan_capacity $((816*1024*1024));then exit 1;fi
    done
    for allocation in '' 0 4097 invalid;do if check_plan_capacity 999999999;then exit 1;fi;done
)
echo 'PASS per-file cluster rounding, metadata, 64/128/256 KiB, unavailable cluster'
mkdir -p late/album
printf old > late/album/a.mp3
(
    source "$BOOMBOX_TEST_PACKAGE/libexec/boombox-writesd"
    fixture_inventory "$work/late"
    # Even after the last full check, rmdir must leave unapproved children intact.
    printf new >late/album/keep.txt
    if clear_card_contents "$work/late" >after.log 2>&1;then exit 1;fi
    [[ ! -e late/album/a.mp3 && $(cat late/album/keep.txt) == new ]]
    grep -q '1/2' after.log
)
echo 'PASS partial cleanup reports its extent and never recursively removes new files'

# A change after the full input read must still stop approval. Use ordinary
# folders, a constant medium identity, and the packaged fingerprint routine.
for change in unchanged replace remove; do (
    source "$BOOMBOX_TEST_PACKAGE/libexec/boombox-writesd"
    source_dir="$work/verify-$change/src"
    destination_dir="$work/verify-$change/dst"
    mkdir -p "$source_dir" "$destination_dir"
    cp original.mp3.backup "$source_dir/new.mp3"
    cp original.mp3.backup "$destination_dir/old.mp3"
    original_device=$(/usr/bin/stat -f '%d' "$destination_dir")
    allocation=4096 filesystem=ExFAT medium=fixture
    resolver="$BOOMBOX_TEST_PACKAGE/libexec/boombox-config"
    settings=$("$resolver" resolve writesd)
    test_profile() {
        if [[ $1 == medium ]]; then printf '%s\n' "$medium"; else "$resolver" "$@"; fi
    }
    profile=test_profile
    planning=1 inspected=1
    copy_tree "$source_dir" "$destination_dir" ascending
    planning=0
    card_state plan
    [[ $plan_count == 1 && $erase_count == 1 ]]
    real_io=$io
    io=fingerprint_during_scan
    fingerprint_during_scan() {
        if [[ $1 == fingerprint && $2 == "$destination_dir/old.mp3" ]]; then
            case "$change" in
                replace)
                    cp original.mp3.backup "$work/replacement" || return 1
                    mv "$work/replacement" "$source_dir/new.mp3" || return 1 ;;
                remove) mv "$source_dir/new.mp3" "$work/moved" || return 1 ;;
            esac
            : > "$work/scan-$change" || return 1
        fi
        "$real_io" "$@"
    }
    status=0
    confirm_plan || status=$?
    [[ -f "$work/scan-$change" ]]
    if [[ $change == unchanged ]]; then
        [[ $status == 0 ]]
    else
        [[ $status != 0 ]] || { echo "FAIL approved late source $change" >&2; exit 1; }
    fi
    cmp original.mp3.backup "$destination_dir/old.mp3"
    [[ ! -e "$destination_dir/new.mp3" ]]
); done
echo 'PASS source replacement and removal during card scan stop approval'
