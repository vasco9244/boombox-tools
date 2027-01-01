#!/bin/bash
# Run both spellings against one fresh fixture. Preserve SQLite NOFOLLOW.
set -euo pipefail
umask 077
b=$1 root=$2
[[ $root == /private/tmp/* && ! -e $root && ! -L $root && $b == /* ]]
"$b" --capabilities | jq -e '.internal and .fixtures'
here=$(cd "$(dirname "$0")" && pwd -P)
mkdir "$root"
for name in physical system;do
 p=$root/$name
 [[ $name == physical ]] || p=${p#/private}
 bash "$here/evaluation-history.sh" "$b" "$p-import" >"$p.history"
 bash "$here/evaluation-recording-store.sh" "$b" "$p-record" >"$p.takes"
 echo "$name PASS"
done
mkdir "$root/foreign" "$root/music"
ln -s "$root/foreign" "$root/userLink"
export XDG_CACHE_HOME="${root#/private}/userLink" XDG_CONFIG_HOME="$root/config" HOME="$root" BOOMBOX_FIXTURE="$root/music"
echo test >"$root/music/library-id"
echo '[]' >"$root/music/catalog.json"
ffmpeg -nostdin -v error -f lavfi -i sine=d=1 "$root/test.flac"
if "$b" import "$root/test.flac" --format json >"$root/blocked"; then exit 1; fi
[[ -z $(ls -A "$root/foreign") ]]
echo "PASS user link refused"
