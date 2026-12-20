#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd -P)"
/usr/bin/osascript -l JavaScript "$root/tests/test_music_bridge.js" "$root/src/music_import_bridge.js"
