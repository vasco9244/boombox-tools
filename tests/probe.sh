#!/bin/bash
# One product-independent check. Exit 77 only for a known prerequisite failure.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
name=$1
report=$2
stage() { printf '%s\n' "$1" > "$report.stage"; printf 'stage=%s\n' "$1"; }
blocked() {
    local rc=$?
    echo "$* (exit $rc)" >&2
    if ((rc >= 126)); then exit "$rc"; fi
    echo "$*" > "$report.blocked"
    exit 77
}
stage scratch
work=$(mktemp -d "${TMPDIR:-/private/tmp}/boombox-probe.XXXXXXXX")
work=$(cd "$work" && pwd -P)
attach_attempted=0
verified=0
remove_probe() {
    if ((attach_attempted)); then
        local node
        # Always re-resolve the backing image, even for a partial attach.
        if node=$(image_entity "$card_image" "$card"); then
            [[ $node =~ ^/dev/disk[0-9]+(s[0-9]+)*$ && ! -L $card ]] || return 1
            printf 'detach=%s\n' "$node"
            /usr/bin/hdiutil detach -quiet "$node" || return 1
        elif ((verified)); then
            # A verified mount disappeared before we could prove detachment.
            return 1
        fi
        /usr/bin/hdiutil info -plist > "$work/images.plist" || return 1
        /usr/bin/plutil -extract images xml1 -o "$work/list.xml" "$work/images.plist" || return 1
        # Never remove a still-attached image, or recurse through a mount.
        if grep -Fq "/${work##*/}/" "$work/list.xml"; then return 1; else [[ $? == 1 ]] || return 1; fi
        if [[ -d $card ]]; then rmdir "$card" || return 1; fi
    fi
    if [[ $name == adts ]]; then rm -rf -- "$work/modules" || return 1; fi
    rm -f -- "$work"/* || return 1
    rmdir "$work"
}
cleanup() {
    local rc=$?
    trap - EXIT
    trap '' HUP INT TERM
    if remove_probe; then
        echo PASS > "$report.cleanup" || exit 1
    else
        echo "Cleanup not confirmed; inspect $work" >&2
        echo FAIL > "$report.cleanup"
        case $rc in 129|130|143) ;; *) rc=1 ;; esac
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

case "$name" in
    aac44100|aac48000)
        rate=${name#aac}
        stage synthetic-wav
        ffmpeg -nostdin -v error -n -f lavfi -i "sine=sample_rate=$rate:duration=1.0027" -ac 2 "$work/in.wav"
        stage "afconvert-$rate"
        /usr/bin/afconvert -f m4af -d aac -b 128000 "$work/in.wav" "$work/out.m4a" ||
            blocked "Core Audio AAC unavailable ($rate Hz)"
        stage "check-aac-$rate"
        ffprobe -v error -select_streams a:0 -show_entries stream=codec_name,sample_rate -of json "$work/out.m4a" |
            jq -e --arg rate "$rate" '.streams[0] | .codec_name=="aac" and .sample_rate==$rate'
        ;;
    adts)
        stage compile-adts
        swiftc -swift-version 5 -module-cache-path "$work/modules" "$here/preflight_adts.swift" -o "$work/probe"
        stage audiotoolbox-open-decode
        rc=0
        "$work/probe" "$work/silence.aac" || rc=$?
        if [[ $rc == 77 ]]; then echo 'AudioToolbox could not open or decode known ADTS' > "$report.blocked"; fi
        exit "$rc"
        ;;
    exfat)
        source "$here/image_identity.sh"
        volume=BB$(/usr/bin/uuidgen | cut -c1-8)
        [[ $volume =~ ^BB[A-F0-9]{8}$ ]] || exit 1
        card_image="$work/card.dmg"
        card="$work/mount"
        stage create-exfat
        /usr/bin/hdiutil create -quiet -size 96m -layout MBRSPUD -fs ExFAT -volname "$volume" "$card_image" ||
            blocked 'Cannot create exFAT image'
        [[ -f $card_image && ! -L $card_image && ! -e $card && ! -L $card ]] || exit 1
        stage attach-exfat
        attach_attempted=1
        /usr/bin/hdiutil attach -quiet -nobrowse -mountpoint "$card" "$card_image" ||
            blocked 'Cannot attach exFAT image'
        stage verify-image-device-mount-format
        verify_card || { echo 'Image identity could not be verified' >&2; exit 1; }
        verified=1
        printf 'image=%s device=%s mount=%s format=exfat\n' "$card_image" "$(field "$work/card.plist" DeviceNode)" "$card"
        stage detach-exfat
        ;;
    *) exit 1 ;;
esac
