#!/bin/bash
# Exercise the ordinary CLI on images created by this process. Requires macOS.
set -euo pipefail
fail() { printf 'FAIL %s\n' "$*" >&2; exit 1; }
case "${1:-}" in
    --playlist) [[ $# == 4 ]]; audio=$(cd "$3" && pwd -P); out=$4 ;;
    --collisions|--events) [[ $# == 3 ]]; out=$3 ;;
    *) fail 'usage: --collisions WRITE NEW_EVIDENCE | --playlist WRITE MP3_DIRECTORY NEW_EVIDENCE' ;;
esac
mode=$1
cli=$2
here=$(cd "$(dirname "$0")" && pwd -P)
[[ $cli == /* && -x $cli && $out == /* && ! -e $out && ! -L $out ]]
volume=BB$(/usr/bin/uuidgen | cut -c1-8)
[[ $volume =~ ^BB[A-F0-9]{8}$ ]] || fail 'invalid temporary volume name'
card=/Volumes/$volume
[[ ! -e $card && ! -L $card ]] || fail 'test label already present; refusing to use or detach it'
mkdir "$out"; out=$(cd "$out" && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/scrb2-image.XXXXXXXX"); work=$(cd "$work" && pwd -P)
export COPYFILE_DISABLE=1
export XDG_CONFIG_HOME="$work/settings"
mkdir "$work/input"
input="$work/input"
card_image="$work/card.dmg"; input_image="$work/source.dmg"
field() { /usr/bin/plutil -extract "$2" raw -o - "$1" 2>/dev/null; }
# Match the exact backing path and its entity. Do not trust a label or a reused disk number.
image_entity() {
    local image=$1 mount=$2 i=0 j path where node
    /usr/bin/hdiutil info -plist > "$work/images.plist" || return 1
    while path=$(field "$work/images.plist" "images.$i.image-path"); do
        if [[ $path == "$image" ]]; then
            j=0
            while node=$(field "$work/images.plist" "images.$i.system-entities.$j.dev-entry"); do
                where=$(field "$work/images.plist" "images.$i.system-entities.$j.mount-point") || where=
                if [[ $where == "$mount" ]]; then printf '%s\n' "$node"; return 0; fi
                j=$((j+1))
            done
        fi
        i=$((i+1))
    done
    return 1
}
verify_card() {
    local node
    node=$(image_entity "$card_image" "$card") || return 1
    [[ $node == /dev/disk* && ! -L $card ]] || return 1
    /usr/sbin/diskutil info -plist "$card" > "$work/card.plist" || return 1
    [[ $(field "$work/card.plist" DeviceNode) == "$node" &&
       $(field "$work/card.plist" BusProtocol) == 'Disk Image' &&
       $(field "$work/card.plist" MountPoint) == "$card" &&
       $(field "$work/card.plist" FilesystemType) == exfat &&
       $(field "$work/card.plist" VolumeName) == "$volume" ]]
}
cleanup() {
    local rc=$? pair image mount node
    trap - EXIT
    cd "$out" || exit 1
    for pair in card input swap; do
        if [[ $pair == swap ]];then image="$work/second.dmg";mount=$card;
        elif [[ $pair == card ]]; then image=$card_image; mount=$card; else image=$input_image; mount=$input; fi
        if node=$(image_entity "$image" "$mount"); then /usr/bin/hdiutil detach -quiet "$node" || rc=1; fi
    done
    # Do not recurse through a mount, or remove images still attached elsewhere.
    /usr/bin/hdiutil info -plist > "$work/images.plist" || exit 1
    if /usr/bin/grep -Fq "$work/" "$work/images.plist"; then
        echo "FAIL image still attached; retained $work" >&2; exit 1
    fi
    /bin/rm -rf -- "$work"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
/usr/bin/xcrun swiftc -module-cache-path "$work/modules" "$here/terminal_input.swift" -o "$work/terminal-driver"
/usr/bin/hdiutil create -quiet -size 96m -layout MBRSPUD -fs ExFAT -volname "$volume" "$card_image"
[[ ! -e $card && ! -L $card ]] || fail 'test label appeared before mount'
/usr/bin/hdiutil attach -quiet -nobrowse "$card_image"
verify_card || fail 'new image does not match mount'
cp "$work/card.plist" "$out/card.plist"
sample() { ffmpeg -nostdin -v error -n -f lavfi -i "sine=frequency=$1:duration=0.12" -c:a libmp3lame "$2"; }
sample 300 "$work/old.mp3"
sample 400 "$work/sentinel.mp3"
# Keep the cwd on the verified filesystem for every setup change.
(
    cd "$card"; verify_card
    mkdir -p .TemporaryItems/qa track.mp3
    printf retained > .TemporaryItems/qa/marker
    cp "$work/old.mp3" track.mp3/old.mp3
    cp "$work/sentinel.mp3" old-file.mp3
)
old_intact() {
    verify_card && cmp "$card/old-file.mp3" "$work/sentinel.mp3" &&
        cmp "$card/track.mp3/old.mp3" "$work/old.mp3" && [[ $(cat "$card/.TemporaryItems/qa/marker") == retained ]]
}
run_cli() (
    local dir=$1 label=$2 action=$3 log="$out/$2.log" pid rc=0 i
    local prompt='と入力してください:'
    if [[ $label == en-* ]]; then
        export LC_ALL=en_US.UTF-8
        prompt="To approve erasure, type $volume:"
    fi
    shift 3
    cd "$dir"; verify_card || fail 'card identity changed before starting command'
    mkfifo "$work/in"; exec 3<>"$work/in"; /bin/rm "$work/in"
    : > "$work/terminal"
    "$work/terminal-driver" "$cli" --volume "$volume" "$@" <&3 3>&- > "$work/terminal" 2>&1 &
    pid=$!
    trap 'kill "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :' EXIT
    for ((i=0;i<1200;i++)); do
        if grep -Fq "$prompt" "$work/terminal"; then
            [[ $action != reject ]] || fail 'collision reached confirmation prompt'
            verify_card || fail 'image changed before answering prompt'
            if [[ $action == empty ]]; then printf '\n' >&3
            elif [[ $action == change ]]; then
                # Change only a generated source, leaving the destination untouched.
                cp "$work/old.mp3" "$dir/change.mp3"
                printf '%s\n' "$volume" >&3
            elif [[ $action == exchange ]];then
                hdiutil detach -quiet "$(image_entity "$card_image" "$card")"
                [[ ! -e $card && ! -L $card ]]
                card_image=$swap_image
                hdiutil attach -quiet -nobrowse "$card_image"
                (cd "$card";verify_card;cp "$work/sentinel.mp3" old-file.mp3)
                printf '%s\n' "$volume" >&3
            elif [[ $action == approve || $action == inject || $action == partial ]]; then printf '%s\n' "$volume" >&3; else printf 'CANCEL\n' >&3; fi
            break
        fi
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    (( i < 1200 )) || fail 'timed out waiting for terminal'
    wait "$pid" || rc=$?
    trap - EXIT
    tr -d '\r' < "$work/terminal" > "$log"
    exec 3>&-
    if [[ $action == partial ]]; then
        [[ $rc != 0 ]] || fail "interrupted write succeeded"
    elif [[ $action == change || $action == inject || $action == exchange ]]; then
        [[ $rc != 0 ]] && grep -Fq "$prompt" "$log" && ! grep -q '^START ' "$log" || fail 'changed source not rejected'
    elif [[ $action == reject ]]; then
        [[ $rc == 1 ]] && ! grep -Eq 'と入力してください:|START |COPY ' "$log" || fail "$label: expected refusal before confirmation"
    else
        [[ $rc == 0 ]] && grep -Fq "$prompt" "$log" || fail "$label: CLI failed (exit $rc)"
    fi
)
if [[ $mode == --playlist ]]; then
    names=('001 First.mp3' '002 Second.mp3' '003 Third.mp3')
    for name in "${names[@]}"; do [[ -s $audio/$name ]]; done
    run_cli "$audio" playlist approve
    grep '^COPY ' "$out/playlist.log" > "$out/copy-order.txt"
    : > "$work/expected"
    for name in "${names[@]}"; do printf 'COPY %s/%s\n' "$audio" "$name" >> "$work/expected"; done
    diff -u "$work/expected" "$out/copy-order.txt"
    verify_card
    for name in "${names[@]}"; do cmp "$audio/$name" "$card/$name"; done
    (cd "$card"; shasum -a 256 -- "${names[@]}") > "$out/on-card.sha256"
    [[ ! -e "$card/old-file.mp3" && $(cat "$card/.TemporaryItems/qa/marker") == retained ]]
    grep -Fq 'SUMMARY コピー完了: 3曲' "$out/playlist.log"
    echo 'PASS COPY 001 -> 002 -> 003; three byte comparisons' | tee "$out/result.txt"
    exit 0
fi

/usr/bin/hdiutil create -quiet -size 64m -fs 'Case-sensitive Journaled HFS+' -volname CASEINPUT "$input_image"
/usr/bin/hdiutil attach -quiet -nobrowse -mountpoint "$input" "$input_image"
image_entity "$input_image" "$input" >/dev/null || fail 'case-sensitive source mount mismatch'
cd "$input"
mkdir files dirs mixed valid
sample 460 files/Track.mp3; sample 500 files/track.mp3
[[ ! files/Track.mp3 -ef files/track.mp3 ]] || fail 'source must distinguish case'
# Exercise the other side of the converter's filesystem-dependent test.
# On this case-sensitive image both output names must survive.
(
    mkdir convert && cd convert
    ffmpeg -nostdin -v error -f lavfi -i 'sine=duration=0.1' -c:a alac Track.m4a
    ffmpeg -nostdin -v error -f lavfi -i 'sine=frequency=880:duration=0.1' -c:a flac track.flac
    mkdir WORK ConVerTed
    cp Track.m4a WORK/old.m4a
    cp Track.m4a ConVerTed/current.m4a
    "${cli%/*}/boombox-convert" > "$out/convert.log" 2>&1
    [[ -s converted/Track.mp3 && -s converted/track.mp3 && ! converted/Track.mp3 -ef converted/track.mp3 ]]
    [[ ! -e converted/WORK && ! -e converted/ConVerTed ]]
    cmp Track.m4a WORK/old.m4a; cmp Track.m4a ConVerTed/current.m4a
    echo 'PASS distinct MP3 names on case-sensitive output'
)
mkdir dirs/Album dirs/album; sample 540 dirs/Album/A.mp3; sample 580 dirs/album/B.mp3
mkdir mixed/Song.MP3; sample 620 mixed/Song.MP3/song.mp3; sample 660 mixed/song.mp3
for fixture in files dirs mixed; do
    case $fixture in
        files) left=Track.mp3; right=track.mp3; order=--ascending ;;
        dirs) left=Album; right=album; order=--descending ;;
        mixed) left=Song.MP3; right=song.mp3; order=--ascending ;;
    esac
    run_cli "$input/$fixture" "$fixture" reject "$order"
    for item in "$left" "$right"; do grep -Fq "$input/$fixture/$item" "$out/$fixture.log"; done
    grep -Fq "$card/" "$out/$fixture.log"
    old_intact || fail "old card changed in $fixture"
done
# On exFAT this spelling names the retained directory. Source filtering
# normally drops it; also verify the independent destination-identity guard.
impl=$(/bin/realpath "$cli")
if [[ -f ${impl%/bin/*}/libexec/boombox-writesd ]]; then impl=${impl%/bin/*}/libexec/boombox-writesd; fi
[[ "$card/.tEmPoRaRyItEmS" -ef "$card/.TemporaryItems" ]]
if /bin/bash -c '
    source "$1"
    plan_operations=(d:0 d:1)
    plan_dirs=("$2" "$2/.tEmPoRaRyItEmS")
    check_retained_targets "$2" "$3"
' test "$impl" "$card" "$input" > "$out/retained-alias.log" 2>&1; then
    fail 'retained directory alias was accepted'
fi
grep -Fq "$input/.tEmPoRaRyItEmS" "$out/retained-alias.log"
grep -Fq "$card/.TemporaryItems" "$out/retained-alias.log"
old_intact || fail 'alias check changed card'
# A legal 255-character source name becomes too long after the shuffle prefix.
mkdir long-name
printf -v long_name '%0251d.mp3' 0
sample 700 "long-name/$long_name"
run_cli "$input/long-name" long-name-shuffle reject --shuffle
grep -Fq 'コピー先に作成できない名前です' "$out/long-name-shuffle.log"
grep -Fq "$input/long-name/$long_name" "$out/long-name-shuffle.log"
old_intact || fail 'long shuffled name changed card before confirmation'

mkdir -p valid/A valid/B valid/.tEmPoRaRyItEmS/qa
sample 740 valid/track.mp3
sample 780 valid/A/song.mp3; sample 820 valid/B/song.mp3
sample 860 valid/.tEmPoRaRyItEmS/qa/leak.mp3
verify_card
printf note > "$card/note.txt"
run_cli "$input/valid" nonmusic reject
grep -Fq 'media.other' "$out/nonmusic.log"
old_intact && [[ $(cat "$card/note.txt") == note ]] || fail 'nonmusic data changed'
verify_card && unlink "$card/note.txt"
if [[ $mode == --events ]]; then
    run_cli "$input/valid" cancel-empty empty
    old_intact || fail 'empty confirmation'
    if (cd valid; "$cli" --volume "$volume" </dev/null) > "$out/non-tty" 2>&1; then fail 'non-TTY write'; fi
    old_intact || fail 'non-tty'
    run_cli "$input/valid" en-cancel empty
    old_intact || fail 'English cancel'
    run_cli "$input/valid" en-wrong wrong
    old_intact || fail 'English wrong name'
    if (cd valid; "$cli" --language en --volume "$volume" </dev/null) > "$out/en-non-tty" 2>&1; then fail 'English non-TTY write'; fi
    old_intact || fail 'English non-tty'
    echo 'PASS English volume identity, wrong label, cancel and non-TTY'
fi
mkdir empty change
cp "$work/sentinel.mp3" change/change.mp3
if [[ $mode == --events ]]; then
    run_cli "$input/change" en-change change
    old_intact || fail 'English changed input'
    cp "$work/sentinel.mp3" change/change.mp3
fi
run_cli "$input/change" changed-source change
run_cli "$input/empty" empty reject
grep -Fq '対象が0件のため削除しません' "$out/empty.log"
if grep -Eq '既存ファイルを検査|消去範囲|元に戻りません|（行 ' "$out/empty.log"; then fail 'empty plan entered card scan'; fi
old_intact || fail 'source change or empty input damaged previous contents'
echo 'PASS empty plan, no scan or prompt, previous contents intact'
# Inject a deterministic change inside the second input read. The harness
# sources the installed implementation, uses its ordinary TTY prompt and
# checks the backing image before touching any synthetic media contents.
real_cli=$cli
cli="$work/race"
{
    echo '#!/bin/bash'
    printf 'source %q\n' "$impl"
    declare -p work card card_image volume
    declare -f field image_entity verify_card
    cat <<'DRIVER'
reads=0
# Change only the generated input, during the real post-approval card scan.
change_source_during_scan() {
    if [[ ${phase:-} == verify && $1 == fingerprint && $2 == "$card/old-file.mp3" ]]; then
        local file="$work/input/$RACE/one.mp3"
        case "$RACE" in
            source-replace)
                cp "$file" "$work/input/replacement.mp3" &&
                    mv "$work/input/replacement.mp3" "$file" || return 1 ;;
            source-move) mv "$file" "$work/input/moved.mp3" || return 1 ;;
            *) return 1 ;;
        esac
        echo "injected-$RACE" >&2
    fi
    "$real_io" "$@"
}
read_source() {
    /bin/cat "$1" >/dev/null || return 1
    reads=$((reads+1))
    (( reads == 2 )) || return 0
    if [[ $RACE == source-* ]]; then
        real_io=$io; io=change_source_during_scan
        return 0
    fi
    (
        cd "$card" && verify_card || exit 1
        case "$RACE" in
            root) printf new > note.txt ;;
            child) printf new > track.mp3/note.txt ;;
            replace) cp "$work/old.mp3" replacement && mv replacement old-file.mp3 ;;
            full) : ;;
            *) exit 1 ;;
        esac
        echo "injected-$RACE" >&2
    )
}
if [[ $RACE == full ]];then
    available_bytes() { if ((reads >= 2));then echo 0;else echo 10000000;fi; }
fi
main "$@" 3>&1 >&2
DRIVER
} > "$cli"
chmod 700 "$cli"
mkdir race
cp "$work/old.mp3" race/one.mp3
for RACE in root child replace full;do
    export RACE
    run_cli "$input/race" "late-$RACE" inject
    grep -Fq "injected-$RACE" "$out/late-$RACE.log"
    ! grep -Eq '^(START|REMOVED|COPY) ' "$out/late-$RACE.log" || fail 'unexpected erase or copy'
    verify_card && [[ ! -e $card/one.mp3 ]] || fail 'copy began'
    (
        cd "$card";verify_card
        case "$RACE" in
            root|child)
                f=note.txt; if [[ $RACE == child ]];then f=track.mp3/note.txt;fi
                old_intact && [[ $(cat "$f") == new ]] || fail 'old or new data lost'
                unlink "$f" ;;
            replace)
                cmp old-file.mp3 "$work/old.mp3"
                cmp track.mp3/old.mp3 "$work/old.mp3"
                cp "$work/sentinel.mp3" old-file.mp3 ;;
            full) grep -Fq '[media.capacity]' "$out/late-full.log" ;;
        esac
    )
    old_intact || fail 'late validation modified the card'
done
for RACE in source-replace source-move; do
    export RACE
    mkdir "$RACE"
    cp "$work/old.mp3" "$RACE/one.mp3"
    run_cli "$input/$RACE" "late-$RACE" inject
    log="$out/late-$RACE.log"
    grep -Fq "injected-$RACE" "$log"
    grep -Fq "$input/$RACE/one.mp3" "$log"
    ! grep -Eq '^(START|REMOVED|COPY) ' "$log" || fail 'source changed but erasure began'
    old_intact && [[ ! -e $card/one.mp3 ]] || fail 'late source change damaged the card'
done
echo 'PASS source replacement and removal during exFAT verification preserve all old contents'
unset RACE
cli=$real_cli
echo 'PASS post-approval root and nested additions, same-name substitution and capacity loss'

# Exchange only our own images. The second disk has the exact same label.
swap_image="$work/second.dmg"
hdiutil create -quiet -size 96m -layout MBRSPUD -fs ExFAT -volname "$volume" "$swap_image"
run_cli "$input/race" exchange exchange
grep -Fq 'media.changed' "$out/exchange.log"
(
    card_image=$swap_image
    verify_card
    cmp "$card/old-file.mp3" "$work/sentinel.mp3"
    [[ ! -e $card/one.mp3 ]]
    hdiutil detach -quiet "$(image_entity "$card_image" "$card")"
)
[[ ! -e $card && ! -L $card ]]
hdiutil attach -quiet -nobrowse "$card_image"
old_intact || fail 'exchange changed original'
echo 'PASS same-label image exchange before confirmation'
run_cli "$input/valid" shuffle-cancel cancel --shuffle
grep -Fq ABORT "$out/shuffle-cancel.log"
if grep -Eq '^(START|COPY) ' "$out/shuffle-cancel.log"; then fail 'shuffle cancellation started a destructive operation'; fi
old_intact || fail 'shuffle cancellation changed card'
run_cli "$input/valid" cancel cancel
grep -Fq ABORT "$out/cancel.log"; old_intact || fail 'cancel changed card'
run_cli "$input/valid" replace approve; verify_card
for rel in track.mp3 A/song.mp3 B/song.mp3; do cmp "valid/$rel" "$card/$rel"; done
[[ ! -e "$card/old-file.mp3" && $(cat "$card/.TemporaryItems/qa/marker") == retained && ! -e "$card/.TemporaryItems/qa/leak.mp3" ]]
grep -Fq 'SUMMARY コピー完了: 3曲' "$out/replace.log"

# The same basenames in separate albums must coexist in one shuffled SD root.
shuffle_inputs=("$input/valid/track.mp3" "$input/valid/A/song.mp3" "$input/valid/B/song.mp3")
shasum -a 256 -- "${shuffle_inputs[@]}" > "$out/shuffle-sources.sha256"
run_cli "$input/valid" shuffle approve --shuffle; verify_card
grep '^COPY ' "$out/shuffle.log" > "$out/shuffle-copy-order.txt"
seen=(0 0 0)
shuffle_targets=()
copied=0
while IFS= read -r line; do
    source=${line#COPY }
    index=-1
    for i in 0 1 2; do
        if [[ $source == "${shuffle_inputs[i]}" ]]; then index=$i; break; fi
    done
    (( index >= 0 )) || fail 'shuffle copied an unexpected input'
    [[ ${seen[index]} == 0 ]] || fail 'shuffle repeated an input'
    seen[index]=1
    copied=$((copied+1))
    printf -v prefix '%03d' "$copied"
    target="$prefix ${source##*/}"
    [[ -f "$card/$target" && ! -L "$card/$target" ]] || fail 'shuffled output is not a regular root file'
    cmp "$source" "$card/$target"
    shuffle_targets[$((copied-1))]=$target
done < "$out/shuffle-copy-order.txt"
[[ $copied == 3 && ${seen[*]} == '1 1 1' ]] || fail 'shuffle omitted an input'
(
    shopt -s nullglob
    files=("$card"/*.[mM][pP]3)
    [[ ${#files[@]} == 3 ]] || fail 'unexpected number of root MP3s after shuffle'
)
[[ ! -e "$card/A" && ! -e "$card/B" && ! -e "$card/track.mp3" &&
   $(cat "$card/.TemporaryItems/qa/marker") == retained && ! -e "$card/.TemporaryItems/qa/leak.mp3" ]]
shasum -a 256 -c "$out/shuffle-sources.sha256" > "$out/shuffle-source-check.log"
(cd "$card"; shasum -a 256 -- "${shuffle_targets[@]}") > "$out/shuffle-on-card.sha256"
grep -Fq 'SUMMARY コピー完了: 3曲' "$out/shuffle.log"
# Profile binding, transfer and stale UUID. All media checks use the image above.
mkdir -p library/A library/B
cp valid/track.mp3 library/B/one.mp3
ffmpeg -nostdin -v error -f lavfi -i 'sine=duration=0.25' -c:a aac library/A/two.m4a
ffmpeg -nostdin -v error -f lavfi -i 'sine=duration=0.25' -c:a alac library/three.m4a
ffmpeg -nostdin -v error -f lavfi -i 'sine=duration=0.25' -c:a flac library/A/four.flac
verify_card
cfg="${cli%/*}/boombox-config"
cat > "$work/transfer" <<JSON
{"schema_version":1,"default_profile":"","profiles":{"Mix":{"format":"flac","volume":"$volume","passthrough":["aac","mp3"],"order":"shuffle","layout":"flat"}}}
JSON
"$cfg" --import "$work/transfer"
run_cli "$input/library" unregistered reject --profile Mix
grep -q media.changed "$out/unregistered.log"
verify_card
printf 'REGISTER\n' | "$cfg" --register Mix
if [[ $mode == --events ]]; then
    "$cfg" --events --check-medium --profile Mix > "$out/matched.jsonl"
    echo 0 > "$out/matched.rc"
    jq -se '.[1].data.medium_status=="matched"' "$out/matched.jsonl"
fi
plan() { verify_card && (cd "$input/library" && "$cli" --volume "$volume" --dry-run "$@") > "$out/$1.log" 2>&1; }
mkdir capped
ffmpeg -nostdin -v error -f lavfi -i anoisesrc=d=4:r=48000:a=0.1:seed=42 -ac 2 capped/f.flac
ffmpeg -nostdin -v error -i capped/f.flac -c:a aac -b:a 256k capped/a.m4a
printf '{"schema_version":1,"default_profile":"","profiles":{"Capped":{"format":"mp3","bitrate":192,"max_bitrate":192,"volume":"%s"}}}\n' "$volume" > "$work/capped.json"
"$cfg" --import "$work/capped.json"
verify_card
printf 'REGISTER\n' | "$cfg" --register Capped
(cd capped; "${real_cli%/*}/boombox-convert" --profile Capped
 cd converted; [[ -s f.mp3 && -s a.mp3 ]]
 "$real_cli" --volume "$volume" --dry-run --profile Capped > "$out/same-profile.log" 2>&1
 [[ $(grep -c '^PLAN ' "$out/same-profile.log") == 2 ]]
 cp ../a.m4a extra.m4a
 "$real_cli" --volume "$volume" --dry-run --profile Capped > "$out/extra.log" 2>&1
 grep -Eq 'EXCLUDE .*audio.bitrate.*extra.m4a' "$out/extra.log"
 [[ $(grep -c '^PLAN ' "$out/extra.log") == 2 ]])
echo 'PASS measured rates on converted files and exclusions on the same registered profile'
plan --aac; plan --alac; plan --flac
for format in aac alac flac; do [[ $(grep -c '^PLAN ' "$out/--$format.log") == 1 ]]; done
grep -q '^PLAN .*two.m4a' "$out/--aac.log"
grep -q '^PLAN .*three.m4a' "$out/--alac.log"
grep -q '^PLAN .*four.flac' "$out/--flac.log"
run_cli "$input/library" mixture approve --profile Mix --ascending
verify_card
grep -Fq '既存ファイルを検査します' "$out/mixture.log"
grep -Fxq 'INFO MP3 1 / AAC 1 / FLAC 1 / ALAC 0 / 除外 1' "$out/mixture.log"
grep '^PLAN ' "$out/mixture.log" | sed 's/^PLAN /COPY /;s/ → .*//' > "$work/expected-mix"
grep '^COPY ' "$out/mixture.log" > "$work/actual-mix"
[[ $(wc -l < "$work/actual-mix") -eq 3 ]]
diff -u "$work/expected-mix" "$work/actual-mix"
for item in A/two.m4a A/four.flac B/one.mp3; do cmp "$input/library/$item" "$card/$item"; done
[[ ! -e "$card/three.m4a" ]]
plan --profile Mix
# The preview is human-readable. Verify the resolved layout and every actual target.
"$cfg" --events --resolve --for writesd --profile Mix | jq -se 'any(.. | objects; .layout?=="flat")' >/dev/null
grep -Fq 'INFO 配置: SDカード直下' "$out/--profile.log"
[[ $(grep -c '^PLAN ' "$out/--profile.log") == 3 ]]
for n in 001 002 003; do
    grep -F " → $card/$n " "$out/--profile.log" | grep -Eq '/[0-9]{3} [^/]+$'
done
file=$("$cfg" --path)
jq '.profiles.Mix.volume_uuid="00000000-0000-0000-0000-000000000001"' "$file" > "$work/stale"
cp "$work/stale" "$file"
if [[ $mode == --events ]]; then
    "$cfg" --events --check-medium --profile Mix > "$out/mismatch.jsonl"
    echo 0 > "$out/mismatch.rc"
    jq -se '.[1].data.medium_status=="mismatch"' "$out/mismatch.jsonl"
fi
run_cli "$input/library" stale reject --profile Mix
grep -q media.changed "$out/stale.log"
if [[ $mode == --events ]]; then
    source "$here/event_image_cases.sh"
    check_small_plans
fi
mkdir -p many/A many/B
for ((i=1;i<200;i++)); do cp "$work/old.mp3" "many/A/$i.mp3"; done
verify_card
(cd many; "$cli" --volume "$volume" --dry-run --shuffle) > "$out/199.log" 2>&1
[[ $(grep -c '^PLAN ' "$out/199.log") == 199 ]]
cp "$work/sentinel.mp3" many/B/1.mp3
run_cli "$input/many" two-hundred approve --shuffle
verify_card
[[ $(grep -c '^COPY ' "$out/two-hundred.log") == 200 ]]
i=0
while IFS= read -r path; do
    i=$((i+1))
    printf -v n '%03d' "$i"
    cmp "$path" "$card/$n ${path##*/}"
done < <(sed -n 's/^COPY //p' "$out/two-hundred.log")
[[ $i == 200 ]]
echo 'PASS mixed card, explicit order, profile registration, stale UUID, empty input, changes and 199/200 tracks'
if [[ $mode == --events ]]; then check_large_plans; fi
cd "$out"
echo 'PASS three pre-prompt collisions; cancellation; replacement; flat global shuffle with duplicate basenames; retained directory' | tee result.txt
