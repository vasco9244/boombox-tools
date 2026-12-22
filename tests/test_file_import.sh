#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
mkdir -p "$root/build/tests"
work="$(mktemp -d "$root/build/tests/file-import.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
swiftc "$root/src/common/messages.swift" "$root/src/common/subprocess.swift" "$root/src/common/audio_conversion.swift" "$root/src/common/audio_media.swift" "$root/src/common/audio_verify.swift" "$root/src/common/music_import.swift" "$root/src/import_file.swift" "$root/tests/test_file_import.swift" -o "$work/test"
"$work/test" "$work" "$(command -v ffmpeg)" "$(command -v ffprobe)" "$(command -v shasum)"
