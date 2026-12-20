#!/bin/bash
# Explicit opt-in only. Two current snapshots by default, no Git history required.
set -euo pipefail
umask 077
usage() {
    echo 'Usage: compare_orphan_music.sh --read-only [--baseline REPO SHA]' >&2
    exit 2
}
[[ ${1:-} == --read-only ]] || usage
if [[ $# != 1 ]]; then
    [[ $# == 4 && $2 == --baseline && -d $3 && $4 =~ ^[0-9a-fA-F]{40}$ ]] || usage
    repo=$(cd -- "$3" && pwd -P)
    base=$4
    export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1
    [[ $(git -C "$repo" cat-file -t "$base") == commit ]] || usage
fi
cd "$(dirname "$0")/.."
before=$PWD/src/orphan_snapshot.js
if [[ $# == 4 ]]; then
    mkdir -p build/tests
    work=$(mktemp -d "$PWD/build/tests/orphan-music.XXXXXXXX")
    trap 'rm -rf -- "$work"' EXIT
    before=$work/before.js
    git -C "$repo" cat-file blob "$base:src/orphan_snapshot.js" > "$before"
fi
/usr/bin/osascript -l JavaScript tests/compare_orphan_music.js "$before" "$PWD/src/orphan_snapshot.js"
