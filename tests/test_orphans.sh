#!/bin/bash
# Real Trash is opt-in and uses only freshly created fixtures, never a path from argv.
set -euo pipefail
[[ $# == 0 || ( $# == 1 && $1 == --real-trash ) ]] || exit 2
root=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$root"
mkdir -p build/tests
work=$(mktemp -d "$root/build/tests/orphans.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
swiftc src/common/messages.swift -parse-as-library -swift-version 5 src/common/{music_import,subprocess}.swift \
    src/orphan_{references,tree,diagnosis,log,report,trash}.swift tests/test_orphan_log.swift tests/test_orphans.swift -o "$work/regression"
"$work/regression" "$work" "$@"
if [[ $# == 0 ]]; then bash tests/benchmark_orphans.sh --check-batch; fi
