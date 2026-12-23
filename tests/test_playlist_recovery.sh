#!/bin/bash
# Packaged producers, isolated preferences and a synthetic recording catalog.
set -euo pipefail
bin=$(cd "${BOOMBOX_TEST_PACKAGE:?}/bin" && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/playlist-recovery.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'echo "playlist recovery failed at line $LINENO" >&2' ERR
cd "$work"
export HOME="$PWD/home" XDG_CONFIG_HOME="$PWD/config"
mkdir "$HOME" fixture
fixture=$(cd fixture && pwd -P)
ffmpeg -nostdin -v error -n -f lavfi -i 'sine=frequency=441:duration=1' -c:a alac fixture/A.m4a
jq -n '
  {kind:"playlist", id:"AB", name:"Mix", tracks:[
    {id:"A",title:"One",file:"A.m4a",seconds:1,protected:true},
    {id:"B",title:"Two",file:"B.m4a",seconds:1,protected:true}]} as $list |
  [$list, ($list | .id="CD" | .tracks[1].protected=false)]' > fixture/catalog.json
lang=en
artist() { "$bin/boombox-config" --playlist-album-artist "$1"; }
call() {
    local command=$1
    shift
    "$bin/boombox-$command" --language "$lang" --self-test-catalog "$fixture" "$@" </dev/null
}
snapshot() {
    (cd "$1"
     find . -exec stat -f '%i %m %N' {} + | LC_ALL=C sort
     find . -type f -exec shasum -a 256 {} + | LC_ALL=C sort)
}
reject() {
    local dir=$1 rc=0
    shift
    snapshot "$dir" > before
    call "$@" > out 2> err || rc=$?
    if [[ $rc != 1 ]] || grep -Fq 'TEST Play' err; then
        cat err >&2
        echo "Expected rejection before playback: $*" >&2
        exit 1
    fi
    snapshot "$dir" > after
    cmp before after
}

# A successful first take, then a missing second source. Keep the journal
# and audio in place and remove just the shared compilation state.
artist DJ_A
rc=0
call record --playlist-id AB --output partial > out 2> err || rc=$?
[[ $rc == 1 ]]
state=partial/.playlist-AB.json
first='partial/001 One.m4a'
journals=(partial/record-session-*.json)
[[ ${#journals[@]} == 1 && -f ${journals[0]} ]]
journal=${journals[0]}
jq -e '.compilation.artist=="DJ_A" and (.completed|keys)==["001"]' "$state" >/dev/null
cp "$first" original.m4a
cp fixture/A.m4a fixture/B.m4a
artist DJ_B
if [[ ${1:-} != --destination-only ]]; then
    mv "$state" saved.json
    for lang in en ja; do
        reject partial record --dry-run --resume "$journal"
        grep -Fq '.playlist-AB.json' err
        reject partial record --resume "$journal"
        grep -Fq '.playlist-AB.json' err
        if [[ $lang == en ]]; then grep -Fq 'Restore' err; else grep -Fq '復元' err; fi
    done
    [[ ! -e $state ]]
    artist DJ_A
    mv partial/.playlist.lock saved.lock
    reject partial record --resume "$journal"
    mv saved.lock partial/.playlist.lock
    mv saved.json "$state"
    artist DJ_B
    # A separately edited journal or changed take must also fail before
    # updating the logs, creating a workspace or saving any new receipt.
    cp "$journal" original.json
    jq '.compilation.artist="DJ_B"' original.json > "$journal"
    reject partial record --dry-run --resume "$journal"
    reject partial record --resume "$journal"
    cp original.json "$journal"
    printf 'changed' >> "$first"
    reject partial record --dry-run --resume "$journal"
    reject partial record --resume "$journal"
    cp original.m4a "$first"
fi
lang=en
snapshot partial > before
call record --dry-run --resume "$journal" > out 2> err
grep -Fq DJ_A err
snapshot partial > after
cmp before after
call record --resume "$journal" > out 2> err
[[ $(grep 'TEST Play' err) == 'TEST Play 002' ]]
cmp original.m4a "$first"
jq -e '.compilation.artist=="DJ_A" and (.completed|keys)==["001","002"]' "$state" >/dev/null
ffprobe -v error -show_entries format_tags -of json 'partial/002 Two.m4a' |
    jq -e '.format.tags.album_artist=="DJ_A"' >/dev/null
if [[ ${1:-} != --destination-only ]]; then
    echo 'PASS missing state, mismatched session, changed audio and recovery of only the outstanding take'
fi

# Same display name, different ID. CD has both a recording target and
# a range with none. A preview must never create even a lock.
mkdir empty orphan foreign
printf '{}\n' > orphan/.playlist-CD.copies.json
cp "$state" foreign/.playlist-AB.json
for command in export record; do
    call "$command" --dry-run --playlist-id CD --output missing >/dev/null
    call "$command" --dry-run --playlist-id CD --output empty >/dev/null
    [[ ! -e missing && -z $(ls -A empty) ]]
    for dir in partial foreign orphan; do
        reject "$dir" "$command" --dry-run --playlist-id CD --output "$dir"
        reject "$dir" "$command" --playlist-id CD --output "$dir"
        if [[ $command == record ]]; then
            reject "$dir" record --dry-run --from 2 --playlist-id CD --output "$dir"
            reject "$dir" record --from 2 --playlist-id CD --output "$dir"
        fi
    done
done
for dir in missing empty; do
    call record --dry-run --from 2 --playlist-id CD --output "$dir" >/dev/null
    call record --from 2 --playlist-id CD --output "$dir" >/dev/null
done
[[ ! -e missing && -z $(ls -A empty) ]]
echo 'PASS foreign owners and orphan copy records, empty and missing folders, including zero recording targets'

# A sample never owns the compilation, even if the preference changes.
call record --test --playlist-id AB --output sample >/dev/null
[[ ! -e sample/.playlist-AB.json && ! -e sample/.playlist.lock ]]
artist DJ_C
call record --dry-run --resume sample/record-session-*.json > out 2> err
grep -Fq DJ_C err
[[ ! -e sample/.playlist-AB.json && ! -e sample/.playlist.lock ]]
call record --resume sample/record-session-*.json >/dev/null
jq -e '.compilation.artist=="DJ_C" and (.completed|keys)==["001"]' sample/.playlist-AB.json >/dev/null
echo 'PASS sample-only resume initializes the playlist only on actual recording'

# An earlier occurrence can belong to an exporter or another recording
# session. Neither the resume range nor the current journal covers it.
for producer in export record; do
    dir="other-$producer"
    artist DJ_A
    jq -n --arg producer "$producer" '[{kind:"playlist",id:"AB",name:"Mix",tracks:[
        {id:"A",title:"One",file:"A.m4a",seconds:1,protected:($producer=="record")},
        {id:"B",title:"Two",file:"B.m4a",seconds:1,protected:true},
        {id:"C",title:"Three",file:"C.m4a",seconds:1,protected:true}]}]' > fixture/catalog.json
    if [[ $producer == record ]]; then
        call record --playlist-id AB --output "$dir" --limit 1
    else
        call export --playlist-id AB --output "$dir"
    fi
    rc=0
    call record --from 2 --playlist-id AB --output "$dir" > out 2> err || rc=$?
    [[ $rc == 1 && ! -e "$dir/003 Three.m4a" ]]
    state="$dir/.playlist-AB.json"
    jq -e '(.completed|keys)==["001","002"]' "$state" >/dev/null
    journal=
    for file in "$dir"/record-session-*.json; do
        if jq -e '.finished["002"] != null' "$file" >/dev/null; then journal=$file; fi
    done
    [[ -n $journal ]]
    cp fixture/B.m4a fixture/C.m4a
    first="$dir/001 One.m4a"
    cp "$first" original.m4a
    printf 'X' >> "$first"
    for bad in changed missing; do
        if [[ $bad == missing ]]; then mv "$first" missing.m4a; fi
        reject "$dir" record --dry-run --resume "$journal"
        reject "$dir" record --resume "$journal"
        [[ ! -e "$dir/003 Three.m4a" ]]
        jq -e '(.completed|keys)==["001","002"]' "$state" >/dev/null
    done
    cp original.m4a "$first"
    call record --resume "$journal" > out 2> err
    [[ $(grep 'TEST Play' err) == 'TEST Play 003' ]]
    jq -e '(.completed|keys)==["001","002","003"]' "$state" >/dev/null
    cmp original.m4a "$first"
    mv fixture/C.m4a "$dir-C.m4a"
    echo "PASS pre-play protection and recovery across $producer and later recording range"
done

# Sample plus a real export is not an empty sample-only destination.
jq '.[0].tracks[0].protected=false' fixture/catalog.json > edit
mv edit fixture/catalog.json
artist DJ_A
call export --playlist-id AB --output combined
call record --test --playlist-id AB --output combined
journal=$(echo combined/record-session-*.json)
mv combined/.playlist-AB.json combined-state
artist DJ_B
reject combined record --dry-run --resume "$journal"
reject combined record --resume "$journal"
[[ ! -e combined/.playlist-AB.json && ! -e 'combined/002 Two.m4a' ]]
mv combined-state combined/.playlist-AB.json
call record --resume "$journal" > out 2> err
[[ $(grep 'TEST Play' err) == 'TEST Play 002' ]]
jq -e '.compilation.artist=="DJ_A" and (.completed|keys)==["001","002"]' combined/.playlist-AB.json >/dev/null
echo 'PASS sample resume preserves prior export and its original compilation'
