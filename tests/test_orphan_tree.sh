#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
mkdir -p "$root/build/tests"
work=$(mktemp -d "$root/build/tests/orphan-tree.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
# Keep mount fault injection private to this fixture.
{ cat "$root/src/orphan_tree.swift"; echo; cat "$root/tests/test_orphan_tree.swift"; } > "$work/test.swift"
swiftc "$root/src/common/messages.swift" -swift-version 5 -parse-as-library "$work/test.swift" -o "$work/test"
"$work/test" "$work"
