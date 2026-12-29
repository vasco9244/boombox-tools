#!/bin/bash
# Run after evaluation.sh. Only generated sounds, only fixture CLI.
set -euo pipefail
umask 077
cli=$1
[[ $cli == /* && $2 == /* && -f $2/changed.json && -x $2/tty ]]
"$cli" --capabilities | jq -e '.fixtures==true' >/dev/null
cd "$2"
out=$PWD
export HOME="$out/home" BOOMBOX_FIXTURE="$out/music" XDG_CACHE_HOME="$out/scale-cache" XDG_CONFIG_HOME="$out/scale-config"
mkdir scale
cp music/catalog.json scale/baseline.json
trap 'cp scale/baseline.json music/catalog.json' EXIT
"$cli" config profile Portable '{"formats":["mp3","alac"],"preferred":"mp3","limits":{"mp3":{"max_bitrate":192}}}' --format json > scale/profile.json
"$cli" config default Portable --format json > scale/default.json
ffmpeg -v error -nostdin -f lavfi -i sine=frequency=390:duration=0.4 -c:a libmp3lame -b:a 320k music/fast.mp3
jq '[{kind:"playlist",name:"Scale",id:"200",tracks:[range(200) as $i |
   (if $i%4==0 then {id:"p",title:"Reuse",protected:true,seconds:0.4}
    elif $i%4==1 then {id:"fast",title:"High",file:"fast.mp3",seconds:0.4}
    else .[0].tracks[1] end)]}]' original.json > music/catalog.json
./tty yes "$cli" prepare Scale >scale/prepare.log
"$cli" write Scale --dry-run --output scale --format json >scale/plan.json
jq -e '.selected==200 and .new_recording_count==0 and ([.items[]|select(.action=="reuse")]|length)==50 and ([.items[]|select(.operation=="convert")]|length)==50' scale/plan.json
jq '.[0].tracks[199]={id:"bad",title:"Broken",file:"fast.mp3",seconds:0.4}' music/catalog.json > scale/fault.json
jq '.[0].tracks[199].file="bad.mp3"' scale/fault.json >scale/bad.json
echo invalid > music/bad.mp3
cp music/catalog.json scale/good.json
cp scale/bad.json music/catalog.json
if "$cli" write Scale --output scale --format json >scale/refusal.json; then exit 1; fi
jq -e '.status=="failed" and .selected==200 and .items[199].state=="unavailable"' scale/refusal.json
[[ ! -e scale/Scale ]]
cp scale/good.json music/catalog.json
"$cli" write Scale --output scale --events >scale/run.ndjson
jq -se '.[-1] | .status=="ok" and .verified==200 and .new==200 and (.items|length)==200' scale/run.ndjson
[[ $(find scale/Scale -type f -name '*.mp3'|wc -l) -eq 150 && $(find scale/Scale -type f -name '*.m4a'|wc -l) -eq 50 ]]
"$cli" write Scale --output scale --format json >scale/retry.json
jq -e '.verified==200 and .existing==200 and .new==0' scale/retry.json
echo 'PASS 200 tracks, one unavailable, readback and retry'
