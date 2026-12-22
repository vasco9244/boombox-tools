#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
mkdir -p "$root/build/tests"
work="$(mktemp -d "$root/build/tests/video-lifecycle.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
swiftc "$root/src/common/messages.swift" "$root/src/common/subprocess.swift" "$root/src/video_artwork.swift" "$root/src/common/music_import.swift" "$root/src/video_import_policy.swift" "$root/src/video_download.swift" "$root/src/video_import.swift" "$root/tests/test_video_lifecycle.swift" -o "$work/test"
"$work/test" "$work"
