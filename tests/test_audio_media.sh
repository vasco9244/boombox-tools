#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
mkdir -p "$root/build/tests"
work="$(mktemp -d "$root/build/tests/audio-media.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
swiftc "$root/src/common/messages.swift" "$root/src/common/subprocess.swift" "$root/src/common/audio_conversion.swift" "$root/src/common/audio_media.swift" "$root/tests/test_audio_media.swift" -o "$work/test"
"$work/test" "$(command -v ffmpeg)" "$(command -v ffprobe)" "$work"
