#!/bin/bash
# Paths inside the product are ASCII and fixed by the build, independent of the install path.
set -euo pipefail
export LC_ALL=C
cd "$1"
find . ! -type d ! -type f -print | grep -q . && { echo 'Unexpected package entry' >&2; exit 1; }
find . -type f ! -path ./manifest.json -print | sort | while IFS= read -r f; do
    [[ $f =~ ^\./[a-zA-Z0-9_./-]+$ && $f != *..* ]] || exit 1
    hash=$(/usr/bin/shasum -a 256 < "$f")
    /usr/bin/jq -nc --arg path "${f#./}" --arg hash "${hash%% *}" --arg mode "$(stat -f %Lp "$f")" '{path:$path,sha256:$hash,mode:$mode}'
done | /usr/bin/jq -s .
