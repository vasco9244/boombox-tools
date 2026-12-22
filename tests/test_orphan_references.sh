#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/tests
work=$(mktemp -d "$PWD/build/tests/orphan-references.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
bridge="$PWD/src/orphan_snapshot.js"
if [[ -n ${BOOMBOX_TEST_PACKAGE:-} ]]; then
    installed="$BOOMBOX_TEST_PACKAGE/Helpers/MusicOrphans.app/Contents/Resources/orphan_snapshot.js"
    cmp "$bridge" "$installed"
    bridge=$installed
fi
/usr/bin/osascript -l JavaScript tests/test_orphan_snapshot_changes.js "$bridge"
/usr/bin/osascript -l JavaScript tests/test_orphan_references.js "$bridge" > "$work/cases.json"
swiftc src/common/messages.swift -swift-version 5 -parse-as-library src/common/subprocess.swift src/orphan_references.swift tests/test_orphan_references.swift -o "$work/test"
"$work/test" "$work/cases.json"
