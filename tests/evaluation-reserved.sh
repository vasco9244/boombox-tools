#!/bin/bash
set -euo pipefail
umask 077
b=$1 root=$2 sample=$3
[[ $root == /* && $b == /* && ! -e $root && -f $sample ]]
"$b" --capabilities | jq -e '.internal and .fixtures' >/dev/null
mkdir "$root";cd "$root";mkdir home config cache music
export HOME="$PWD/home" XDG_CONFIG_HOME="$PWD/config" XDG_CACHE_HOME="$PWD/cache" BOOMBOX_FIXTURE="$PWD/music"
echo synthetic > music/library-id
ffmpeg -v error -f lavfi -i sine=d=2 -c:a libmp3lame music/.DS_Store.mp3
cp music/.DS_Store.mp3 music/._User.mp3
"$b" config profile Player mp3 - album ascending --format json >profile
for c in normal empty text reference unallocated overlap broken audio;do
 mkdir "$c" "$c/out"
 f=music/.DS_Store
 cat "$sample" >"$f"
 case "$c" in
 empty) : >"$f";;
 text) echo USER >"$f";;
 audio) cat music/.DS_Store.mp3 >"$f";;
 reference) printf '\0\0\0\3' |dd of="$f" bs=1 seek=68 conv=notrunc 2>/dev/null;;
 unallocated|overlap|broken)
  off=4116; val=0
  if [[ $c == overlap ]];then val=105;fi
  if [[ $c == broken ]];then off=4112;fi
  printf "\\0\\0\\0\\${val}" |dd of="$f" bs=1 seek=$off conv=notrunc 2>/dev/null;;
 esac
 shasum -a 256 "$f" music/.DS_Store.mp3 music/._User.mp3 >"$c/before"
 echo '[{"id":"10","kind":"playlist","name":"Mix","tracks":[{"id":"x","title":"Meta","seconds":2,"file":".DS_Store"},{"id":"a","title":"Tone","seconds":2,"file":".DS_Store.mp3"}]}]' >music/catalog.json
 "$b" tracks Mix --format json >"$c/tracks"
 "$b" write Mix --output "$PWD/$c/out" --dry-run --format json >"$c/plan"

 "$b" write Mix --output "$PWD/$c/out" --format json >"$c/write"
 jq -se 'all(.[];.selected==1 and .total_duration_seconds==2) and .[2].verified==1' "$c/tracks" "$c/plan" "$c/write"
 jq '.[0].tracks|= .[:1]' music/catalog.json >tmp;mv tmp music/catalog.json
 rc=0;"$b" write Mix --output "$PWD/$c/out" --events --approval-events </dev/null >"$c/only" || rc=$?
 [[ $rc == 1 ]]
 jq -se 'all(.[];.type!="approval") and .[-1].reason=="selection.empty" and (.[-1].deleted//0)==0 and (.[-1].written//0)==0' "$c/only"
 jq -r '.items[]|.sha256+"  "+.relative_path' "$c/write" >"$c/read"
 (cd "$c/out";shasum -a 256 -c ../read)
 shasum -a 256 -c "$c/before"
done
jq '.[0].tracks=[{id:"a",title:"User",file:"._User.mp3",seconds:2},{id:"b",title:"Tone",file:".DS_Store.mp3",seconds:2}]' music/catalog.json >tmp;mv tmp music/catalog.json
mkdir pair
"$b" write Mix --output "$PWD/pair" --format json >user
jq -e '.verified==2 and .selected==2' user
# Lowercase spelling is not the reserved name (even on case-insensitive APFS).
jq '.[0].tracks[0].file=".ds_store"' music/catalog.json >tmp;mv tmp music/catalog.json
"$b" tracks Mix --format json >lower
jq -e '.selected==2' lower
