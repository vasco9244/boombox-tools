#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/package-audio.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
swift -module-cache-path "$work/modules" "$root/tests/package_audio_fixture.swift" "$work"
"${BOOMBOX_TEST_PACKAGE:?}/bin/boombox-tracks" --self-test-catalog "$work" --format json --playlist Packages |
    jq -e '(.data.items|map([.title,.source_sample_rate_hz,.source_bit_depth,.source_sample_format])) ==
        [["Explicit",48000,24,"integer"],["Default",96000,24,"integer"],
         ["RateChanges",null,24,"integer"],["DepthChanges",null,null,"integer"],
         ["OtherCodec",null,null,null],["BadIndex",null,null,null],["WrongTrack",null,null,null],
         ["BadMap",null,null,null],["Traversal",null,null,null],["Symlink",null,null,null],["AmbiguousMaps",null,null,null]]' >/dev/null
echo 'PASS persisted rendition selection, partial consensus, malformed and unbound package metadata'
