#!/bin/bash
# Private 1.9 CLI. The fixture executable is built separately and never installed.
set -euo pipefail
cd "$(dirname "$0")/.."
case "$1" in /*) out=$1 ;; *) echo "Use an absolute build directory." >&2; exit 2;; esac
mode=()
case "${2:-}" in --fixtures) mode=(-D EVALUATION_FIXTURES);; "") ;; *) exit 2;; esac
test ! -e "$out" || { echo "Build directory already exists" >&2; exit 1; }
mkdir -p "$out"/{bin,Resources}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
rev=$(git rev-parse HEAD)
if [[ -n $(git status --porcelain --untracked-files=normal) ]]; then rev=$rev-dirty; fi
printf 'let buildCommit = "%s"\n' "$rev" >"$tmp/Version.swift"
{ printf 'import Foundation\nimport iTunesLibrary\nimport Darwin\n'; cat src/common/{logging,selection}.swift; } >"$tmp/Selection.swift"
cp src/{album_snapshot,orphan_snapshot}.js src/evaluation/music_import_bridge.js "$out/Resources/"
cp src/record.swift "$tmp/main.swift"
sources=(src/orphan_{references,tree,diagnosis,log,report,trash}.swift src/evaluation/*.swift "$tmp"/*.swift
    src/common/{collection_io,media_protection,album_reconciliation,export_planning,subprocess,messages,events,selection_events,playlist_output,cover,preferences,compilation_flag,compilation,audio_conversion,audio_media,audio_verify,music_import}.swift
    src/{import_file,video_artwork,video_audio,video_download,video_import,video_import_policy,source_format,package_audio}.swift)
mkdir -p build/evaluation-modules
xcrun swiftc -module-cache-path "$PWD/build/evaluation-modules" -swift-version 5 -D BOOMBOX_UNIFIED -target arm64-apple-macosx27.3.1 -j 6 ${mode[@]+"${mode[@]}"} \
    "${sources[@]}" -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker packaging/evaluation.plist -o "$out/bin/boombox"
codesign --force --sign - "$out/bin/boombox"
codesign --verify --strict "$out/bin/boombox"
"$out/bin/boombox" --version
