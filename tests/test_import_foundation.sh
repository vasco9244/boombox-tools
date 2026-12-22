#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
mkdir -p "$root/build/tests"
work="$(mktemp -d "$root/build/tests/import-foundation.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
swiftc "$root/src/common/messages.swift" "$root/src/common/subprocess.swift" "$root/src/common/audio_conversion.swift" "$root/src/common/audio_verify.swift" "$root/src/common/music_import.swift" "$root/tests/test_import_foundation.swift" -o "$work/test"
"$work/test" "$work" "$(command -v ffmpeg)"
