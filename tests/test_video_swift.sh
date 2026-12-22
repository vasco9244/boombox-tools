#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
mkdir -p "$root/build/tests"
work="$(mktemp -d "$root/build/tests/video-swift.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
swiftc "$root/src/common/messages.swift" "$root/src/common/subprocess.swift" "$root/src/video_artwork.swift" "$root/src/common/audio_conversion.swift" "$root/src/common/audio_media.swift" "$root/src/common/audio_verify.swift" "$root/src/common/music_import.swift" "$root/src/import_file.swift" "$root/src/video_import_policy.swift" "$root/src/video_audio.swift" "$root/tests/test_video_swift.swift" -o "$work/test"
"$work/test" "$work" "$(command -v ffmpeg)" "$(command -v ffprobe)"
# The video importer owns the lossless M4A remux. Check compressed packets too.
packet_hashes() {
    ffprobe -v error -select_streams a:0 -show_packets -show_data_hash sha256 -show_entries packet=data_hash -of csv=p=0 "$1"
}
check_remux() {
    packet_hashes "$work/$1" > "$work/source.hash"
    packet_hashes "$work/$2/ready.m4a" > "$work/result.hash"
    [[ -s "$work/source.hash" ]]
    cmp "$work/source.hash" "$work/result.hash"
    printf 'PASS %s remux packet identity\n' "$2"
}
check_remux aac.m4a work-aac
check_remux aac.m4a work-best-aac
check_remux original.m4a work-best-alac
check_remux fragmented.mp4 work-fragmented
