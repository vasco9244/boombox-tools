#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
package=${BOOMBOX_TEST_PACKAGE:-"$root/build/dev-current"}
cli="$(cd "$package/bin" && pwd -P)/boombox-convert"
[[ -x "$cli" ]] || { printf 'FAIL converter not executable: %s\n' "$cli" >&2; exit 1; }
mkdir -p "$root/build/tests"
work=$(mktemp -d "$root/build/tests/recursive.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
fail() { printf 'FAIL recursive conversion: %s\n' "$*" >&2; exit 1; }
run_cli() { (cd "$1" && "$cli") > "$2" 2>&1; }

# Generate one short signal and reuse it in both supported containers.
mkdir "$work/seed" "$work/tree" "$work/backups"
ffmpeg -v error -nostdin -f lavfi -i 'sine=frequency=997:duration=0.1' \
    -c:a flac "$work/seed/sample.flac"
ffmpeg -v error -nostdin -i "$work/seed/sample.flac" -c:a alac "$work/seed/sample.m4a"
tree="$work/tree"
m4a_inputs=('直下 (M4A).m4a' 'Album One/同名.M4A' 'Album One/work/nested.m4a' $'階層/深い (日本語)/改行\nフォルダ/曲 (二)\n改行.m4A')
flac_inputs=('直下.FLAC' 'Album (別)/同名.flac' '階層/深い (日本語)/混在.FlAc')
hidden_m4a=('.secret.m4a' '.隠し/中身.M4A' 'Album One/.hidden.m4a')
hidden_flac=('._sidecar.FLAC' 'Album (別)/.hidden/曲.FlAc')
existing='既存 (保護)/keep.FlAc'
copy_inputs() {
    local seed="$1" input
    shift
    for input in "$@"; do
        mkdir -p "$(dirname "$tree/$input")"
        cp "$seed" "$tree/$input"
    done
}
copy_inputs "$work/seed/sample.m4a" "${m4a_inputs[@]}" "${hidden_m4a[@]}"
copy_inputs "$work/seed/sample.flac" "${flac_inputs[@]}" "${hidden_flac[@]}" "$existing"
printf 'existing output must remain byte-identical\n' > "$work/existing.mp3"
mkdir -p "$tree/work/既存 (保護)" "$tree/WORK"
cp "$work/existing.mp3" "$tree/work/${existing%.*}.mp3"
adjacent='直下 (MP3).MP3'
ffmpeg -v error -nostdin -i "$work/seed/sample.flac" -c:a libmp3lame "$work/seed/sample.mp3"
cp "$work/seed/sample.mp3" "$tree/$adjacent"
# Both spellings are output roots on common case-insensitive Mac volumes.
cp "$work/seed/sample.flac" "$tree/work/excluded.FLAC"
cp "$work/seed/sample.m4a" "$tree/WORK/excluded.m4a"
mkdir -p "$work/outside/album"
cp "$work/seed/sample.m4a" "$work/outside/linked.m4a"
cp "$work/seed/sample.flac" "$work/outside/album/outside.FLAC"
ln -s "$work/outside/linked.m4a" "$tree/リンク.m4a"
ln -s "$work/outside/missing.FLAC" "$tree/dangling.FLAC"
ln -s "$work/outside/album" "$tree/linked-folder"

if ! run_cli "$tree" "$work/first.log"; then
    cat "$work/first.log" >&2
    fail 'initial conversion failed'
fi
inputs=("${m4a_inputs[@]}" "${flac_inputs[@]}" "$adjacent")
index=0
for input in "${inputs[@]}"; do
    output="${input%.*}.mp3"
    [[ -s "$tree/work/$output" ]] || fail "missing output under work: $output"
    [[ "$input" == "$adjacent" || ! -e "$tree/$output" ]] || fail "output created beside source: $output"
    cp "$tree/work/$output" "$work/backups/$index.mp3"
    index=$((index + 1))
done
grep -Fxq 'SUMMARY 成功 8件 / スキップ 1件 / 失敗 0件' "$work/first.log" || fail 'unexpected first-run counts'
for input in "${hidden_m4a[@]}" "${hidden_flac[@]}" 'リンク.m4a' 'dangling.FLAC'; do
    [[ ! -e "$tree/work/${input%.*}.mp3" && ! -L "$tree/work/${input%.*}.mp3" ]] || fail "excluded input converted: $input"
done
[[ ! -e "$work/outside/album/outside.mp3" ]] || fail 'directory symlink followed'
[[ ! -e "$tree/work/linked-folder" ]] || fail 'directory symlink input converted'
[[ ! -e "$tree/work/work" && ! -e "$tree/work/WORK" ]] || fail 'output root was processed as input'

if ! run_cli "$tree" "$work/repeat.log"; then
    cat "$work/repeat.log" >&2
    fail 'repeat conversion failed'
fi
grep -Fxq 'SUMMARY 成功 0件 / スキップ 9件 / 失敗 0件' "$work/repeat.log" || fail 'repeat run did not skip every existing output'
index=0
for input in "${inputs[@]}"; do
    cmp "$work/backups/$index.mp3" "$tree/work/${input%.*}.mp3"
    index=$((index + 1))
done
for input in "${m4a_inputs[@]}" "${hidden_m4a[@]}"; do cmp "$work/seed/sample.m4a" "$tree/$input"; done
for input in "${flac_inputs[@]}" "${hidden_flac[@]}" "$existing"; do cmp "$work/seed/sample.flac" "$tree/$input"; done
cmp "$work/existing.mp3" "$tree/work/${existing%.*}.mp3"
cmp "$work/seed/sample.mp3" "$tree/$adjacent"
cmp "$work/seed/sample.mp3" "$tree/work/${adjacent%.*}.mp3"
cmp "$work/seed/sample.flac" "$tree/work/excluded.FLAC"
cmp "$work/seed/sample.m4a" "$tree/WORK/excluded.m4a"
cmp "$work/seed/sample.m4a" "$work/outside/linked.m4a"
cmp "$work/seed/sample.flac" "$work/outside/album/outside.FLAC"
[[ -L "$tree/リンク.m4a" && -L "$tree/dangling.FLAC" && -L "$tree/linked-folder" ]] || fail 'symlink changed'
echo 'PASS recursive inputs, work output tree, special paths, exclusions and repeat protection'

# An output ancestor must not redirect writes through a symlink or be replaced.
for scope in root parent; do
    for kind in file symlink; do
        fixture="$work/collision-$scope-$kind"
        mkdir -p "$fixture/album" "$fixture-outside"
        cp "$work/seed/sample.m4a" "$fixture/album/blocked.m4a"
        printf 'keep output ancestor\n' > "$fixture-outside/sentinel"
        if [[ "$scope" == root ]]; then
            blocked="$fixture/work"
        else
            mkdir "$fixture/work"
            blocked="$fixture/work/album"
            cp "$work/seed/sample.flac" "$fixture/allowed.flac"
        fi
        if [[ "$kind" == symlink ]]; then
            ln -s "$fixture-outside" "$blocked"
        else
            cp "$fixture-outside/sentinel" "$blocked"
        fi
        status=0
        run_cli "$fixture" "$work/collision-$scope-$kind.log" || status=$?
        [[ "$status" == 1 ]] || fail "output ancestor $scope $kind did not fail safely"
        [[ ! -e "$fixture-outside/blocked.mp3" && ! -e "$fixture-outside/album" ]] || fail 'output ancestor symlink followed'
        [[ ! -e "$fixture/album/blocked.mp3" ]] || fail 'failed work output fell back to adjacent output'
        cmp "$work/seed/sample.m4a" "$fixture/album/blocked.m4a"
        if [[ "$kind" == symlink ]]; then
            [[ -L "$blocked" ]] || fail 'output ancestor symlink changed'
        else
            cmp "$fixture-outside/sentinel" "$blocked"
        fi
        if [[ "$scope" == parent ]]; then
            [[ -s "$fixture/work/allowed.mp3" ]] || fail 'unrelated output did not survive parent collision'
        fi
    done
done
echo 'PASS output directory collisions and symlinks preserve existing paths'

# These cover recursive discovery; flat input errors and argument validation
# remain in test_sd_commands.sh.
mkdir -p "$work/empty/one/two" "$work/invalid/deep/album"
run_cli "$work/empty" "$work/empty.log"
[[ ! -e "$work/empty/work" ]] || fail 'empty input tree created output directory'
printf 'not an audio file\n' > "$work/bad-input"
cp "$work/bad-input" "$work/invalid/deep/album/bad.FLaC"
status=0
run_cli "$work/invalid" "$work/invalid.log" || status=$?
[[ "$status" != 0 ]] || fail 'invalid nested audio returned success'
[[ ! -e "$work/invalid/work/deep/album/bad.mp3" && ! -e "$work/invalid/deep/album/bad.mp3" ]] || fail 'invalid nested audio produced an output'
cmp "$work/bad-input" "$work/invalid/deep/album/bad.FLaC"
echo 'PASS empty recursive tree and nested conversion failure'

# A find error after a valid entry must stop discovery before ANY encoding.
# Inject the failure explicitly so this also works when tests run as root.
mkdir "$work/stubs" "$work/enumeration"
cp "$work/seed/sample.m4a" "$work/enumeration/first.m4a"
cat > "$work/stubs/find" <<'FIND_STUB'
#!/bin/bash
printf 'called\n' > "$BOOMBOX_TEST_FIND_CALL"
printf './first.m4a\0'
printf 'injected enumeration failure\n' >&2
exit 73
FIND_STUB
cat > "$work/stubs/ffmpeg" <<'FFMPEG_STUB'
#!/bin/bash
printf 'called\n' > "$BOOMBOX_TEST_ENCODE_CALL"
exit 74
FFMPEG_STUB
chmod +x "$work/stubs/find" "$work/stubs/ffmpeg"
status=0
(
    cd "$work/enumeration"
    PATH="$work/stubs:$PATH" \
    BOOMBOX_TEST_FIND_CALL="$work/find-called" \
    BOOMBOX_TEST_ENCODE_CALL="$work/encode-called" \
        "$cli"
) > "$work/enumeration.log" 2>&1 || status=$?
[[ "$status" != 0 ]] || fail 'enumeration failure returned success'
[[ -s "$work/find-called" ]] || fail 'enumeration failure was not injected'
[[ ! -e "$work/encode-called" ]] || fail 'encoding started before discovery succeeded'
[[ ! -e "$work/enumeration/first.mp3" ]] || fail 'enumeration failure left an output'
[[ ! -e "$work/enumeration/work" ]] || fail 'enumeration failure created output directory'
cmp "$work/seed/sample.m4a" "$work/enumeration/first.m4a"
echo 'PASS enumeration failure aborts before conversion starts'

# Cutting just before a complete packet leaves no decoder error, but the
# STREAMINFO total still describes the original one-second source.
boundary="$work/frame-boundary"
mkdir "$boundary"
ffmpeg -v error -nostdin -f lavfi -i 'sine=frequency=440:duration=1:sample_rate=44100' \
    -c:a flac -frame_size 1024 "$work/seed/orig.flac"
pos=$(ffprobe -v error -select_streams a:0 -show_entries packet=pos -of csv=p=0 \
    "$work/seed/orig.flac" | sed -n '4p')
[[ $pos =~ ^[0-9]+$ && $pos -gt 0 ]] || fail 'could not locate the fourth packet'
head -c "$pos" "$work/seed/orig.flac" > "$boundary/short.fLaC"
[[ $(ffprobe -v error -select_streams a:0 -show_entries stream=duration_ts -of csv=p=0 "$boundary/short.fLaC") == 44100 ]] ||
    fail 'cut fixture did not declare 44100 samples'
[[ $(ffprobe -v error -select_streams a:0 -show_entries frame=nb_samples -of csv=p=0 "$boundary/short.fLaC" |
    awk '{s += $1} END {print s}') == 3072 ]] || fail 'cut fixture did not decode to 3072 samples'
# A non-seekable FLAC output cannot have its sample total filled in.
ffmpeg -v error -nostdin -i "$work/seed/orig.flac" -c:a flac -f flac pipe:1 > "$boundary/unknown.flac"
[[ $(ffprobe -v error -select_streams a:0 -show_entries stream=duration_ts -of csv=p=0 "$boundary/unknown.flac") == N/A ]] ||
    fail 'expected a FLAC with unspecified total samples'
ffmpeg -v error -nostdin -f lavfi -i 'sine=duration=0.003:sample_rate=44100' -c:a flac "$boundary/tiny.flac"
ffmpeg -v error -nostdin -f lavfi -i 'sine=duration=0.19:sample_rate=96000' -ac 2 -c:a flac "$boundary/hires.flac"
cp "$work/seed/sample.m4a" "$boundary/intact.m4a"
(cd "$boundary" && shasum -a 256 * > "$work/boundary.sha256")
status=0
run_cli "$boundary" "$work/boundary.log" || status=$?
[[ $status == 1 && ! -e "$boundary/work/short.mp3" ]] || fail 'accepted a FLAC truncated between frames'
grep -Fq '宣言 44100 / デコード 3072' "$work/boundary.log"
grep -Fxq 'SUMMARY 成功 4件 / スキップ 0件 / 失敗 1件' "$work/boundary.log"
for name in unknown tiny hires intact; do
    [[ -s "$boundary/work/$name.mp3" ]] || fail "missing valid output: $name"
done
(cd "$boundary" && shasum -a 256 -c "$work/boundary.sha256")
echo 'PASS FLAC frame-boundary cut rejected, unknown total, short, 96 kHz stereo and M4A accepted'

# A case or Unicode comparison by the shell cannot predict the result on
# every supported volume. Check with an independent lookup on the output FS.
check_names() {
    local left="$1" right="$2" location="$3" rc=0 aliases=false
    local dir="$work/$location"
    mkdir -p "$dir/work"
    cp "$work/seed/sample.m4a" "$dir/$left.m4a"
    cp "$work/seed/sample.flac" "$dir/$right.flac"
    : >"$dir/work/$left.mp3"
    if [[ -e "$dir/work/$right.mp3" ]]; then aliases=true; fi
    rm "$dir/work/$left.mp3"
    run_cli "$dir" "$dir/result.log" || rc=$?
    if $aliases; then
        [[ $rc == 1 && ! -e "$dir/work/$left.mp3" && ! -e "$dir/work/$right.mp3" ]]
        grep -Fq 'SUMMARY 成功 0件 / スキップ 0件 / 失敗 2件' "$dir/result.log"
        grep -Fq '出力先の競合' "$dir/result.log"
        if grep -q '^START' "$dir/result.log"; then fail 'started conflicting conversion'; fi
    else
        [[ $rc == 0 && -s "$dir/work/$left.mp3" && -s "$dir/work/$right.mp3" ]]
        [[ ! "$dir/work/$left.mp3" -ef "$dir/work/$right.mp3" ]]
    fi
    [[ -z $(find "$dir" -name '.boombox-names.*' -print) ]]
    echo "PASS $location output aliases=$aliases"

    # Resolve the same names again, now with pre-existing outputs but no
    # permission to create a probe in the destination.
    (
        if $aliases; then cp "$work/existing.mp3" "$dir/work/$left.mp3"; fi
        trap 'chmod 755 "$dir/work"' EXIT
        chmod 0555 "$dir/work"
        rc=0
        run_cli "$dir" "$dir/readonly.log" || rc=$?
        if $aliases; then
            [[ $rc == 1 ]] || fail "read-only alias was silently skipped: $location"
            grep -Fq '出力先の競合' "$dir/readonly.log"
            grep -Fxq 'SUMMARY 成功 0件 / スキップ 0件 / 失敗 2件' "$dir/readonly.log"
            cmp "$work/existing.mp3" "$dir/work/$right.mp3"
        else
            [[ $rc == 0 ]] || fail "read-only distinct names rejected: $location"
            grep -Fxq 'SUMMARY 成功 0件 / スキップ 2件 / 失敗 0件' "$dir/readonly.log"
        fi
    )
    echo "PASS $location read-only outputs aliases=$aliases"
}
check_names 'A' 'A' exact
check_names 'U' 'u' case
check_names 'が' $'か\343\202\231' unicode
check_names $'日本 語\n曲' $'日本 語\n曲' newline
grep -Fq '日本 語\n曲.m4a' "$work/newline/result.log"
grep -Fq '日本 語\n曲.flac' "$work/newline/result.log"

mix="$work/mixed-output"
mkdir -p "$mix/work/B.mp3" "$mix/sub"
for name in A B C D E F; do cp "$work/seed/sample.flac" "$mix/$name.flac"; done
cp "$work/seed/sample.m4a" "$mix/A.m4a"
cp "$work/seed/sample.m4a" "$mix/sub/A.m4a"
ln -s nowhere "$mix/work/C.mp3"
ln -s ../D.flac "$mix/work/E.mp3"
printf 'keep' > "$mix/work/F.mp3"
printf 'untouched' > "$mix/work/B.mp3/sentinel"
# A truncated FLAC can yield some valid packets and a successful ffmpeg
# exit status unless decoding errors are made fatal.
ffmpeg -v error -nostdin -f lavfi -i 'sine=frequency=440:duration=2' -c:a flac "$work/seed/long.flac"
head -c 15000 "$work/seed/long.flac" > "$mix/partial.flac"
status=0
run_cli "$mix" "$work/mixed.log" || status=$?
[[ $status == 1 && ! -e "$mix/work/A.mp3" && ! -e "$mix/work/partial.mp3" ]]
[[ -s "$mix/work/D.mp3" && -s "$mix/work/sub/A.mp3" ]]
[[ $(cat "$mix/work/F.mp3") == keep && $(cat "$mix/work/B.mp3/sentinel") == untouched ]]
[[ $(readlink "$mix/work/C.mp3") == nowhere && $(readlink "$mix/work/E.mp3") == ../D.flac ]]
cmp "$work/seed/sample.flac" "$mix/D.flac"
grep -Fxq 'SUMMARY 成功 2件 / スキップ 1件 / 失敗 6件' "$work/mixed.log"
for path in A.m4a A.flac work/A.mp3 work/B.mp3 work/C.mp3 work/E.mp3; do
    grep -Fq "$path" "$work/mixed.log"
done
echo 'PASS all competing tracks rejected, existing and unrelated outputs protected, partial decode refused'
