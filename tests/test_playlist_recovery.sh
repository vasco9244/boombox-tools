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
    "$bin/boombox-$command" --self-test-catalog "$fixture" "$@" </dev/null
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
        if [[ $lang == ja ]]; then export LANG=ja_JP.UTF-8; else export LANG=en_US.UTF-8; fi
        reject partial record --dry-run --resume "$journal"
        grep -Fq '.playlist-AB.json' err
        reject partial record --resume "$journal"
        grep -Fq '.playlist-AB.json' err
        grep -Fq 'Restore' err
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
reject combined record --dry-run --playlist-id AB --output combined
grep -Fq '001 One.m4a' err
reject combined record --playlist-id AB --output combined
grep -Fq '.playlist-AB.json' err
[[ ! -e combined/.playlist-AB.json && ! -e 'combined/002 Two.m4a' ]]
mv combined-state combined/.playlist-AB.json
call record --resume "$journal" > out 2> err
[[ $(grep 'TEST Play' err) == 'TEST Play 002' ]]
jq -e '.compilation.artist=="DJ_A" and (.completed|keys)==["001","002"]' combined/.playlist-AB.json >/dev/null
echo 'PASS sample resume preserves prior export and its original compilation'

# An authentic empty checkpoint can predate an export. Do not adopt an
# unaccounted audio file, including a different extension on the same stem.
jq '.[0].tracks |= .[:2]' fixture/catalog.json > edit
mv edit fixture/catalog.json
mv fixture/B.m4a saved-B.m4a
rc=0
call record --playlist-id AB --output stale > out 2> err || rc=$?
state=stale/.playlist-AB.json
journal=$(echo stale/record-session-*.json)
[[ $rc == 1 && -f $journal ]]
jq -e '.completed=={}' "$state" >/dev/null
cp "$state" empty-state
call export --playlist-id AB --output stale
mv "$state" export-state
cp empty-state "$state"
mv 'stale/001 One.m4a' saved-A.m4a
mv saved-B.m4a fixture/B.m4a
for name in '001 One.m4a' '001 One.FLAC'; do
    cp fixture/B.m4a "stale/$name"
    reject stale record --dry-run --resume "$journal"
    grep -Fq "$name" err
    reject stale record --resume "$journal"
    grep -Fq '.playlist-AB.json' err
    reject stale record --playlist-id AB --output stale
    mv "stale/$name" "held-$name"
done
touch 'stale/001 One.txt' 'stale/099 Other.m4a'
mv saved-A.m4a 'stale/001 One.m4a'
cp export-state "$state"
call record --resume "$journal" > out 2> err
[[ $(grep 'TEST Play' err) == 'TEST Play 002' ]]
echo 'PASS regular and resumed recording check unclaimed audio despite stale state and ignore unrelated files'

# Rewind the shared state only. A valid session digest can describe the
# wrong tags or a keyed movie, on either side of exclusive publication.
cp "$journal" finished
second='002 Two.m4a'
stage="stale/.boombox-record-$(jq -r .sidecars.id finished)"
mv "stale/$second" good.m4a
cp export-state "$state"
for bad in mdta standard; do
    flags=+faststart
    if [[ $bad == mdta ]]; then flags=+use_metadata_tags; fi
    ffmpeg -nostdin -v error -n -i good.m4a -c copy -metadata album=Wrong -movflags "$flags" "bad-$bad.m4a"
    cp "bad-$bad.m4a" "stale/$second"
    hash=$(shasum -a 256 < "stale/$second" | awk '{print $1}')
    jq --arg hash "$hash" '.finished["002"].sha256=$hash' finished > "$journal"
    for phase in finished pending renamed; do
        if [[ $phase == pending ]]; then
            mkdir -p "$stage"
            mv "stale/$second" "$stage/"
            jq --argjson inode "$(stat -f %i "$stage/$second")" \
              '.pending={number:"002",file:.finished["002"],inode:$inode} | .finished={}' "$journal" > edit
            mv edit "$journal"
        elif [[ $phase == renamed ]]; then
            mv "$stage/$second" stale/
        fi
        reject stale record --dry-run --resume "$journal"
        if [[ $bad == mdta ]]; then grep -Fq mdta err; else grep -Fq 'compilation tags' err; fi
        reject stale record --resume "$journal"
        cmp export-state "$state"
    done
    mv "stale/$second" "held-$bad.m4a"
done
mv good.m4a "stale/$second"
cp finished "$journal"
call record --dry-run --resume "$journal" > out 2> err
cmp export-state "$state"
call record --resume "$journal" > out 2> err
if grep -Fq 'TEST Play' err; then exit 1; fi
jq -e '(.completed|keys)==["001","002"]' "$state" >/dev/null
echo 'PASS session-only finished, staged and published recordings require valid iTunes layout and actual compilation tags'

