#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd -P)
mkdir -p "$root/build/tests"
work=$(mktemp -d "$root/build/tests/event-card.XXXXXXXX")
trap 'rmdir "$work" 2>/dev/null || :' EXIT
bash "$root/tests/test_scrb2_image.sh" --events "${BOOMBOX_TEST_PACKAGE:-$root/build/dev-current}/bin/boombox-writesd" \
    "${BOOMBOX_EVIDENCE:-$work}/media"
