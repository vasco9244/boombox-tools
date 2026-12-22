#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
mkdir -p "$root/build/tests"
work="$(mktemp -d "$root/build/tests/audio-swift.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
ffmpeg="$(command -v ffmpeg)"
swiftc "$root/src/common/messages.swift" "$root/src/common/subprocess.swift" "$root/src/common/audio_conversion.swift" "$root/tests/test_audio_conversion.swift" -o "$work/test"
"$work/test" "$ffmpeg" "$work"