# The reverse order must not orphan a prior recording either. An intact
# checkpoint must still let the exporter finish under the original artist.
artist DJ_A
call record --playlist-id AB --output reverse > out 2> err
mv reverse/.playlist-AB.json reverse-state
artist DJ_B
reject reverse export --dry-run --playlist-id AB --output reverse
grep -Fq '002 Two.m4a' err
reject reverse export --playlist-id AB --output reverse
[[ ! -e 'reverse/001 One.m4a' && ! -e reverse/.playlist-AB.json ]]
mv reverse-state reverse/.playlist-AB.json
call export --playlist-id AB --output reverse
jq -e '.compilation.artist=="DJ_A" and (.completed|keys)==["001","002"]' reverse/.playlist-AB.json >/dev/null
echo 'PASS reverse order protects unclaimed recordings and permits recovery under the original artist'

# Preserve the producer's real pending journal while it trims a later
# occurrence. No races with the final checkpoint and no synthetic stamps.
mkdir hold
export LAB_ROOT="$PWD" REAL_FFMPEG="$(command -v ffmpeg)"
cat >hold/ffmpeg <<'SH'
#!/bin/bash
set -eu
cp "$LAB_ROOT/$CASE_DIR/.playlist-AB.copies.json" "$LAB_ROOT/published.json"
exec "$REAL_FFMPEG" "$@"
SH
chmod +x hold/ffmpeg
jq -n '[{kind:"playlist",id:"AB",name:"Mix",tracks:[
 {id:"A",title:"One",file:"A.m4a",seconds:1},
 {id:"B",title:"Two",file:"B.m4a",seconds:1,protected:true},
 {id:"A",title:"Three",file:"A.m4a",seconds:1,start:0.2}]}]' > mix.json
for mismatch in artist album same; do
    dir="pending-$mismatch"
    state="$dir/.playlist-AB.json"
    copies="$dir/.playlist-AB.copies.json"
    cp mix.json fixture/catalog.json
    artist First
    mv fixture/B.m4a hold/B.m4a
    rc=0
    call record --playlist-id AB --output "$dir" >out 2>err || rc=$?
    [[ $rc == 1 ]]
    jq -e '.completed=={} and .compilation.artist=="First"' "$state" >/dev/null
    journal=$(echo "$dir"/record-session-*.json)
    mv "$state" "$dir-initial"
    if [[ $mismatch == artist ]]; then artist Other; fi
    if [[ $mismatch == album ]]; then jq '.[0].name="Other"' mix.json >fixture/catalog.json; fi
    export CASE_DIR="$dir"
    BOOMBOX_TOOLS_PATH="$PWD/hold:$PATH" call export --playlist-id AB --output "$dir"
    jq -e '(.pending|keys)==["001"]' published.json >/dev/null
    mv "$dir/003 Three.m4a" "$dir-third.m4a"
    mv "$state" "$dir-later"
    mv "$dir-initial" "$state"
    cp published.json "$copies"
    mv hold/B.m4a fixture/B.m4a
    cp mix.json fixture/catalog.json
    artist Changed
    if [[ $mismatch != same ]]; then
        for kind in produced legacy; do
            if [[ $kind == legacy ]]; then jq 'del(.compilation)' published.json >"$copies"; fi
            reject "$dir" record --dry-run --resume "$journal"
            reject "$dir" record --resume "$journal"
            reject "$dir" export --dry-run --playlist-id AB --output "$dir"
            reject "$dir" export --playlist-id AB --output "$dir"
        done
        echo "PASS pending $mismatch mismatch, current and legacy, both producers stop before playback or publication"
    else
        jq -e '.compilation=={album:"Mix",artist:"First",count:3}' published.json >/dev/null
        jq '.compilation.count+=1' published.json >"$copies"
        reject "$dir" record --dry-run --resume "$journal"
        reject "$dir" record --resume "$journal"
        cp published.json "$copies"
        call record --dry-run --resume "$journal" >out 2>err
        call record --resume "$journal" >out 2>err
        [[ $(grep 'TEST Play' err) == 'TEST Play 002' && ! -e $copies ]]
        jq -e '.compilation.artist=="First" and (.completed|keys)==["001","002"]' "$state" >/dev/null
        echo 'PASS pending count mismatch refused and matching journal restored despite changed settings'
    fi
done

