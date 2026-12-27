#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
[[ $# == 0 || ( $# == 1 && $1 == --without-adts ) ]] || exit 1
mkdir -p "$root/build/tests"
work=$(mktemp -d "$root/build/tests/orphan-tree.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
# Keep mount fault injection private to this fixture.
{ cat "$root/src/orphan_tree.swift"; echo; cat "$root/tests/test_orphan_tree.swift"; } > "$work/test.swift"
swiftc "$root/src/common/messages.swift" -swift-version 5 -parse-as-library "$work/test.swift" -o "$work/test"
"$work/test" "$work" "$@"
if [[ ${1:-} == --without-adts ]]; then
    touch "${BOOMBOX_PARTIAL_DONE:?}"
    exit 77
fi
