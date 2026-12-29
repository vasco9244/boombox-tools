#!/bin/bash
# Continue a successful evaluation.sh run on a new, private disk image.
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd -P)
cli=$1
[[ $cli == /* && $2 == /* && -x $2/tty && -f $2/passed ]]
"$cli" --capabilities | jq -e '.fixtures==true and .full_replace==true' >/dev/null
cd "$2"
out=$PWD
export HOME="$out/home" BOOMBOX_FIXTURE="$out/music" XDG_CACHE_HOME="$out/cache" XDG_CONFIG_HOME="$out/config" COPYFILE_DISABLE=1
work=$(mktemp -d "$out/image.XXXXXXXX")
volume=BB$(uuidgen|cut -c1-8)
export BOOMBOX_TEST_VOLUME=$volume
card=/Volumes/$volume
card_image="$work/test.dmg"
[[ ! -e $card && ! -L $card && $volume =~ ^BB[A-F0-9]{8}$ ]]
source "$here/image_identity.sh"
cleanup() {
    local rc=$? node
    trap - EXIT
    cd "$out"
    if node=$(image_entity "$card_image" "$card"); then hdiutil detach -quiet "$node" || rc=1; fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
hdiutil create -quiet -size 96m -layout MBRSPUD -fs ExFAT -volname "$volume" "$card_image"
[[ ! -e $card && ! -L $card ]]
hdiutil attach -quiet -nobrowse "$card_image"
verify_card
node=$(image_entity "$card_image" "$card")
printf '%s\t%s\t%s\t%s\n' "$card_image" "$node" "$card" "$volume" > "$work/identity.tsv"
cp "$work/images.plist" "$work/attached.plist"
cp "$work/card.plist" "$work/attached-card.plist"
"$cli" config media --format json > "$work/media.json"
jq -e --arg v "$volume" '.available|map(.volume)|index($v)!=null' "$work/media.json"
"$cli" config register "$volume" --format json > "$work/register.json"
(cd "$card"; verify_card; printf 'previous' > old.mp3)
id=$(jq -er '.selection_id' selected.json)
"$cli" prepare --selection "$id" --format json > "$work/prepare.json"
"$cli" write --volume "$volume" --selection "$id" --dry-run --format json > "$work/preview.json"
jq -e '.mode=="replace" and .selected==2 and (.erase|index("old.mp3")!=null)' "$work/preview.json"
verify_card
[[ $(cat "$card/old.mp3") == previous ]]
if "$cli" write --volume "$volume" --selection "$id" --format json > "$work/noTTY.json"; then exit 1; fi
jq -e '.reason=="media.approval_required"' "$work/noTTY.json"
verify_card
if ./tty wrong "$cli" write --volume "$volume" --selection "$id" > "$work/cancel.log"; then exit 1; fi
grep -q 'Cancelled' "$work/cancel.log"
verify_card
[[ $(cat "$card/old.mp3") == previous ]]
shasum -a 256 "$card/old.mp3" >"$work/old.sha256"
for answer in "" EOF-TEST "$(echo "$volume"|tr A-Z a-z)" Car; do
    verify_card
    if ./tty "$answer" "$cli" write --volume "$volume" --selection "$id" >>"$work/reject.log"; then exit 1; else [[ $? == 130 ]]; fi
    verify_card
    [[ $(cat "$card/old.mp3") == previous ]]
    printf 'rejected=%q exit=130 ' "$answer" >> "$work/negative.log"
    shasum -a 256 -c "$work/old.sha256" >> "$work/negative.log"
done
cp music/registered.json "$work/registration.json"
verify_card
if BB_TEST_NEW_REFERENCE="$card/old.mp3" ./tty "$volume" "$cli" write --volume "$volume" --selection "$id" > "$work/late.log"; then exit 1; fi
grep -q 'protected originals' "$work/late.log"
verify_card
[[ $(cat "$card/old.mp3") == previous ]]
if "$cli" write --volume "$volume" --selection "$id" --dry-run --format json > "$work/protected.json"; then exit 1; fi
jq -e '.reason=="media.source" and .status=="failed"' "$work/protected.json"
cp "$work/registration.json" music/registered.json
verify_card
[[ $(cat "$card/old.mp3") == previous ]]
echo "PASS unselected original, late registration, case, device name, EOF and empty approval"
./tty "$volume" "$cli" write --volume "$volume" --selection "$id" > "$work/write.log"
verify_card
[[ ! -e $card/old.mp3 && $(find "$card" -type f -name '*.mp3'|wc -l) -eq 2 ]]
for f in output/Mix/*.mp3; do cmp "$f" "$card/Mix/${f##*/}"; done
(cd "$card"; shasum -a 256 Mix/*.mp3) > "$work/two.sha256"
echo "PASS exFAT write and readback $work"
if [[ ${3:-} == --scale ]]; then
    [[ -f scale/retry.json && -f scale/good.json ]]
    export XDG_CACHE_HOME="$out/scale-cache" XDG_CONFIG_HOME="$out/scale-config"
    # The synthetic library is exclusively owned by this test.
    cp music/catalog.json "$work/baseline.json"
    cp scale/bad.json music/catalog.json
    verify_card
    if ./tty "$volume" "$cli" write Scale --volume "$volume" > "$work/refused.log"; then exit 1; fi
    ! grep -q 'exact volume name' "$work/refused.log" || exit 1
    verify_card
    for f in output/Mix/*.mp3; do cmp "$f" "$card/Mix/${f##*/}"; done
    (cd "$card"; shasum -a 256 -c "$work/two.sha256") > "$work/refusal-readback.log"
    [[ ! -e "$card/Scale" ]]
    cp scale/good.json music/catalog.json
    verify_card
    ./tty "$volume" "$cli" write Scale --volume "$volume" > "$work/scale.log"
    cp "$work/baseline.json" music/catalog.json
    verify_card
    [[ ! -e "$card/Mix" && $(find "$card/Scale" -type f |wc -l) -eq 200 ]]
    for f in scale/Scale/*; do cmp "$f" "$card/Scale/${f##*/}"; done
    (cd "$card"; shasum -a 256 Scale/*) > "$work/scale.sha256"
    (cd scale; shasum -a 256 -c "$work/scale.sha256") > "$work/compare200.log"
    [[ $(grep -c ': OK$' "$work/compare200.log") -eq 200 ]]
    echo "PASS exFAT 200 track readback"
fi
