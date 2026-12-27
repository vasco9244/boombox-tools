#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
pkg=${1:?expanded package or installed payload required}
[[ ! -e "$pkg/Resources/messages.en.json" ]]
cmp "$root/packaging/display.sh" "$pkg/libexec/display.sh"
for f in "$root"/packaging/help/*.txt; do cmp "$f" "$pkg/Resources/help/${f##*/}"; done
count=0
for item in tracks:MusicTracks record:MusicPlaylistRecorder export:MusicPlaylistExporter orphans:MusicOrphans; do
    name=${item%:*}
    bundle="$pkg/Helpers/${item#*:}.app"
    /usr/bin/codesign --verify --strict --deep "$bundle"
    if plutil -extract NSMicrophoneUsageDescription raw "$bundle/Contents/Info.plist" >/dev/null 2>&1; then exit 1; fi
    for key in NSAppleMusicUsageDescription NSAppleEventsUsageDescription NSAudioCaptureUsageDescription; do
        if [[ $name != record && $key != NSApple* ]]; then continue; fi
        purpose=$(plutil -extract "$key" raw "$bundle/Contents/Info.plist")
        for lang in ja en; do
            original="$root/packaging/plists/$name.$lang.strings"
            resource="$bundle/Contents/Resources/$lang.lproj/InfoPlist.strings"
            cmp "$original" "$resource"
            grep -Fxq "Helpers/${item#*:}.app/Contents/Resources/$lang.lproj/InfoPlist.strings" "$root/packaging/public-files.txt"
            value=$(plutil -extract "$key" raw "$resource")
            [[ -n $value ]]
            if [[ $lang == ja ]]; then
                [[ $purpose == "$value" ]]
                if [[ $name != orphans && $key == NSApple* ]]; then [[ $value == *アルバム* ]]; fi
            else
                [[ $purpose != "$value" ]]
                case $name/$key in
                    */NSAudio*) [[ $value == *"audio from Music"* ]] ;;
                    */NSAppleEvents*) [[ $value == *Music* ]] ;;
                    orphans/*) [[ $value == *references* ]] ;;
                    export/*) [[ $value == *protection* ]] ;;
                    record/*) [[ $value == *recordings* ]] ;;
                    tracks/*) [[ $value == *order* ]] ;;
                esac
            fi
        done
        count=$((count+1))
    done
done
[[ $count == 9 ]]
echo 'PASS localized resources and 9 signed usage keys × 2 languages'
