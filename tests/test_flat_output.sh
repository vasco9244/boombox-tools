#!/bin/bash
# Feed synthetic tracks through the two native entry points without opening Music.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
installed=false
if [[ $# == 0 ]]; then
    package=$(cd "${BOOMBOX_TEST_PACKAGE:-$root/build/dev-current}" && pwd -P)
    bin=$package/bin
elif [[ $# == 3 && $1 == --installed ]]; then
    installed=true
    bin=$2/bin
    card_test=$root/tests/test_scrb2_image.sh
    evidence=$3
    [[ -f $card_test ]]
    [[ $evidence == /* && ! -e $evidence && ! -L $evidence ]]
    mkdir "$evidence"
else
    echo 'Usage: test_flat_output.sh [--installed KEG NEW_EVIDENCE_DIR]' >&2
    exit 2
fi
bin=$(cd "$bin" && pwd -P)
[[ -x $bin/boombox-export && -x $bin/boombox-record ]]
[[ -x $bin/boombox-convert && -x $bin/boombox-writesd ]]
work=$(mktemp -d "${TMPDIR:-/tmp}/flat-output.XXXXXXXX")
work=$(cd "$work" && pwd -P)
export XDG_CONFIG_HOME="$work/empty-config"
trap 'rm -rf -- "$work"' EXIT
fixture="$work/source"
mkdir "$fixture"
tones=(First Second Third)
for i in 0 1 2; do
    ffmpeg -nostdin -v error -f lavfi -i "sine=frequency=$((440 + 110*i)):duration=1" -ac 2 -c:a alac "$fixture/${tones[i]}.m4a"
done
names=('001 First' '002 Second' '003 Third')

check_flat_files() (
    cd "$1"
    shopt -s nullglob dotglob
    for entry in *; do [[ -f $entry && ! -L $entry ]]; done
    music=(*.m4a)
    [[ ${#music[@]} == 3 ]]
    for i in 0 1 2; do
        [[ ${music[i]} == "${names[i]}.m4a" ]]
        ffmpeg -nostdin -v error -i "${music[i]}" -f null -
    done

    reports=(export-log-*.tsv)
    sessions=(record-session-*.json)
    [[ ${#reports[@]} == 1 && ${#sessions[@]} == 1 ]]
    export_id=${reports[0]#export-log-}
    record_id=${sessions[0]#record-session-}
    jq -e 'map(.number) == ["001","002","003"]' "playlist-order-${export_id%.tsv}.json" >/dev/null
    grep -q $'^002\tSKIP\t' "${reports[0]}"
    [[ -f record-details-${record_id%.json}.log ]]
    grep -q $'^002\tRECORD\t' "record-log-${record_id%.json}.tsv"
    jq -e '.finished["002"].filename == "002 Second.m4a"' "${sessions[0]}" >/dev/null
)

cd "$work"
"$bin/boombox-export" --self-test-flat-output "$fixture" --dry-run --output '計画のみ' --playlist Fixture
"$bin/boombox-record" --self-test-flat-output "$fixture/Second.m4a" --dry-run --output '計画のみ' --playlist Fixture
[[ ! -e '計画のみ' ]]
mkdir '通常の出力' '指定した 出力先'
(
    cd '通常の出力'
    "$bin/boombox-export" --self-test-flat-output "$fixture" --playlist Fixture
    [[ -f '001 First.m4a' && ! -e '002 Second.m4a' && -f '003 Third.m4a' ]]
    "$bin/boombox-record" --self-test-flat-output "$fixture/Second.m4a" --playlist Fixture
)
check_flat_files "$work/通常の出力"
"$bin/boombox-record" --self-test-flat-output "$fixture/Second.m4a" --output '指定した 出力先' --playlist Fixture
"$bin/boombox-export" --self-test-flat-output "$fixture" --output '指定した 出力先' --playlist Fixture
check_flat_files "$work/指定した 出力先"
echo 'PASS default and explicit directories, 001–003 and both reports at the root'

# A repeat export creates its own report and keeps the first run and recordings intact.
(
    cd "$work/指定した 出力先"
    shasum -a 256 ./*.m4a ./*.tsv ./*.json ./*.log > "$work/before.sha256"
    code=0
    "$bin/boombox-export" --self-test-flat-output "$fixture" --playlist Fixture || code=$?
    [[ $code == 1 ]]
    shasum -a 256 -c "$work/before.sha256"
    reports=(export-log-*.tsv)
    [[ ${#reports[@]} == 2 ]]
)

if [[ $installed == false ]]; then evidence=$work; fi
cd "$work/通常の出力"
"$bin/boombox-convert" --version
"$bin/boombox-writesd" --version
/usr/bin/shasum -a 256 ./*.m4a > "$evidence/m4a.sha256"
"$bin/boombox-convert" > "$evidence/convert.log" 2>&1
grep -Fxq '(cd ./converted && boombox-writesd --dry-run)' "$evidence/convert.log"
/usr/bin/shasum -a 256 -c "$evidence/m4a.sha256"
[[ -d converted && ! -L converted ]]
cd converted
songs=(*.mp3)
[[ ${#songs[@]} == 3 ]]
for i in 0 1 2; do [[ ${songs[i]} == "${names[i]}.mp3" ]]; done
/usr/bin/shasum -a 256 ./*.mp3 > "$evidence/mp3.sha256"
if [[ $installed == true ]]; then
    /bin/bash "$card_test" --playlist "$bin/boombox-writesd" "$PWD" "$evidence/card"
    echo 'PASS installed commands, conversion and exFAT card write' | tee "$evidence/result.txt"
else
    mkdir "$work/card"
    (
        # Only the file planner and copier; the media selection/erase entry is never invoked.
        source "$package/libexec/boombox-writesd"
        planning=1
        copy_tree "$PWD" "$work/card" ascending
        validate_plan
        [[ $plan_count == 3 && $plan_dir_count == 1 ]]
        for i in 0 1 2; do [[ ${plan_targets[i]} == "$work/card/${names[i]}.mp3" ]]; done
        execute_plan > "$work/copy.log"
    )
    : > "$work/expected.log"
    for name in "${names[@]}"; do
        printf 'COPY %s/%s.mp3\n' "$PWD" "$name" >> "$work/expected.log"
        cmp "$name.mp3" "$work/card/$name.mp3"
    done
    diff -u "$work/expected.log" "$work/copy.log"
    echo 'PASS directory-only MP3 smoke test (no bottle acceptance)'
fi
