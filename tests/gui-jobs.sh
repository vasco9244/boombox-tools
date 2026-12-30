#!/bin/bash
# History reads must never create or normalize an owner's settings.
set -euo pipefail
umask 077
b=$1
[[ $2 == /* && ! -e $2 && ! -L $2 ]]
"$b" --capabilities | jq -e '.fixtures' >/dev/null
mkdir "$2"
cd "$2"
export HOME="$PWD" XDG_CONFIG_HOME="$PWD/config" XDG_CACHE_HOME="$PWD/cache"
"$b" config jobs --events >empty.ndjson
test ! -e config && test ! -e cache || exit 1
jq -se '.[-1].jobs==[] and .[-1].configuration==null' empty.ndjson
mkdir -p config/boombox-tools
f=config/boombox-tools/config.json
echo '{"schema_version":1,"default_profile":"A","profiles":{"A":{"format":"mp3"}}}' >"$f"
for i in before after; do
    if [[ $i = after ]]; then "$b" config jobs --events >legacy.ndjson; fi
    find config -type f -exec shasum -a 256 {} + >"$i.sha256"
    stat -f "%i:%m:%z" "$f" >>"$i.sha256"
done
cmp before.sha256 after.sha256
jq -se '.[-1].jobs==[]' legacy.ndjson
echo 'PASS empty and legacy settings unchanged'
