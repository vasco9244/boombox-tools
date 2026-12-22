#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
mkdir -p "$root/build/tests"
work=$(mktemp -d "$root/build/tests/album-reconciliation.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
ffmpeg -nostdin -v error -f lavfi -i 'sine=duration=1.25' -c:a alac "$work/sample.m4a"
# Compile the same selection code as the three helpers, replacing only their CLI entry point.
{
    cat "$root/tests/test_album_reconciliation.swift"
    echo
    cat "$root/src/common/logging.swift"
    echo
    cat "$root/src/common/selection.swift"
} > "$work/main.swift"
swiftc "$root/src/common/messages.swift" "$work/main.swift" "$root"/src/common/{collection_io,subprocess,album_reconciliation}.swift -o "$work/test"
"$work/test" "$work"
/usr/bin/osascript -l JavaScript "$root/tests/test_album_snapshot.js" "$root/src/album_snapshot.js"
