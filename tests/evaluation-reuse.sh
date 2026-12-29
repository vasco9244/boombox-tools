#!/bin/bash
# Synthetic tracks, private Music stand-in. Run after evaluation.sh.
set -euo pipefail
umask 077
b=$1
base=$2
[[ $b == /* && $base == /* && -x $base/tty && -f $base/passed ]]
"$b" --capabilities | jq -e '.fixtures and .internal' >/dev/null
t=$(mktemp -d "$base/reuse.XXXXXXXX")
echo "$t"
cd "$t"
export HOME=$PWD/home BOOMBOX_FIXTURE=$PWD/library XDG_CONFIG_HOME=$PWD/config XDG_CACHE_HOME=$PWD/cache
mkdir home library saved
echo synthetic >library/library-id
ffmpeg -nostdin -v error -f lavfi -i sine=f=680:d=0.5 -c:a alac library/local.m4a
ffmpeg -nostdin -v error -f lavfi -i sine=f=560:d=1 -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 library/take.m4a
echo '[{"kind":"playlist","name":"A","id":"a","tracks":[{"id":"one","title":"First","protected":true,"seconds":1}]}]' > library/catalog.json
"$base/tty" yes "$b" prepare A >prepare-a.log
"$b" config profile Lossless '{"formats":["alac"]}' --format json >profile.json
"$b" config default Lossless --format json >default.json
"$b" write A --output saved --format json >first.json
shasum -a 256 saved/A/*.m4a cache/boombox-tools/recordings/*.m4a library/local.m4a > original.sha256
mv library/take.m4a library/start.m4a
ffmpeg -nostdin -v error -f lavfi -i sine=f=750:d=180 -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 library/take.m4a
cat > library/catalog.json <<'EOF'
[{"kind":"playlist","name":"B","id":"b","tracks":[{"id":"two","title":"Added","protected":true,"seconds":180},{"id":"one","title":"Renamed","protected":true,"seconds":1},{"id":"two","title":"Again","protected":true,"seconds":180},{"id":"local","title":"Direct","file":"local.m4a","seconds":0.5}]}]
EOF
for cmd in tracks prepare write;do
    case "$cmd" in tracks) set -- ;; prepare) set -- --dry-run;; write) set -- --output saved --dry-run;; esac
    "$b" "$cmd" B "$@" --format json > "$cmd.json"
    jq -e '.selected==4 and .new_recording_count==1 and .recording_duration_seconds==180 and .total_duration_seconds==361.5' "$cmd.json"
done
"$base/tty" yes "$b" prepare B >prepare-b.log
"$b" tracks B --format json >after.json
jq -e '.new_recording_count==0 and .recording_duration_seconds==0 and .items[0].recording_id==.items[2].recording_id' after.json
"$b" write B --output saved --format json > saved.json
jq -e '.verified==4 and (.items|map(.operation)|unique)==["copy"]' saved.json
ffprobe -v error -show_entries format_tags -of json 'saved/B/002 Renamed.m4a' > tags.json
jq -e '.format.tags.title=="Renamed" and .format.tags.track=="2/4" and .format.tags.album=="B"' tags.json
for f in library/take.m4a 'saved/B/001 Added.m4a' 'saved/B/003 Again.m4a';do ffmpeg -v error -nostdin -i "$f" -map 0:a -c:a pcm_s32le -f hash -hash sha256 -; done |sort -u >pcm
[[ $(wc -l <pcm) -eq 1 ]]
shasum -a 256 -c original.sha256
echo alternate >library/library-id
"$b" tracks B --format json >alternate.json
jq -e '.new_recording_count==2 and .recording_duration_seconds==181' alternate.json
echo synthetic >library/library-id
"$b" tracks B --format json >restored.json
jq -e '.new_recording_count==0' restored.json
echo 'PASS playlist A/B, 4 positions, 1/180 -> 0/0, tags, PCM, independent library ID'
