#!/bin/bash
# Publish a completely built directory once. Never write into a previous build.
set -euo pipefail
cd "$(dirname "$0")/.."
dest=${1:?absolute new package directory}
version=${2:-$(<VERSION)-dev}
[[ $dest == /* && ! -e $dest && ! -L $dest && $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.-]+)?$ ]] || exit 1
[[ $(uname -m) == arm64 ]] || exit 1
umask 022
scratch=$(mktemp -d "${dest%/*}/.build.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
out="$scratch/package"
mkdir -p "$out"/{bin,Resources/help}
bash scripts/build-native.sh "$out" "$scratch"
sdk=$(xcrun --sdk macosx --show-sdk-path)
flags=(-swift-version 5 -O -target arm64-apple-macosx27.0 -sdk "$sdk" -module-cache-path "$scratch/modules")
cp src/profile.swift "$scratch/main.swift"
xcrun swiftc "${flags[@]}" "$scratch/main.swift" src/common/{events,preferences,messages,cover_selection}.swift src/event_bridge.swift -o "$out/libexec/boombox-config"
codesign --force --sign - "$out/libexec/boombox-config"
cp src/native_io.swift "$scratch/main.swift"
xcrun swiftc "${flags[@]}" "$scratch/main.swift" src/common/{messages,compilation_flag,cover_selection}.swift -o "$out/libexec/native-io"
codesign --force --sign - "$out/libexec/native-io"
install -m 644 packaging/display.sh "$out/libexec/"
install -m 755 packaging/boombox-convert packaging/boombox-writesd "$out/libexec/"
shared=(src/common/{messages,subprocess,audio_conversion,audio_media,audio_verify,music_import}.swift src/import_file.swift)
cp packaging/messages.en.json src/music_import_bridge.js "$out/Resources/"
cp packaging/help/*.txt "$out/Resources/help/"
install -m 644 LICENSE THIRD_PARTY_NOTICES.md "$out/Resources/"
for kind in file video; do
    sources=("${shared[@]}")
    name=boombox-import-file
    if [[ $kind == video ]]; then
        sources+=(src/{video_import_policy,video_artwork,video_audio,video_download,video_import}.swift)
        name=boombox-import-ytdlp
    fi
    xcrun swiftc -parse-as-library "${flags[@]}" "${sources[@]}" "src/import_${kind}_main.swift" -o "$out/libexec/$name"
    codesign --force --sign - "$out/libexec/$name"
done
install -m 755 packaging/boombox-info "$out/libexec/boombox-info"
for name in boombox-{export,record,tracks,info,orphans,import-file,import-ytdlp,convert,writesd,config}; do
    install -m 755 packaging/launch.sh "$out/bin/$name"
done
bash packaging/inventory.sh "$out" > "$scratch/files.json"
dirty=false
[[ -z $(git status --porcelain) ]] || dirty=true
/usr/bin/jq -n --slurpfile files "$scratch/files.json" --arg version "$version" --arg commit "$(git rev-parse HEAD)" \
    --arg sdk "$(xcrun --sdk macosx --show-sdk-version)" --arg swift "$(xcrun swiftc --version)" \
    --arg os "$(sw_vers -buildVersion)" --argjson dirty "$dirty" \
    '{product:"boombox-tools",version:$version,commit:$commit,dirty:$dirty,architecture:"arm64",minos:"27.0",sdk:$sdk,swift:$swift,os_build:$os,flags:["-swift-version","5","-O","-target","arm64-apple-macosx27.0"],signature:"ad-hoc",schemas:["1.0","2.0"],files:$files[0]}' > "$out/manifest.json"
mv "$out" "$dest"