# Old names must remain discoverable from either producer independently.
jq '.[0].tracks |= .[:2]' mix.json > pair.json
for kind in both order legacy session missingkind recording; do
    dir="old-$kind"
    cp pair.json fixture/catalog.json
    artist First
    second=record
    index=0
    if [[ $kind == recording || $kind == missingkind ]]; then
        call record --playlist-id AB --output "$dir"
        if [[ $kind == missingkind ]]; then
            saved=$(echo "$dir"/record-session-*.json)
            jq 'del(.sourceKind)' "$saved" >edit
            mv edit "$saved"
        fi
        second=export
        index=1
    else
        call export --playlist-id AB --output "$dir"
        if [[ $kind == legacy ]]; then
            order=$(echo "$dir"/playlist-order-*.json)
            jq 'map(del(.playlist_id))' "$order" >edit
            mv edit "$order"
        elif [[ $kind != order ]]; then
            call record --test --playlist-id AB --output "$dir"
        fi
        if [[ $kind == session ]]; then mv "$dir"/playlist-order-*.json "$dir-order"; fi
    fi
    mv "$dir/.playlist-AB.json" "$dir-shared"
    artist Other
    if [[ $kind == order ]]; then
        reject "$dir" export --dry-run --playlist-id AB --output "$dir"
        reject "$dir" export --playlist-id AB --output "$dir"
    fi
    jq --argjson i "$index" '.[0].tracks[$i].title="Revised"' pair.json >fixture/catalog.json
    reject "$dir" "$second" --dry-run --playlist-id AB --output "$dir"
    if [[ $kind == legacy ]]; then grep -Fq "identify the playlist" err; elif [[ $kind == missingkind ]]; then grep -Fq "source kind" err; else grep -Fq '.playlist-AB.json' err; fi
    reject "$dir" "$second" --playlist-id AB --output "$dir"
    [[ ! -e "$dir/.playlist-AB.json" ]]
    echo "PASS missing shared state and renamed track, evidence $kind"
done
cp pair.json fixture/catalog.json
call record --test --playlist-id AB --output unrelated
cp fixture/A.m4a 'unrelated/001 Other.m4a'
foreign=$(echo old-order/playlist-order-*.json)
jq 'map(.playlist_id="CD" | .title="Other")' "$foreign" >"unrelated/$(basename "$foreign")"
jq '.[0].tracks[0].title="Revised"' pair.json >fixture/catalog.json
artist New
call record --dry-run --playlist-id AB --output unrelated >out 2>err
call record --playlist-id AB --output unrelated >out 2>err
jq -e '.compilation.artist=="New" and (.completed|keys)==["002"]' unrelated/.playlist-AB.json >/dev/null
cmp fixture/A.m4a 'unrelated/001 Other.m4a'
echo 'PASS sample, foreign order sheet and unrelated audio do not establish a compilation after a title change'

# Restore a real empty checkpoint from an earlier run. The stale file is
# exactly today's export destination, but it was saved under another artist.
# A per-item collision here would still let the exporter publish track 003.
jq '.[0].tracks += [{id:"C",title:"Three",file:"C.m4a",seconds:1}]' pair.json > fixture/catalog.json
dir=rewound
state="$dir/.playlist-AB.json"
artist First
mv fixture/B.m4a hold/B.m4a
rc=0
call record --playlist-id AB --output "$dir" >out 2>err || rc=$?
[[ $rc == 1 && ! -e fixture/C.m4a ]]
jq -e '.completed=={} and .compilation.artist=="First"' "$state" >/dev/null
mv "$state" first-empty
mv hold/B.m4a fixture/B.m4a
artist Second
call export --playlist-id AB --output "$dir"
jq -e '(.completed|keys)==["001"] and .compilation.artist=="Second"' "$state" >/dev/null
mv "$state" second-current
cp first-empty "$state"
cp fixture/A.m4a fixture/C.m4a
reject "$dir" export --dry-run --playlist-id AB --output "$dir"
grep -Fq '001 One.m4a' err
reject "$dir" export --playlist-id AB --output "$dir"
grep -Fq '.playlist-AB.json' err
[[ ! -e "$dir/003 Three.m4a" ]]
cmp "$state" first-empty

# The matching checkpoint permits the next copy, without replacing 001.
cp second-current "$state"
artist Third
shasum -a 256 "$dir/001 One.m4a" > keep-one
call export --dry-run --playlist-id AB --output "$dir" >out 2>err
grep -Fq '001 VERIFIED One' out
grep -Fq '003 PENDING Three' out
"$bin/boombox-export" --events --self-test-catalog "$fixture" \
    --playlist-id AB --output "$dir" >out 2>err
jq -es '.[-1].data | .status=="success" and .counts=={saved:1,skipped:2} and
    .summary.playlist_ordinals==[1,3] and (.artifacts|length)==1' out >/dev/null
shasum -a 256 -c keep-one >/dev/null
jq -e '(.completed|keys)==["001","003"] and .compilation.artist=="Second"' "$state" >/dev/null
ffprobe -v error -show_entries format_tags=album_artist -of json "$dir/003 Three.m4a" |
    jq -e '.format.tags.album_artist=="Second"' >/dev/null

# In a fresh destination an unrelated collision is still a per-item error.
mkdir first-collision
cp fixture/B.m4a 'first-collision/001 One.m4a'
rc=0
call export --playlist-id AB --output first-collision >out 2>err || rc=$?
[[ $rc == 1 && -s 'first-collision/003 Three.m4a' ]]
cmp fixture/B.m4a 'first-collision/001 One.m4a'
jq -e '(.completed|keys)==["003"]' first-collision/.playlist-AB.json >/dev/null
echo 'PASS stale checkpoint blocks unclaimed export destinations, verified partial export resumes successfully, first-run collisions stay per item'
