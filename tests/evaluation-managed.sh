#!/bin/bash
# Two real tracks and interleaved, non-audio Music references. New roots only.
set -euo pipefail
umask 077
b=$1 log=$2 root=$3 sample=$4
[[ $b == /* && $root == /* && $log == /* && -f $sample ]]
"$b" --capabilities | jq -e '.fixtures and .internal' >/dev/null
mkdir "$log"
mkdir "$root"
mkdir "$log"/{home,cache,config} "$root"/{music,out}
export HOME="$log/home" XDG_CACHE_HOME="$log/cache" XDG_CONFIG_HOME="$log/config" BOOMBOX_FIXTURE="$root/music"
m=$BOOMBOX_FIXTURE out=$root/out
echo fixture >"$m/library-id"
echo keep >"$root/sibling"
ffmpeg -v error -f lavfi -i sine=d=2 -c:a flac "$m/a.flac"
ffmpeg -v error -f lavfi -i sine=d=2 -c:a libmp3lame "$m/b.mp3"
cat "$sample" >"$m/.DS_Store"
printf '\x00\x05\x16\x07\x00\x02\x00\x00Mac OS X        \x00\x01\x00\x00\x00\x09\x00\x00\x00\x26\x00\x00\x00\x20%032d' 0 >"$m/._b.mp3"
cat "$m/._b.mp3" >"$m/._note"
shasum -a 256 "$m"/{a.flac,b.mp3,.DS_Store,._note,._b.mp3} "$root/sibling" >"$log/original"
"$b" config profile Player mp3 - album ascending --format json >"$log/profile"
plan(){ "$b" write Mix --output "$out" --dry-run --format json; }
run(){ bash "$(dirname "$0")/folder-client.sh" "$b" "$1" "$log/$2" Mix --output "$out"; }
for group in songs finder sidecar audio both only; do
    jq -n --arg g "$group" '
      {id:"a",title:"First",file:"a.flac",seconds:2} as $a |
      {id:"b",title:"Second",file:"b.mp3",seconds:2} as $b |
      {id:"d",title:"Metadata",file:".DS_Store",seconds:90} as $d |
      {id:"n",title:"Finder",file:"._note",seconds:90} as $n |
      {id:"x",title:"Sidecar",file:"._b.mp3",seconds:90} as $x |
      [{kind:"playlist",id:"10",name:"Mix",tracks:({songs:[$a,$b],finder:[$d,$a,$b],sidecar:[$a,$n,$b],
        audio:[$a,$x,$b],both:[$d,$a,$x,$n,$b],only:[$d,$x,$n]}[$g])}]' >"$m/catalog.json"
    cp "$m/catalog.json" "$log/$group.json"
    if [[ $group == only ]];then
        rc=0
        "$b" write Mix --output "$out" --events --approval-events </dev/null >"$log/no-songs" || rc=$?
        echo "$rc" >"$log/no-songs.exit"
        [[ $rc != 0 ]]
        jq -se 'all(.[];.type!="approval") and .[-1].type=="result" and (.[-1].written//0)==0 and (.[-1].deleted//0)==0' "$log/no-songs"
        break
    fi
    "$b" tracks Mix --format json >"$log/$group.tracks"
    plan >"$log/$group.plan"
    jq -se 'all(.[];.selected==2 and .total_duration_seconds==4 and [.items[].id]==["a","b"]) and
      .[1].add.conversions==1 and .[1].plan_id==.[2].plan_id' "$log/$group.tracks" "$log/$group.plan" "$log/songs.plan"
    if [[ $group == both ]];then
        cat "$sample" >"$out/.DS_Store"
        echo user >"$out/.note"
        cat "$m/._note" >"$out/._test"
        shasum -a 256 "$out"/{.DS_Store,.note,._test} >"$log/keep"
        run add first
        run add retry
        shasum -a 256 -c "$log/keep"
        jq -se '.[0].new==2 and .[1].new==0 and .[1].existing==2 and all(.[];
            .choice_required and (has("managed")|not) and .verified==2)' "$log/first/result" "$log/retry/result"
        run empty replace
        jq -e '.verified==2 and .new==2 and (.deleted_paths|index(".DS_Store"))!=null and
           (.deleted_paths|length)==.deleted' "$log/replace/result"
        jq -r '.items[]|.sha256+"  "+.relative_path' "$log/replace/result" >"$log/readback"
    fi
done
(cd "$out";shasum -a 256 -c "$log/readback")
shasum -a 256 -c "$log/original"
# The exact Finder name is reserved. Malformed AppleDouble references stay visible.
jq '.[0].tracks=[.[0].tracks[0],.[0].tracks[1]]' "$log/finder.json" >"$m/catalog.json"
dd if=/dev/zero of="$m/.DS_Store" conv=notrunc bs=4 seek=1027 count=3 2>/dev/null
"$b" tracks Mix --format json >"$log/bad-finder"
jq -e '.selected==1' "$log/bad-finder"
for id in 8 9 10;do
    jq '.[0].tracks=.[0].tracks[:2]' "$log/sidecar.json" >"$m/catalog.json"
    printf "\\$(printf '%03o' "$id")\0\0\0\105\0\0\0\1" |dd of="$m/._note" conv=notrunc bs=1 seek=29 2>/dev/null
    "$b" tracks Mix --format json >"$log/bad-$id"
    jq -e '.selected==2' "$log/bad-$id"
    case $id in 8) n=16;;9) n=32;;10) n=4;;esac
    printf "\0\0\0\046\0\0\0\\$(printf '%03o' "$n")" |dd of="$m/._note" conv=notrunc bs=1 seek=30 2>/dev/null
    "$b" tracks Mix --format json >"$log/good-$id"
    jq -e '.selected==1' "$log/good-$id"
done
echo PASS managed metadata, empty selection, add, retry and replace
