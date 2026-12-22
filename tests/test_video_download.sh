#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
mkdir -p "$root/build/tests"
work="$(mktemp -d "$root/build/tests/video-download.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
swiftc "$root/src/common/messages.swift" "$root/src/common/subprocess.swift" "$root/src/video_artwork.swift" "$root/src/common/music_import.swift" "$root/src/video_download.swift" "$root/tests/test_video_download.swift" -o "$work/test"
"$work/test" "$work" "$(command -v ffmpeg)"
