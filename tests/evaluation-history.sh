#!/bin/bash
# Offline integration of actual SQLite + audio + simulated Music.
set -euo pipefail
umask 077
b=$1
[[ $b == /* && $2 == /* && ! -e $2 && ! -L $2 ]] || exit 2
"$b" --capabilities | jq -e '.internal and .fixtures and .version=="1.9.0-dev"' >/dev/null
mkdir "$2"; cd "$2"
export HOME=$PWD/home BOOMBOX_FIXTURE=$PWD/lib XDG_CONFIG_HOME=$PWD/config XDG_CACHE_HOME=$PWD/cache
mkdir home lib input
printf A >lib/library-id
echo '[]' >lib/catalog.json
db=cache/boombox-tools/cache.sqlite3
sql() { sqlite3 "$db" "$1"; }
count() { test "$(sql 'select count(*) from imports')" = "$1"; }
run() {
    local id=$1 want=$2 status=0
    shift 2
    "$b" import "$@" --events >"$id.events" 2>"$id.err" || status=$?
    echo "$status" >"$id.rc"
    test "$status" = "$want"
    jq -se --argjson rc "$want" '([.[]|select(.type=="result")]|length)==1 and .[-1].type=="result" and
        .[-1].status==(if $rc==0 then "ok" else "failed" end)' "$id.events" >/dev/null
}
check() { jq -se ".[-1] | $2" "$1.events" >/dev/null; }
ffmpeg -v error -nostdin -f lavfi -i sine=f=411:d=1 -c:a flac -metadata comment=Note input/a.flac
ffmpeg -v error -nostdin -f lavfi -i sine=f=499:d=1 -c:a libmp3lame -metadata comment=Note input/b.mp3
ffmpeg -v error -nostdin -f lavfi -i sine=f=501:d=1 -c:a aac -metadata comment=Note lib/video.m4a
echo '{"id":"test:1","extractor_key":"Site","title":"Demo","formats":[{"vcodec":"none","acodec":"aac","format_id":"a","abr":128}]}' >lib/video.json
url=https://example.invalid/watch/1
chmod 400 input/* lib/video.*
shasum -a 256 input/* lib/video.* >input.sha
run plan 0 input --dry-run
check plan '.planned==2'
run urlplan 0 "$url" --dry-run
test ! -e cache; test ! -e config; test ! -e lib/registered.json
mkdir -p cache/boombox-tools
sql 'CREATE TABLE takes(id TEXT PRIMARY KEY,file TEXT,hash TEXT,store TEXT,inode TEXT,verified INTEGER);INSERT INTO takes VALUES("k","f","h","s","i",1);'
sql 'select * from takes' >take.before
cp "$db" old
run oldplan 0 input --dry-run
cmp old "$db"
test "$(ls -A cache/boombox-tools)" = cache.sqlite3
# Import must not require the configured external recording directory.
mkdir recordings
"$b" config set recording_cache_dir "$PWD/recordings" --format json >ssd
mv recordings disconnected
run first 0 input
check first '.imported==2'
run video 0 "$url"
check video '.imported==1'
count 3
sql 'select * from takes' >take.after
cmp take.before take.after
test "$(sql 'select group_concat(name) from pragma_table_info("imports")')" = library_id,kind,input_key,track_id,registered_at
test "$(sql 'select count(*) from imports where library_id="A" and registered_at>0')" = 3
test "$(sql 'select input_key from imports where kind="url"')" = site:test:1
for f in input/*; do shasum -a 256 "$f" | cut -d' ' -f1; done | sort >keys
sql 'select input_key from imports where kind="file" order by input_key' | diff keys -
sql 'select track_id from imports order by track_id' | diff <(jq -r '.[].id' lib/registered.json) -
jq -e 'length==3 and all(.[];keys==["id","location","title"])' lib/registered.json >/dev/null
for i in 0 1 2; do
    file=$(jq -er ".[$i].location" lib/registered.json)
    ffprobe -v error -show_format -of json "$file" >"$i.probe"
    jq -e '.format.tags.comment=="Note" and (.format.tags|tostring|contains("boombox-tools:")|not)' "$i.probe" >/dev/null
done
mv lib/video.m4a held
run urlretry 0 "$url" --best
check urlretry '.existing==1'
mv held lib/video.m4a
cp input/a.flac renamed.flac
run folder 0 input
check folder '.existing==2'
run renamed 0 renamed.flac
check renamed '.existing==1'
cp "$db" snapshot
run retryplan 0 input --dry-run
check retryplan '.existing==2'
cmp snapshot "$db"
test "$(find cache/boombox-tools -name 'cache.sqlite3*' | wc -l)" -eq 1
ffmpeg -v error -nostdin -i input/a.flac -map 0 -c copy -metadata title=Delta change.flac
run changed 0 change.flac
check changed '.imported==1'
printf B >lib/library-id
run other 0 renamed.flac
check other '.imported==1'
count 5
printf A >lib/library-id
echo PASS read-only planning, migration, identifiers, URL without audio, library isolation
first=$(jq -er '.[0].location' lib/registered.json)
mv "$first" intact
run absent 1 renamed.flac
: >"$first"
run empty 1 renamed.flac
printf bad >"$first"
run corrupt 1 renamed.flac
mv intact "$first"
cp lib/registered.json known
printf 'not-json' >lib/registered.json
run query 1 renamed.flac
jq '.[1:]' known >lib/registered.json
run deleted 0 renamed.flac
check deleted '.imported==1'
count 5
test "$(sql "select track_id from imports where library_id='A' and input_key='$(shasum -a 256 renamed.flac |cut -d' ' -f1)'")" = "$(jq -r '.[-1].id' lib/registered.json)"
run again 0 renamed.flac
check again '.existing==1'
echo PASS missing, empty, corrupt, unavailable and deleted
test ! -e recordings
test ! -e cache/boombox-tools/recordings
sql 'select * from imports order by 1,2,3' >history.before
sql 'delete from takes'
run aftercleanup 0 input
check aftercleanup '.existing==2'
sql 'select * from imports order by 1,2,3' | diff history.before -
cp lib/registered.json stable
mv "$db" loss
run planloss 0 input --dry-run
check planloss '.planned==2'
test ! -e "$db"
printf not-a-db >"$db"
run broken 1 input
run brokenplan 1 input --dry-run
mv "$db" broken
ln -s "$PWD/loss" "$db"
run linked 1 input
unlink "$db"
cp loss "$db"
chmod 000 "$db"
run denied 1 input
chmod 600 "$db"
cmp stable lib/registered.json
# Hold a real SQLite write lock while the CLI is running.
sqlite3 "$db" <<SQL
BEGIN EXCLUSIVE;
.shell "$b" import input --dry-run --events >busy.events 2>busy.err || echo refused >busy.rc
ROLLBACK;
SQL
test -s busy.rc
jq -se '.[-1].status=="failed"' busy.events >/dev/null
cmp stable lib/registered.json
echo PASS lost, corrupt, linked, locked and unreadable history, recording cleanup
# Simulate the exact post-add failure. Keep the actual registration.
ffmpeg -v error -nostdin -i input/a.flac -c copy -metadata title=Other another.flac
sql "CREATE TRIGGER reject BEFORE INSERT ON imports BEGIN SELECT RAISE(ABORT,'injected'); END;"
run delayed 1 another.flac
check delayed '.items[0].reason|contains("Registered in Music") and contains("duplicate")'
test "$(jq length lib/registered.json)" -eq "$(($(jq length stable)+1))"
test -s "$(jq -r '.[-1].location' lib/registered.json)"
count 5
sql 'DROP TRIGGER reject'
echo PASS registered without history surfaced
mv "$db" backup
run fresh 0 input/a.flac
check fresh '.imported==1'
count 1
before=$(jq length lib/registered.json)
"$b" import input/b.mp3 --events >left.events 2>left.err & left=$!
"$b" import input/b.mp3 --events >right.events 2>right.err & right=$!
l=0; r=0; wait "$left" || l=$?; wait "$right" || r=$?
echo "$l $r" >parallel.rc
test "$((l*r))" = 0
test "$(jq length lib/registered.json)" -eq "$((before+1))"
count 2
jq -s -e '[.[]|select(.type=="result")]|length==2 and (map(.imported//0)|add)==1' left.events right.events >/dev/null
# A signal before confirmation must not manufacture a row.
cp lib/registered.json prior
"$b" import another.flac --events >cancel.events 2>cancel.err & pid=$!
for ((n=0;n<1000;n++)); do if grep -q '"type":"start"' cancel.events 2>/dev/null; then break; fi; sleep 0.01; done
kill -TERM "$pid"
rc=0; wait "$pid" || rc=$?
test "$rc" = 130
jq -se '.[-1].status=="cancelled"' cancel.events >/dev/null
cmp prior lib/registered.json
count 2
sql 'pragma integrity_check' | grep -qx ok
shasum -a 256 -c input.sha
echo PASS recreated history, concurrent import and cancellation
