#!/bin/bash
# Real packaged commands, synthetic catalog and ALAC fixtures. No Music, capture or SD.
set -euo pipefail
# Exercise the English CLI under a Japanese locale with Unicode fixture names.
unset LC_ALL
export LC_MESSAGES=ja_JP.UTF-8
bin=$(cd "${BOOMBOX_TEST_PACKAGE:?}/bin" && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/playlist-output.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
work=$(cd "$work" && pwd -P)
evidence=
if [[ $# == 2 && $1 == --evidence ]]; then
    evidence=$2
    [[ $evidence == /* && ! -e $evidence && ! -L $evidence ]] || exit 1
elif [[ $# != 0 ]]; then exit 2; fi
cd "$work"
export XDG_CONFIG_HOME="$work/config"
mkdir fixture
fixture=$work/fixture
id=00000000000000B1
list=playlist-$id.m3u8
state=.playlist-$id.json
for f in A B C; do
    case $f in
        A) hz=440; title='春 #1 & 100% +' ;;
        B) hz=550; title='夏 の 音' ;;
        C) hz=660; title='秋 (夜)' ;;
    esac
    ffmpeg -nostdin -v error -f lavfi -i "sine=frequency=$hz:sample_rate=44100:duration=2" \
        -ac 2 -c:a alac -metadata title="$title" -metadata artist="Artist $f" "$fixture/$f.m4a"
done
ffmpeg -nostdin -v error -i "$fixture/A.m4a" "$fixture/A.wav"
jq -n --arg id "$id" '
    {id:"A",title:"春 #1 & 100% +",file:"A.m4a",seconds:2} as $a |
    {id:"B",title:"夏 の 音",file:"B.m4a",seconds:2,protected:true} as $b |
    {id:"C",title:"秋 (夜)",file:"C.m4a",seconds:2} as $c |
    {kind:"playlist",name:"季節",id:$id,tracks:[$a,$b,$c]} as $base |
    [$base,
     ($base+{kind:"album",id:"A0",name:"単独盤",tracks:[$a+{track:1}]}),
     ($base+{id:"B2",name:"繰返",tracks:[$a, $a+{id:"W",title:("長"*85),file:"A.wav"}, $a]}),
     ($base+{id:"B3",name:"部分",tracks:[$b,$b+{id:"D",title:"冬",file:"D.m4a"}]}),
     ($base+{id:"B4",name:"録音のみ",tracks:[$b]}),
     ($base+{id:"B5",name:"別",tracks:[$a,$b,$c]}),
     ($base+{id:"00000000000000B6",name:"再登場",tracks:[$a,$b,$a]})]' > fixture/catalog.json
cp fixture/catalog.json original
one='./001 春 #1 & 100% +.m4a'
two='./002 夏 の 音.m4a'
three='./003 秋 (夜).m4a'
call() { local cmd=$1; shift; "$bin/boombox-$cmd" --self-test-catalog "$fixture" "$@" </dev/null; }
normal() { local cmd=$1 folder=$2; shift 2; call "$cmd" --output "$folder" "$@" --playlist-id "$id"; }
same_audio() {
    local a b
    a=$(ffmpeg -nostdin -v error -i "$1" -map 0:a:0 -c copy -f hash -hash sha256 -)
    b=$(ffmpeg -nostdin -v error -i "$2" -map 0:a:0 -c copy -f hash -hash sha256 -)
    [[ $a == SHA256=* && "$a" == "$b" ]]
}
check() {
    local path=$1 file dir statefile
    shift
    dir=${path%/*}
    statefile="$dir/.${path##*/}"
    statefile="${statefile%.m3u8}.json"
    [[ ! -e $path && -f $statefile ]]
    jq -r '.completed|to_entries|sort_by(.key)[]|.value|[.sha256,.filename]|@tsv' "$statefile" > receipts
    : > verified
    while IFS=$'\t' read -r hash file; do
        if [[ -s "$dir/$file" ]]; then
            [[ $(shasum -a 256 <"$dir/$file") == "$hash  -" ]]
            printf './%s\n' "$file" >> verified
        fi
    done <receipts
    : > expected
    for file in "$@"; do echo "$file" >> expected; done
    cmp expected verified
}
fail() {
    local rc=0
    "$@" > rejected.out 2> rejected.err || rc=$?
    if [[ $rc != 1 ]]; then cat rejected.err >&2; echo "Expected failure: $*" >&2; exit 1; fi
}
state_fail() { fail "$@"; grep -Eq 'ERROR .*[Pp]laylist|ERROR .*regular file' rejected.err; }
pass() { echo "PASS $*"; }

for kind in export record; do
    normal "$kind" missing --dry-run 2> plan.log
    grep -Fq "Planned compilation " plan.log
    grep -Fq "季節" plan.log
    [[ ! -e missing ]]
done
call export --output album --album "単独盤"
[[ -f "album/001 春 #1 & 100% +.m4a" && -z $(find album -name '*.m3u8') ]]
mkdir flat
(cd flat; call export --playlist "季節")
check "flat/$list" "$one" "$three"
normal record flat
check "flat/$list" "$one" "$two" "$three"
normal record groups --collection-folder --from 2 --limit 1
check "groups/季節/$list" "$two"
call export --output groups --collection-folder --playlist "季節"
diff <(jq -S . "flat/$state") <(jq -S . "groups/季節/$state")
mkdir moved
mv flat "moved/新しい 場所"
(
    cd "moved/新しい 場所"
    i=0
    for line in "$one" "$two" "$three"; do
        i=$((i+1))
        sources=(A B C)
        same_audio "$line" "$fixture/${sources[$((i-1))]}.m4a"
    done
    [[ $i == 3 ]]
)
# Keep mobile acceptance kits free of state, local paths and diagnostics.
call record --output repeat-mobile --playlist "再登場"
call export --output repeat-mobile --playlist "再登場"
again='./003 春 #1 & 100% +.m4a'
check repeat-mobile/playlist-00000000000000B6.m3u8 "$one" "$two" "$again"
same_audio repeat-mobile/"$one" "$fixture/A.m4a"
same_audio repeat-mobile/"$two" "$fixture/B.m4a"
same_audio repeat-mobile/"$again" "$fixture/A.m4a"
mobile_tags() {
    local path=$1 album=$2 position=$3 title=$4 artist=$5
    ffprobe -v error -show_entries format_tags -of json "$path" |
        jq -e --arg album "$album" --arg n "$position/3" --arg title "$title" --arg artist "$artist" '
            .format.tags | .album==$album and .album_artist=="Various Artists" and .compilation=="1" and
            .disc=="1/1" and .track==$n and .title==$title and .artist==$artist' >/dev/null
}
mobile_tags "moved/新しい 場所/$one" 季節 1 '春 #1 & 100% +' 'Artist A'
mobile_tags "moved/新しい 場所/$two" 季節 2 '夏 の 音' 'Artist B'
mobile_tags "moved/新しい 場所/$three" 季節 3 '秋 (夜)' 'Artist C'
mobile_tags "repeat-mobile/$one" 再登場 1 '春 #1 & 100% +' 'Artist A'
mobile_tags "repeat-mobile/$two" 再登場 2 '夏 の 音' 'Artist B'
mobile_tags "repeat-mobile/$again" 再登場 3 '春 #1 & 100% +' 'Artist A'
if [[ -n $evidence ]]; then
    mkdir "$evidence"
    mkdir "$evidence/季節" "$evidence/再登場"
    cp "moved/新しい 場所/"*.m4a "$evidence/季節/"
    cp repeat-mobile/*.m4a "$evidence/再登場/"
    for album in 季節 再登場; do
        files=("$evidence/$album/"*.m4a)
        [[ ${#files[@]} == 3 ]]
    done
    pass 'mobile evidence contains two sets of three verified tracks'
fi
call export --output repeated --playlist "繰返"
long=$(jq -nr '"長"*60')
check repeated/playlist-B2.m3u8 "$one" "./002 $long.wav" './003 春 #1 & 100% +.m4a'
same_audio "$fixture/A.wav" "repeated/002 $long.wav"
pass 'default creation, both orders, original extensions, grouped, Unicode, symbols, repeated occurrences and relocated paths'

# Unicode line and paragraph separators must be escaped in the audio name
# before the same filename is validated and written into a one-line entry.
jq '.[0].tracks[0].title="X\u2028Y\u2029Z"' original > fixture/catalog.json
normal export separators
check "separators/$list" './001 X_Y_Z.m4a' "$three"
same_audio "separators/001 X_Y_Z.m4a" fixture/A.m4a

# A stale duration can let FFmpeg produce just a WAV header, with exit 0.
# It must never become a completed song or displace a valid later copy.
jq '.[0].tracks[0] += {file:"A.wav",seconds:4,start:3}' original > fixture/catalog.json
fail normal export empty-trim
grep -q '^001 FAILED ' rejected.err
grep -q '^SUMMARY SAVED 1 / VERIFIED 0 / EXCLUDED 1 / FAILED 1 / PENDING 0' rejected.err
[[ ! -e 'empty-trim/001 春 #1 & 100% +.wav' ]]
check "empty-trim/$list" "$three"
same_audio "empty-trim/$three" fixture/C.m4a
cp original fixture/catalog.json
pass 'Unicode-safe entries and empty trimmed audio rejection'

mkdir none
call export --output none --playlist "録音のみ" 2>none.log
[[ ! -e none/playlist-B4.m3u8 ]]
grep -q 'Playlist .*pending 1 EXCLUDED DRM protected × 1' none.log
mkdir collisions
cp fixture/C.m4a "collisions/$one"
cp fixture/A.m4a "collisions/$three"
fail normal export collisions
[[ ! -e collisions/$list ]]
grep -q 'Playlist .*pending 3 EXCLUDED DRM protected × 1, FAILED Destination already exists × 2' rejected.err
normal record absent --from 3
[[ ! -e absent ]]
# A misplaced --dry-run must never be consumed as a device or output path.
reject_record_options() {
    local rc=0
    call record "$@" >invalid.out 2>invalid.err || rc=$?
    [[ $rc == 2 && ! -s invalid.out && ! -e ./--dry-run ]] || exit 1
    grep -q 'ERROR' invalid.err
    [[ -z $(grep -E 'TEST Play|SUMMARY SAVED' invalid.err) ]] || exit 1
}
for flags in '--test --limit 2' '--limit 2 --test' '--test --seconds 3' '--seconds 3 --test' \
             '--limit 2 --limit 1' '--seconds 3 --seconds 4' '--from 2 --from 1'; do
    reject_record_options --dry-run $flags --playlist-id B3
    reject_record_options $flags --playlist-id B3
done
reject_record_options --output --dry-run --playlist-id B3
reject_record_options --device --dry-run --playlist-id B3
reject_record_options --playlist 部分 --dry-run
reject_record_options --output out --output out2 --playlist-id B3
reject_record_options --resume missing --from 1
reject_record_options --resume missing --test
for flags in '--test' '--limit 1 --test --seconds 10' '--seconds 10 --test --limit 1'; do
    call record --dry-run $flags --playlist-id B3 >test-plan
    [[ $(grep -c ' PENDING ' test-plan) == 1 ]] || exit 1
    grep -q '^001 PENDING ' test-plan
done
call record --dry-run --from 2 --test --playlist-id B3 >test-plan
[[ $(grep -c ' PENDING ' test-plan) == 1 ]] || exit 1
grep -q '^002 PENDING ' test-plan
for flags in '--seconds 3 --limit 2' '--limit 2 --seconds 3'; do
    call record --dry-run $flags --playlist-id B3 >test-plan
    [[ $(grep -c ' PENDING ' test-plan) == 2 ]] || exit 1
done
pass 'record preview shape, conflicting options in both orders, misplaced --dry-run, resume restrictions'
for flag in --test '--seconds 1'; do
    normal record samples $flag
    [[ ! -e samples/$list && ! -e samples/$state ]] || exit 1
done
normal export clean
cp "clean/$state" clean-state
[[ ! -e clean/$list ]]
normal record clean --test
journal=$(echo clean/record-session-*.json)
jq -e '.version==3' "$journal" >/dev/null
cp "$journal" current.json
for version in 1 2; do
    jq --argjson version "$version" '.version=$version' current.json > unsupported.json
    cp unsupported.json "$journal"
    before=$(find clean -type f -exec shasum -a 256 {} + | sort)
    fail call record --resume "$journal"
    cmp unsupported.json "$journal"
    [[ $(find clean -type f -exec shasum -a 256 {} + | sort) == "$before" ]]
done
cp current.json "$journal"
pass 'unsupported recording sessions leave files and journals untouched'
normal record clean --dry-run
normal export clean --dry-run
cmp clean-state "clean/$state"
[[ ! -e clean/$list ]]
call record --resume clean/record-session-*.json
check "clean/$list" "$one" "$two" "$three"
[[ ! -e clean/$list ]]
call record --resume clean/record-session-*.json
check "clean/$list" "$one" "$two" "$three"
rm "clean/$three"
: > "clean/$one"
normal record clean --from 3
check "clean/$list" "$two"
rm "clean/$two"
normal record clean --from 3 2>missing.log
check "clean/$list"
grep -q 'pending 3' missing.log
pass 'initial zero, preview and sample isolation, resume after sample, completed resume, missing and empty files, last reference removed'

# Only the first copy fails; unrelated existing audio must not enter the list.
mkdir partial
cp fixture/C.m4a "partial/$one"
cp fixture/C.m4a "partial/$two"
fail normal export partial
check "partial/$list" "$three"
cmp "partial/$one" fixture/C.m4a
fail call record --output interrupted --playlist "部分"
check interrupted/playlist-B3.m3u8 './001 夏 の 音.m4a'
cp fixture/B.m4a fixture/D.m4a
call record --resume interrupted/record-session-*.json
check interrupted/playlist-B3.m3u8 './001 夏 の 音.m4a' './002 冬.m4a'
jq '.[3].tracks[0].start=0.5' original > fixture/catalog.json
fail call record --resume interrupted/record-session-*.json
grep -q 'Check order, bounds and files' rejected.err
check interrupted/playlist-B3.m3u8 './001 夏 の 音.m4a' './002 冬.m4a'
cp original fixture/catalog.json
pass 'partial copy failure, unrelated files, interrupted recording session and later resume'

# Neither missing nor nonnumeric stop means zero. Do not clamp an invalid
# interval to the full duration, even when the plan is to play to the end.
for reply in '{"start":0,"seconds":2}' '{"start":0,"stop":"0","seconds":2}' \
    '{"start":0,"stop":2.01,"seconds":2}' '{"start":-0.001,"stop":0,"seconds":2}'; do
    printf '%s\n' "$reply" > fixture/playback-001.json
    fail call record --output no-stop --playlist "録音のみ"
    grep -Eq 'playback bounds|playback range' rejected.err
    [[ -z $(grep 'TEST Play' rejected.err) && ! -e no-stop/playlist-B4.m3u8 && ! -e 'no-stop/001 夏 の 音.m4a' ]]
done

# Keep the catalog fixed while changing only the Apple Event replies seen by
# MusicControl.start. The first song must survive every refusal of the second.
jq '.[3].tracks[1] += {start:0.25,stop:1.75}' original > fixture/catalog.json
printf '%s\n' '{"start":0,"stop":2,"seconds":2}' > fixture/playback-001.json
first='001 夏 の 音.m4a'
second='002 冬.m4a'
range_list=ranges/playlist-B3.m3u8
range_state=ranges/.playlist-B3.json
for reply in \
    '{"start":0.5,"stop":1.75,"seconds":2}' \
    '{"start":0.25,"stop":1.749,"seconds":2}' \
    '{"start":0.5,"stop":2,"seconds":2}' \
    '{"start":0.25,"stop":1.75,"seconds":3}' \
    '{"start":0.25,"seconds":2}'; do
    printf '%s\n' "$reply" > fixture/playback-002.json
    if [[ ! -e $range_state ]]; then
        fail call record --output ranges --playlist "部分"
        journals=(ranges/record-session-*.json)
        [[ ${#journals[@]} == 1 && -f ${journals[0]} ]]
        journal=${journals[0]}
        [[ $(grep 'TEST Play' rejected.err) == 'TEST Play 001' ]]
        cp "$range_state" first-state
    else
        fail call record --resume "$journal"
        [[ -z $(grep 'TEST Play' rejected.err) ]]
    fi
    if [[ $reply == *stop* ]]; then grep -q 'playback bounds' rejected.err; else grep -q 'Cannot read playback range' rejected.err; fi
    for msg in planned actual; do grep -q "$msg" rejected.err; done
    jq -e '.pending==null and (.finished|keys)==["001"]' "$journal" >/dev/null
    jq -e '(.completed|keys)==["001"]' "$range_state" >/dev/null
    cmp first-state "$range_state"
    check "$range_list" "./$first"
    same_audio fixture/B.m4a "ranges/$first"
    [[ ! -e ranges/$second ]]
done
pass 'before Play: reject start, stop, equal-length shift, total and missing property, preserving partial success'

# 0 and track end are interchangeable. Sub-millisecond noise is not a change.
cp "$journal" first-session

jq '.[3].tracks[0].stop=2' fixture/catalog.json > equivalent
mv equivalent fixture/catalog.json
printf '%s\n' '{"start":0.25001,"stop":1.74999,"seconds":2}' > fixture/playback-002.json
call record --resume "$journal" 2> resumed.log
[[ $(grep 'TEST Play' resumed.log) == 'TEST Play 002' ]]
check "$range_list" "./$first" "./$second"
same_audio fixture/D.m4a "ranges/$second"
jq -e '.finished["002"].verifiedRange=={start:0.25,end:1.75,total:2}' "$journal" >/dev/null
cp "$journal" finished-session
jq --argjson inode "$(stat -f %i "ranges/$second")" --slurpfile done finished-session \
    '.pending={number:"002",file:$done[0].finished["002"],inode:$inode}' first-session > pending-session

# Interrupt on either side of the exclusive rename. Resume must refuse to
# publish a recording with an unsigned range or a shifted interval.
stage="ranges/.boombox-record-$(jq -r .sidecars.id "$journal")"
for phase in finished pending renamed; do
    if [[ $phase == pending ]]; then
        mkdir -p "$stage"
        mv "ranges/$second" "$stage/"

        mv first-state "$range_state"
    fi
    if [[ $phase == finished ]]; then source=finished-session; field='.finished["002"]'
    else source=pending-session; field='.pending.file'; fi

    cp "$range_state" previous-state
    for change in 'del(.verifiedRange)' '.verifiedRange.start=0.5 | .verifiedRange.end=2'; do
        jq "$field |= ($change)" "$source" > "$journal"
        fail call record --dry-run --resume "$journal"
        grep -Eq 'playback bounds|playback range' rejected.err
        fail call record --resume "$journal"
        grep -Eq 'playback bounds|playback range' rejected.err
        [[ -z $(grep 'TEST Play' rejected.err) ]]

        cmp previous-state "$range_state"
        if [[ $phase == pending ]]; then
            [[ ! -e ranges/$second ]]
            same_audio fixture/D.m4a "$stage/$second"
        else same_audio fixture/D.m4a "ranges/$second"; fi
    done
    cp "$source" "$journal"
    call record --resume "$journal" 2> recovered.log
    [[ -z $(grep 'TEST Play' recovered.log) ]]
    jq -e '.pending==null and (.finished|keys)==["001","002"]' "$journal" >/dev/null
    check "$range_list" "./$first" "./$second"
    same_audio fixture/D.m4a "ranges/$second"
done
rm fixture/playback-00{1,2}.json
cp original fixture/catalog.json
pass 'normalized bounds, finished and both pending rename windows require verified ranges without replay'

# Stop a real export between the first publication and the last trim. Only
# FFmpeg is replaced, so the app's own signal handling and journal are exercised.
mkdir timer
cat > timer/ffmpeg <<'SH'
#!/bin/bash
trap 'exit 1' TERM INT
: > "$TIMER_STARTED"
for ((i=0; i<150; i++)); do /bin/sleep 0.1; done
exit 1
SH
chmod +x timer/ffmpeg
jq '.[0].tracks[2].start=0.25' original > fixture/catalog.json
TIMER_STARTED="$work/started" BOOMBOX_TOOLS_PATH="$work/timer:$PATH" \
    "$bin/boombox-export" --self-test-catalog "$fixture" --output stopping --playlist-id "$id" </dev/null > stopping.log 2>&1 &
pid=$!
for ((i=0; i<100; i++)); do [[ ! -e started ]] || break; sleep 0.05; done
[[ -e started ]]
kill -TERM "$pid"
rc=0; wait "$pid" || rc=$?
[[ $rc == 130 || $rc == 143 ]]
grep -Eq 'ABORT|INTERRUPTED' stopping.log
check "stopping/$list" "$one"
same_audio fixture/A.m4a "stopping/$one"
[[ ! -e "stopping/$three" ]]
cp original fixture/catalog.json
pass 'signal cancellation publishes only confirmed completed tracks'

normal export changed
cp "changed/$state" before
for change in 'reverse' '.[0:2]' '.[1].start=0.5' '.[0].stop=1.5'; do
    jq ".[0].tracks |= ($change)" original > fixture/catalog.json
    state_fail normal record changed --from 1 --limit 1
    cmp before "changed/$state"
    [[ ! -e changed/$two ]]
done
cp original fixture/catalog.json
jq '.[5].name="季節"' original > fixture/catalog.json
state_fail call record --output changed --playlist-id B5
[[ ! -e changed/$two && ! -e changed/.playlist-B5.json ]]
cmp before "changed/$state"
cp original fixture/catalog.json
pass 'changed order, membership, playback range, identically named playlists and separate IDs'

mkdir custom
printf 'personal playlist\n' > sentinel
cp sentinel "custom/$list"
normal export custom
cmp sentinel "custom/$list"
same_audio fixture/A.m4a "custom/$one"
normal export edited
cp sentinel "edited/$list"
normal record edited

cmp sentinel "edited/$list"
same_audio fixture/B.m4a "edited/$two"
normal export replaced
cp sentinel replacement
mv replacement "replaced/$list"
normal record replaced --from 3
cmp sentinel "replaced/$list"
mkdir linked
ln -s "$work/sentinel" "linked/$list"
normal export linked
[[ -L "linked/$list" && $(cat sentinel) == 'personal playlist' ]]
normal export corrupt
printf '{bad json' > "corrupt/$state"
state_fail normal record corrupt
[[ ! -e corrupt/$list && ! -e corrupt/$two ]]
normal export incomplete
cp "incomplete/$state" intact
for change in '.completed={}' 'del(.completed["001"])' '.completed["003"].filename="003 秋 (夜).wav"'; do
    jq "$change" intact > "incomplete/$state"
    cp "incomplete/$state" damaged
    state_fail normal record incomplete --from 3
    [[ ! -e incomplete/$list ]]
    cmp damaged "incomplete/$state"
done
mkdir blocked
mkdir "blocked/$state"
state_fail normal export blocked
[[ ! -e blocked/$one ]]
[[ ! -e blocked/$list ]]
pass 'user lists, edits and replacement by equal bytes, links, corrupt state and sidecar save failure preserve audio'

# Recovery uses identities saved before publication, even when the state file
# could not be opened. Do not infer success from matching paths or bytes.
rmdir "blocked/$state"
normal export blocked
check "blocked/$list" "$one" "$three"
# Reconstruct an outstanding publication with the real BSD timestamps.
for dir in blocked swapped; do
    [[ $dir == blocked ]] || normal export "$dir"
    file="$dir/$one"
    swift -e 'import Foundation
    var s = stat()
    guard stat(CommandLine.arguments[1], &s)==0 else {exit(1)}
    print("{\"inode\":\(s.st_ino),\"size\":\(s.st_size),\"seconds\":\(s.st_mtimespec.tv_sec),\"nanos\":\(s.st_mtimespec.tv_nsec)}")' "$file" > stamp
    jq --slurpfile st stamp '{signature,compilation,pending:{"001":(.completed["001"]|{filename,stamp:($st[0]+{hash:.sha256})})}}' "$dir/$state" > "$dir/.playlist-$id.copies.json"
done
normal record blocked --from 3
[[ ! -e blocked/.playlist-$id.copies.json ]]
cp "swapped/$one" replacement
mv replacement "swapped/$one"
state_fail normal record swapped --from 3
[[ ! -e swapped/$list && -f swapped/.playlist-$id.copies.json ]]
same_audio fixture/A.m4a "swapped/$one"
pass 'prepared copy identities reject file swaps'

normal export simultaneous > copy.log 2>&1 &
copy_pid=$!
normal record simultaneous > record.log 2>&1 &
record_pid=$!
wait "$copy_pid"
wait "$record_pid"
check "simultaneous/$list" "$one" "$two" "$three"
jq -e '.completed|length==3' "simultaneous/$state" >/dev/null
pass 'concurrent export/record and signed completion records'
