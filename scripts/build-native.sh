#!/bin/bash
set -euo pipefail
out=${1:?package directory}
scratch=${2:?build directory}
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=27.0
sdk=$(/usr/bin/xcrun --sdk macosx --show-sdk-path)
flags=(-swift-version 5 -O -target arm64-apple-macosx27.0 -sdk "$sdk" -module-cache-path "$scratch/modules")
mkdir -p "$out/Helpers" "$out/libexec"
for kind in tracks export record orphans; do
    plist="packaging/plists/$kind.plist"
    name=$(/usr/bin/plutil -extract CFBundleExecutable raw "$plist")
    app="$out/Helpers/$name.app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$plist" "$app/Contents/Info.plist"
    for language in ja en; do
        strings="$app/Contents/Resources/$language.lproj"
        mkdir -p "$strings"
        cp "packaging/plists/$kind.$language.strings" "$strings/InfoPlist.strings"
        /usr/bin/plutil -lint -s "$strings/InfoPlist.strings"
    done
    if [[ $kind == orphans ]]; then
        cp src/orphan_snapshot.js "$app/Contents/Resources/"
        sources=(-parse-as-library src/orphan_{references,tree,diagnosis,log,report,trash,main}.swift
                 src/common/{music_import,subprocess}.swift)
    else
        cp src/album_snapshot.js "$app/Contents/Resources/"
        { cat "src/$kind.swift"; echo; cat src/common/logging.swift; echo; cat src/common/selection.swift; } > "$scratch/main.swift"
        sources=("$scratch/main.swift" src/common/{events,selection_events}.swift src/common/collection_io.swift src/common/media_protection.swift
                 src/common/album_reconciliation.swift src/common/subprocess.swift)
        if [[ $kind == tracks ]]; then
            sources+=(src/source_format.swift src/package_audio.swift src/track_table.swift)
        else
            sources+=(src/common/{playlist_output,cover,preferences,compilation_flag,compilation}.swift)
        fi
        if [[ $kind == record ]]; then
            sources+=(src/common/{audio_conversion,audio_verify}.swift)
        else
            sources+=(src/common/export_planning.swift)
        fi
    fi
    /usr/bin/xcrun swiftc "${flags[@]}" "${sources[@]}" src/common/messages.swift -o "$app/Contents/MacOS/$name"
    /usr/bin/codesign --force --sign - "$app"
    /usr/bin/codesign --verify --strict "$app"
done
