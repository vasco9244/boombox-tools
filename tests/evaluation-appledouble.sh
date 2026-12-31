#!/bin/bash
# Only create ordinary synthetic files in a new test directory.
set -euo pipefail
umask 077
b=$1 root=$2
here=$(cd "$(dirname "$0")" && pwd -P)
[[ $b == /* && $root == /* && ! -e $root && ! -L $root ]]
"$b" --capabilities | jq -e '.fixtures and .internal and .version=="1.9.1-dev"' >/dev/null
mkdir "$root"
cd "$root"
mkdir home config cache music out
export HOME="$PWD/home" XDG_CONFIG_HOME="$PWD/config" XDG_CACHE_HOME="$PWD/cache" BOOMBOX_FIXTURE="$PWD/music"
echo synthetic >music/library-id
ffmpeg -nostdin -v error -f lavfi -i sine=duration=0.25 -c:a libmp3lame music/a.mp3
echo '[{"kind":"playlist","id":"10","name":"Mix","tracks":[{"id":"a","file":"a.mp3","title":"Tone","seconds":0.25}]}]' >music/catalog.json
"$b" config profile Player mp3 - album ascending --format json >profile
plan(){ "$b" write Mix --output "$PWD/out" --dry-run --format json; }
write(){ bash "$here/folder-client.sh" "$b" "$1" "$root/$2" Mix --output "$PWD/out"; }
# AppleDouble v2, one Finder Info entry at offset 38. No actual xattrs needed.
header(){ printf '\x00\x05\x16\x07\x00\x02\x00\x00Mac OS X        \x00\x01'; }
metadata(){
    header
    printf '\x00\x00\x00\x09\x00\x00\x00\x26\x00\x00\x00\x20'
    printf '%032d' 0
}
echo PDF >out/keep.pdf
metadata >out/._keep.pdf
mkdir out/old
cp music/a.mp3 out/old/tone.mp3
metadata >out/old/._tone.mp3
metadata >out/._old
echo user >out/._notes.pdf
header >out/._truncated.bin
{ header; printf '\x00\x00\x00\x09\xff\xff\xff\xff\x00\x00\x00\x20'; printf '%032d' 0; } >out/._invalid.bin
metadata >outside
ln -s "$PWD/outside" out/._link.txt
metadata >out/regular.dat
shasum -a 256 out/{keep.pdf,._*,regular.dat} out/old/{tone.mp3,._tone.mp3} outside music/a.mp3 >initial.sha
plan >before
jq -e '.empty.music==1 and .empty.folders==1 and .empty.other==6 and
       .managed.AppleDouble==3 and .empty.details=="BIN × 2, DAT × 1, PDF × 2, TXT × 1" and
       (.paths_to_remove|length)==8 and (.paths_to_remove|index("._keep.pdf"))==null' before
rc=0
write cancel cancelled || rc=$?
test "$rc" = 130
shasum -a 256 -c initial.sha
write add added
jq -e '.verified==1 and .new==1 and .managed.AppleDouble==3' added/result
shasum -a 256 -c initial.sha
plan >after
jq -e '.empty.music==2 and .empty.other==6 and .managed.AppleDouble==3 and .add.existing==1' after
write empty replaced
jq -se '.[1].deleted==10 and (.[1].managed_deleted_paths|sort)==["._keep.pdf","._old","old/._tone.mp3"] and .[1].verified==1 and (.[0].paths_to_remove|sort)==(.[1].deleted_paths|sort)' after replaced/result
test ! -e out/._notes.pdf
test ! -L out/._link.txt
cmp outside <(metadata)
plan >clean
jq -e '.empty.music==1 and .empty.other==0 and .empty.details==""' clean
echo PASS AppleDouble, lookalikes, exact inventory and folder actions
