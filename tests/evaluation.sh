#!/bin/bash
# Offline integration. Isolate every state root. Synthetic Music bridge only.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
here=$PWD/tests
cli=$1
out=$2
[[ $cli == /* && -x $cli && $out == /* && ! -e $out && ! -L $out ]]
"$cli" --capabilities | jq -e '.fixtures == true and .version=="1.9.0-dev" and (.operations|length)==6' >/dev/null
mkdir -m 700 "$out"
out=$(cd "$out" && pwd -P)
cd "$out"
export XDG_CONFIG_HOME="$out/config" XDG_CACHE_HOME="$out/cache" HOME="$out/home" BOOMBOX_FIXTURE="$out/music"
export CLANG_MODULE_CACHE_PATH="$out/modules" SWIFT_MODULECACHE_PATH="$out/modules"
mkdir home input music output alt
swiftc -module-cache-path "$here/../build/evaluation-modules" "$here/evaluation_terminal.swift" -o tty
echo test-library > music/library-id
printf '[]' > music/catalog.json
printf '%s\n' '{"id":"abc","extractor_key":"Mock","formats":[{"vcodec":"none","acodec":"aac","format_id":"a","abr":128}]}' > music/video.json
ok() { echo "PASS $1" | tee -a passed; }
run() { local id=$1; shift; "$cli" "$@" --format json > "$id.json" 2>"$id.stderr" || { cat "$id.json" "$id.stderr"; exit 1; }; jq -e '.status=="ok"' "$id.json" >/dev/null; }
bad() { local id=$1; shift; if "$cli" "$@" --format json > "$id.json" 2>"$id.stderr"; then echo "Unexpected success: $id" >&2; exit 1; fi; jq -e '.status=="failed" or .status=="partial"' "$id.json" >/dev/null; }
assert() { jq -e "$2" "$1.json" >/dev/null || { cat "$1.json"; exit 1; }; }
tone() { ffmpeg -v error -nostdin -f lavfi -i "sine=frequency=$1:duration=0.4:sample_rate=$2" "${@:3}"; }
tone 410 44100 -sample_fmt s16 -c:a flac -metadata title=First "input/01 テスト.flac"
tone 520 44100 -c:a libmp3lame -b:a 128k input/02.mp3
tone 630 96000 -sample_fmt s32 -bits_per_raw_sample 24 -c:a flac input/03.flac
mkdir input/sub
cp input/02.mp3 input/.hidden.mp3
cp input/03.flac input/sub/nested.flac
ln -s 03.flac input/link.flac
chmod 444 input/0*
chmod 555 input
shasum -a 256 input/*.* input/.hidden.mp3 input/sub/nested.flac > sources.sha256
run initial config
run plan import input --dry-run
assert plan '.planned==3'
run url import https://example.invalid/video --dry-run
assert url '.input_kind=="url" and .planned==1'
bad url_invalid import https://
bad scheme import file:///demo
bad wrong import input --best
bad missing import missing
bad double import input http://example.invalid
bad arg import
[[ ! -e config && ! -e cache && ! -e music/registered.json ]]
bad empty_library orphans music
assert empty_library '.message|contains("Empty library")'
ok import_preflight
run three import input
assert three '.imported==3 and .failed==0'
run again import input
assert again '.existing==3 and .imported==0'
cp input/03.flac ./-new.flac
"$cli" import --format json -- -new.flac > renamed.json
assert renamed '.existing==1'
shasum -a 256 -c sources.sha256
for n in 1 3; do
    file=$(jq -r ".[$((n-1))].location" music/registered.json)
    [[ $(ffprobe -v error -select_streams a:0 -show_entries stream=codec_name -of csv=p=0 "$file") == alac ]]
    for f in "input/0$n"*.flac "$file"; do
        ffmpeg -v error -i "$f" -map 0:a:0 -c:a pcm_s32le -f hash -hash sha256 -
    done | awk 'NR==1 {h=$0} END{exit !(NR==2 && h==$0)}'
done
ok read_only_import_and_duplicates
cat > music/catalog.json <<'JSON'
[{"kind":"playlist","name":"Mix","id":"10","tracks":[{"id":"1","title":"One","seconds":0.4},{"id":"2","title":"Two","seconds":0.4},{"id":"3","title":"Three","seconds":0.4}]},
 {"kind":"album","name":"Album","artist":"DJ","id":"11","tracks":[{"id":"3","title":"Three","seconds":0.4,"track":2},{"id":"2","title":"Two","seconds":0.4,"track":1}]},
 {"kind":"playlist","name":"Album","id":"12","tracks":[]},
 {"kind":"playlist","name":"11","id":"13","tracks":[{"id":"1","title":"One","seconds":0.4}]},
 {"kind":"playlist","name":"Repeat","id":"14","tracks":[{"id":"p","title":"Protected","protected":true,"seconds":180},{"id":"1","title":"One","seconds":0.4},{"id":"p","title":"Protected","protected":true,"seconds":180}]},
 {"kind":"album","name":"More","artist":"Group","id":"15","tracks":[{"id":"1","title":"One","track":1,"seconds":0.4}]}]
JSON
cp music/catalog.json combined.json
jq '.+[.[0]+{id:"same-name"}]' combined.json >music/catalog.json
bad two_lists tracks --playlist Mix
assert two_lists '.reason=="selection.ambiguous" and (.candidates|length)==2'
cp combined.json music/catalog.json
run list tracks list
bad ambiguous tracks Album
assert ambiguous '.reason=="selection.ambiguous" and (.candidates|length)==2'
run literal tracks 11
assert literal '.items[0].collection.id=="13"'
run info tracks info --album-id 11 --items 1
assert info '.audio.codec=="mp3"'
bad both tracks --album Album Mix
bad path tracks "$out/input"
bad folder prepare --folder input
bad from_path write ./input --output output
bad missing_profile write Mix --output output
bad removed write Mix --copy-only
bad noTTY orphans --trash music
bad batch orphans --trash --batch music
"$cli" orphans --help > orphans.help
if grep -q -- '--batch' orphans.help; then exit 1; fi
bad protect_work orphans "$out/cache/boombox-tools/work"
for op in tracks prepare write; do
    bad "path_$op" "$op" "$out/input"
    bad "selector_$op" "$op" --folder input
    bad "unknown_$op" "$op" --selection "no-such-selector"
done
[[ ! -e config ]]
# File Imports is itself a protected directory. Verify each registered
# identity separately via hard links in an ordinary synthetic directory.
mkdir music/Leftover music/Current
for n in 0 1 2; do
    source_file=$(jq -er ".[$n].location" music/registered.json)
    ln "$source_file" music/Current/
done
cp input/02.mp3 music/Leftover/orphan.mp3
shasum -a 256 music/Leftover/orphan.mp3 music/registered.json > diag.sha256
run diagnosis orphans music
assert diagnosis '.busy>=3 and ([.candidates[]|select(.folder==false)]|length)==1 and
    any(.candidates[];.reason=="audio.unreferenced" and (.path|endswith("/Leftover/orphan.mp3"))) and
    any(.candidates[];.reason=="folder.requires_moves" and (.path|endswith("/Leftover")) and (.requires|length)==1)'
bad refuse_trash orphans --trash music
shasum -a 256 -c diag.sha256
for link in music/Current/*; do unlink "$link"; done
rmdir music/Current
ok read_only_diagnosis
ok selection_guards
run selected tracks select Mix --items 1,2
id=$(jq -er '.selection_id' selected.json)
run replay tracks --selection "$id"
run named tracks Mix --items 1,2
for n in selected replay named; do jq -S .items "$n.json" >"$n.items"; done
cmp selected.items replay.items
cmp selected.items named.items
run prep prepare --selection "$id"
assert prep '.selected==2 and .new_recording_count==0'
run car config profile Car '{"formats":["mp3"],"max_bitrate":192}'
run default config default Car
bad incorrect write Mix --profile Missing --output output
bad empty write Mix --output ''
bad duplicate write Mix --output output --output alt
bad fallback write Mix --output missing
bad implicit write Mix
bad conflict write Mix --output output --volume Dummy
run dry write Mix --items 1-2 --output output --dry-run
assert dry '.items|map(.operation)==["convert","copy"]'
[[ $(jq -r .selection_id dry.json) == "$id" && -z $(ls -A output) ]]
printf 'keep' > output/old.mp3
run first write Mix --items 1,2 --output output
assert first '.new==2 and .verified==2 and .existing==0 and .mode=="folder"'
run second write --selection "$id" --output output
assert second '.new==0 and .verified==2 and .existing==2 and (.items|length)==2'
[[ $(cat output/old.mp3) == keep ]]
"$cli" write --selection "$id" --output output --events > events.ndjson
jq -se '([.[].run_id]|unique|length)==1 and ([.[]|select(.type=="result")]|length)==1 and .[-1].verified==2' events.ndjson >/dev/null
ok direct_write_and_retry
cp music/catalog.json original.json
jq '.[0].tracks |= reverse' original.json > music/catalog.json
bad stale prepare --selection "$id"
cp original.json music/catalog.json
mkdir alt/Mix
echo other > "alt/Mix/002 Two.mp3"
bad existing write --selection "$id" --output alt
[[ ! -f "alt/Mix/001 One.mp3" && $(cat 'alt/Mix/002 Two.mp3') == other ]]
ok stale_and_conflict
run high config profile Hi '{"formats":["mp3","flac","alac"],"preferred":"flac","limits":{"alac":{"max_sample_rate":48000,"max_bit_depth":16},"flac":{"max_sample_rate":48000,"max_bit_depth":16}}}'
run albums write --album-id 11 --album-id 15 --profile Hi --output alt
assert albums '.items|map(.operation)==["copy","convert","copy"] and .[1].output_audio.bit_depth==16 and .[1].output_audio.sample_rate==48000'
# No marker at registration or delivery. Verify both audio passthrough
# after a tag update and a whole-file copy when all tags already match.
registered=$(jq -er '.[1].location' music/registered.json)
delivery='alt/DJ - Album/001 Two.mp3'
ffprobe -v error -show_format -of json "$registered" | jq -e '.format.tags.comment==null'
ffprobe -v error -show_format -of json "$delivery" | jq -e '.format.tags.comment==null'
packets() { ffmpeg -nostdin -v error -i "$1" -map 0:a:0 -c:a copy -f hash -hash sha256 -; }
packets "$registered" >registered.packets
packets "$delivery" >delivery.packets
cmp registered.packets delivery.packets
ffmpeg -v error -nostdin -i input/02.mp3 -c copy -metadata title=Two -metadata artist=DJ \
    -metadata album_artist=DJ -metadata album=Album -metadata track=1 music/plain.mp3
jq '.[1].tracks[1].file="plain.mp3"' original.json >music/catalog.json
mkdir unmarked
run plain write --album-id 11 --profile Hi --output unmarked
cmp music/plain.mp3 'unmarked/DJ - Album/001 Two.mp3'
cp original.json music/catalog.json
run shuffled config profile Random '{"formats":["mp3"],"order":"shuffle"}'
run preview write Mix --profile Random --output alt --dry-run
run random write Mix --profile Random --output alt --seed "$(jq -r .seed preview.json)"
diff <(jq '.items|map(.relative_path)' preview.json) <(jq '.items|map(.relative_path)' random.json)
tone 720 96000 -ac 6 -sample_fmt s32 -bits_per_raw_sample 24 -c:a flac music/multi.flac
jq '.+[{kind:"album",id:"99",name:"Multi",artist:"Synthetic",tracks:[{id:"surround",file:"multi.flac",title:"Six",track:1,seconds:0.4}]}]' original.json > music/catalog.json
run limits config profile Stereo '{"formats":["flac"],"max_sample_rate":48000,"max_bit_depth":16,"max_channels":2}'
run surround write Multi --profile Stereo --output alt
assert surround '.items[0] | .input_audio.channels==6 and .input_audio.bit_depth==24 and .output_audio.channels==2 and .output_audio.bit_depth==16 and .output_audio.sample_rate==48000'
cp original.json music/catalog.json
ok profiles_and_layout
db=cache/boombox-tools/cache.sqlite3
test "$(sqlite3 "$db" "SELECT count(*) FROM sqlite_master WHERE name='takes'")" = 0
cp "$db" before-sample.sqlite3
run repeat tracks Repeat
assert repeat '.selected==3 and .new_recording_count==1 and .recording_duration_seconds==180'
run preview_record prepare Repeat --dry-run
run preview_write write Repeat --output alt --dry-run
assert preview_record '.new_recording_count==1'
assert preview_write '.new_recording_count==1'
bad noninteractive prepare Repeat
cmp before-sample.sqlite3 "$db"
tone 550 48000 -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 music/take.m4a
if ./tty no "$cli" prepare Repeat >cancel.log; then exit 1; fi
grep -q Cancelled cancel.log
cmp before-sample.sqlite3 "$db"
./tty yes "$cli" prepare Repeat >take.log
diff <(sqlite3 before-sample.sqlite3 'SELECT * FROM imports ORDER BY input_key') <(sqlite3 "$db" 'SELECT * FROM imports ORDER BY input_key')
test "$(sqlite3 "$db" 'SELECT count(*) FROM takes')" = 1
run hit tracks Repeat
assert hit '.new_recording_count==0 and .items[0].action=="reuse" and .items[2].recording_id==.items[0].recording_id'
run test_only prepare Repeat --test 5 --dry-run
assert test_only '.sample_only and .recording_duration_seconds==5'
run rerecord prepare Repeat --items 3 --rerecord --dry-run
assert rerecord '.new_recording_count==0 and .reuse_count==1 and .selected==1'
run recovered prepare --resume "$(jq -er .run_id prep.json)"
assert recovered '.selected==2 and .new_recording_count==0'
XDG_CACHE_HOME="$out/other-cache" bad wrong_root prepare --resume "$(jq -er .run_id prep.json)"
run reused write Repeat --output alt
assert reused '.new==3'
jq '.[4].tracks[0].start=10' original.json > music/catalog.json
run changed tracks Repeat
assert changed '.new_recording_count==1 and .recording_duration_seconds==170'
cp original.json music/catalog.json
mv cache/boombox-tools/cache.sqlite3 cache/index
run lost tracks Repeat
assert lost '.new_recording_count==null and .items[0].action=="review"'
mv cache/index cache/boombox-tools/cache.sqlite3
printf damage >> cache/boombox-tools/recordings/*.m4a
bad corrupt prepare Repeat
ok cache_reuse_and_damage
mkdir -p legacy/boombox-tools
legacy="$out/legacy/boombox-tools/config.json"
echo '{"schema_version":1,"default_profile":"Old","profiles":{"Old":{"format":"mp3","copy_only":true,"channels":"exclude","order":"descending","max_bitrate":192}}}' > "$legacy"
cp "$legacy" baseline.json
XDG_CONFIG_HOME="$out/legacy" run old config
assert old '.migration_pending and (.configuration.profiles.Old|.formats==[] and .needs_review and .order=="descending")'
cmp "$legacy" baseline.json
XDG_CONFIG_HOME="$out/legacy" bad unresolved write Mix --output alt
XDG_CONFIG_HOME="$out/legacy" run migrated config migrate
jq -e '.schema_version==2 and .profiles.Old.max_bitrate==192' "$legacy" >/dev/null
ok migration
shasum -a 256 -c sources.sha256
echo 'PASS evaluation CLI'
