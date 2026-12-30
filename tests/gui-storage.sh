#!/bin/bash
# Simulate SSD reconnection exclusively with new verified disk images.
set -euo pipefail
umask 077
b=$1
here=$(cd "$(dirname "$0")" && pwd -P)
[[ $b == /* && $2 == /* && ! -e $2 && ! -L $2 ]]
"$b" --capabilities | jq -e '.internal and .fixtures' >/dev/null
mkdir "$2"
cd "$2"
work=$(pwd -P)
export HOME=$work/home XDG_CONFIG_HOME=$work/config XDG_CACHE_HOME=$work/cache BOOMBOX_FIXTURE=$work/music
export COPYFILE_DISABLE=1
mkdir home music
echo isolated > music/library-id
echo '[{"kind":"playlist","name":"Check","id":"1","tracks":[{"id":"t","title":"Example","protected":true,"seconds":1}]}]' >music/catalog.json
volume=BB$(uuidgen|cut -c1-8)
card=/Volumes/$volume
card_image=$work/original.dmg
source "$here/image_identity.sh"
cleanup(){
    local rc=$? node
    trap - EXIT
    if node=$(image_entity "$card_image" "$card"); then hdiutil detach -quiet "$node" || rc=1; fi
    exit "$rc"
}
trap cleanup EXIT
attach(){
    [[ ! -e $card && ! -L $card && $volume =~ ^BB[A-F0-9]{8}$ ]]
    if [[ ! -f $card_image ]]; then hdiutil create -quiet -size 96m -layout MBRSPUD -fs ExFAT -volname "$volume" "$card_image"; fi
    [[ ! -e $card && ! -L $card ]]
    hdiutil attach -quiet -nobrowse "$card_image"
    verify_card
    cp card.plist "$1-card.plist"; cp images.plist "$1-images.plist"
    printf '%s\t%s\t%s\t%s\t%s\n' "$card_image" "$(image_entity "$card_image" "$card")" "$card" "$volume" "$(field "$work/card.plist" VolumeUUID)" >>identity.tsv
}
detach(){ verify_card; hdiutil detach -quiet "$(image_entity "$card_image" "$card")"; }
blocked(){
    local rc=0
    "$b" prepare Check --dry-run --events >"$1.ndjson" || rc=$?
    test "$rc" = 1
    jq -se '.[-1]|.status=="failed" and (.items[0].action=="unavailable" or .reason=="volume.changed" or .reason=="preparation.blocked")' "$1.ndjson"
}
attach first
verify_card
mkdir "$card/work" "$card/takes"
"$b" config set work_dir "$card/work" --format json >work.json
"$b" config set recording_cache_dir "$card/takes" --format json >cache.json
"$b" prepare Check --dry-run --events >online.ndjson
jq -se '.[-1]|.recording_duration_seconds==1 and (.reservations|length)==1' online.ndjson
shasum -a 256 config/boombox-tools/config.json >original.sha256
detach
blocked offline
test ! -e "$card"
card_image=$work/other.dmg
attach other
verify_card
[[ $(field first-card.plist VolumeUUID) != "$(field other-card.plist VolumeUUID)" ]]
mkdir "$card/work" "$card/takes"
blocked swapped
verify_card
test -z "$(ls -A "$card/takes" "$card/work" |grep -vE '(:$|^$)' || :)"
detach
card_image=$work/original.dmg
attach reconnected
"$b" prepare Check --dry-run --events >reconnected.ndjson
jq -se '.[-1].status=="ok"' reconnected.ndjson
shasum -a 256 -c original.sha256
echo "PASS shared storage, disconnect, same-name substitution, reconnect, settings preserved"
