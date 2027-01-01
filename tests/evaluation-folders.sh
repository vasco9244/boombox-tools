#!/bin/bash
# Folder actions on synthetic data only. No device discovery or real Music.
set -euo pipefail
umask 077
b=$1 root=$2
here=$(cd "$(dirname "$0")" && pwd -P)
[[ $b == /* && $root == /* && ! -e $root && ! -L $root ]]
"$b" --capabilities | jq -e '.fixtures and .folder_actions==["add","empty","cancel"]'
mkdir "$root"; cd "$root"
export HOME="$PWD/home" XDG_CONFIG_HOME="$PWD/config" XDG_CACHE_HOME="$PWD/cache" BOOMBOX_FIXTURE="$PWD/music"
mkdir -p home config/boombox-tools cache music out shared/folder shared/neighbor staged
echo Test >music/library-id
echo protect >shared/neighbor/keep
echo protect >shared/keep
tone(){ ffmpeg -nostdin -v error -f lavfi -i sine=duration=0.25 "$@"; }
tone -c:a flac music/f.flac
tone -c:a libmp3lame -b:a 128k music/m.mp3
tone -c:a libmp3lame -b:a 320k music/h.mp3
tone -c:a aac music/a.m4a
bash "$here/gui-take.sh" generate "$PWD/music/take.m4a" >take.json
ffmpeg -nostdin -n -v error -f lavfi -i sine=frequency=220:sample_rate=44100:duration=360 -c:a alac -sample_fmt s32p -bits_per_raw_sample 24 music/take-360.m4a
jq -n '
  ["m.mp3","h.mp3","a.m4a","f.flac"]|map({id:.,title:.,seconds:0.25,file:.}) as $files |
  [{kind:"playlist",id:"10",name:"Formats",tracks:$files},
   {kind:"playlist",id:"11",name:"Large",tracks:[range(203) as $i|$files[if $i==0 then 3 else 0 end]+{title:("Position "+($i|tostring))}]},
   {kind:"playlist",id:"12",name:"Record",tracks:([{title:"One",id:"r1",seconds:180,protected:true},{title:"Two",id:"r2",seconds:360,protected:true}]+[range(10)|$files[3]])},
   {kind:"album",id:"13",name:"Red",artist:"QA",tracks:[$files[0]+{track:1}]},
   {kind:"album",id:"14",name:"Blue",artist:"QA",tracks:[$files[1]+{track:1}]}]' > music/catalog.json
chmod 444 music/*
shasum -a 256 music/* shared/neighbor/keep shared/keep >before.sha
cfg=config/boombox-tools
config(){ "$b" config "$@" --format json >>config.ndjson; }
fail(){ local rc=0; "$@" || rc=$?; [[ $rc != 0 ]]; }
plan(){ "$b" write "$@" --dry-run --format json; }
live(){ local name=$1 choice=$2; shift 2; bash "$here/folder-client.sh" "$b" "$choice" "$root/$name" "$@"; }
check(){ jq -e "$2" "$1/result" >/dev/null; }
verify(){
    jq -r '.destination as $d|.items[]|.sha256+"  "+$d+"/"+.relative_path' "$1/result" >"$1/files.sha"
    shasum -a 256 -c "$1/files.sha" >"$1/check"
}
hash(){ find "$1" -type f -exec shasum -a 256 {} + | LC_ALL=C sort; }
old='{"schema_version":2,"profiles":{"Old":{"formats":["mp3"],"max_bitrate":192}},"default_profile":"Old"}'
echo "$old" >"$cfg/config.json"
echo user >"$cfg/notes"
config show
fail plan Formats >missing
test ! -e "$cfg/settings.json"
[[ $(cat "$cfg/config.json") == "$old" ]]
config output "$PWD/out"
test ! -e "$cfg/config.json"
fail plan Formats >nodevice
jq -e '.reason=="profile.required"' nodevice
config profile Player mp3,aac aac
config default Player
echo "$old" >"$cfg/config.json"
plan Formats >preview
[[ $(cat "$cfg/config.json") == "$old" ]]
[[ -z $(ls -A out) ]]
cp "$cfg/settings.json" saved
fail config profile Player ""
fail config profile Player mp3,aac flac
fail config profile Player mp3,flac
fail config profile Player '{"formats":["mp3"],"max_bitrate":192}'
fail config output "$PWD/not-here"
cmp saved "$cfg/settings.json"
config profile Player mp3,aac,flac
config profile Player mp3,aac
test ! -e "$cfg/config.json"
echo '{"user":true}' >"$cfg/config.json"
echo keep >out/protected
fail "$b" write Formats --format json >no-consent
test "$(cat out/protected)" = keep
mv out/protected staged/
pcm(){ ffmpeg -nostdin -v error -i "$1" -map 0:a -c:a pcm_s32le -f hash -hash sha256 -; }
for codec in aac mp3; do
    dir="$PWD/$codec"; mkdir "$dir"
    config profile Player mp3,aac "$codec"
    live "$codec-write" add Formats --output "$dir"
    check "$codec-write" '.new==4 and .verified==4 and [.items[].operation]==["copy","copy","copy","convert"]'
    verify "$codec-write"
    i=0
    for src in m.mp3 h.mp3 a.m4a f.flac; do
        dst=$dir/$(jq -r ".items[$i].relative_path" "$codec-write/result")
        actual=$(ffprobe -v error -select_streams a:0 -show_entries stream=codec_name -of csv=p=0 "$dst")
        [[ $actual == "$(jq -r ".items[$i].output_audio.codec" "$codec-write/result")" ]]
        if ((i<3));then [[ $(pcm "music/$src") == "$(pcm "$dst")" ]];else [[ $actual == "$codec" ]];fi
        i=$((i+1))
    done
done
actual=$(plan Formats | jq -r '.destination')
[[ -d $actual && $(stat -f '%d:%i' "$actual") == "$(stat -f '%d:%i' "$PWD/out")" ]]
config profile Player mp3
jq -e '.profiles.Player.preferred=="mp3"' "$cfg/settings.json"
test "$(cat "$cfg/config.json")" = '{"user":true}'
test "$(cat "$cfg/notes")" = user
swiftc -module-cache-path "$here/../build/evaluation-modules" "$here/evaluation_terminal.swift" -o tty
mkdir terminal
echo keep >terminal/keep
for answer in EOF-TEST cancel yes; do
    rc=0
    ./tty "$answer" "$b" write Formats --output terminal >"$answer.log" || rc=$?
    test "$rc" = 130
    test "$(cat terminal/keep)" = keep
done
./tty add "$b" write Formats --output terminal >add.log
grep 'new  4' add.log
./tty empty "$b" write Formats --output terminal >empty.log
grep 'verified  4' empty.log
test "$(grep -c 'Erase everything inside' empty.log)" = 1
mkdir blank
./tty EOF-TEST "$b" write Formats --output blank >blank.log
grep 'verified  4' blank.log
if grep -q 'Type add\|Erase everything' blank.log;then exit 1;fi
echo PASS settings and format choices
dest=$PWD/shared/folder
mkdir "$dest/sub"
ln -s "$PWD/shared/neighbor" "$dest/sub/link"
echo PDF >"$dest/sub/notes.pdf"
cat >changed <<'HOOK'
#!/bin/bash
echo added >shared/folder/new.pdf
HOOK
chmod 700 changed
BB_BEFORE_REPLY="$PWD/changed" live changed-run empty Formats --output "$dest"
check changed-run '.verified==4 and (.deleted_paths|index("new.pdf"))!=null'
test ! -e "$dest/new.pdf"
plan Formats --output "$dest" >snapshot
jq -e '.choice_required and (has("paths_to_remove")|not)' snapshot
cat >swap <<'HOOK'
#!/bin/bash
mv shared/folder shared/saved
mkdir shared/folder
echo user >shared/folder/my.pdf
HOOK
chmod 700 swap
BB_BEFORE_REPLY="$PWD/swap" fail live swap-run empty Formats --output "$dest"
check swap-run '.reason=="output.changed"'
test -e "$dest/my.pdf"
fail live stale empty Formats --output "$dest" --plan-id "$(jq -r .plan_id snapshot)"
check stale '.reason=="preview.changed" and .deleted==0'
test -e "$dest/my.pdf"
mv "$dest" shared/replacement
mv shared/saved "$dest"
BB_TEST_INTERRUPT_ERASE=1 fail live interrupted empty Formats --output "$dest"
check interrupted '.deleted==1 and .written==0 and .verified==0 and .unconfirmed==4 and .status=="partial"'
[[ $(find "$dest" -mindepth 1 |wc -l) -eq 4 ]]
live cleaned empty Formats --output "$dest"
verify cleaned
first="$dest/$(jq -r '.items[0].relative_path' cleaned/result)"
echo conflict >"$first"
plan Formats --output "$dest" > conflict
jq -e '(.add.allowed|not) and .add.reason=="output.conflict" and .empty.allowed' conflict
fail live blocked add Formats --output "$dest"
test "$(cat "$first")" = conflict
fail plan Formats --output "$PWD/music" > protected
fail plan Formats --output "$PWD/cache" > protected-cache
cp music/catalog.json conditional
jq '.+[{kind:"playlist",id:"60",name:"None",tracks:[]},{kind:"playlist",id:"61",name:"Bad",tracks:[.[0].tracks[0],{title:"Broken",id:"oops",seconds:1,file:"bad.flac"}]}]' conditional >new
mv -f new music/catalog.json
printf damaged >music/bad.flac
hash "$dest" >noerase
for name in None Bad;do
    fail live "rejected-$name" empty "$name" --output "$dest"
    hash "$dest" |cmp noerase -
done
mv -f conditional music/catalog.json
shasum -a 256 -c before.sha
echo PASS changed inventory, swap, partial, retry, conflict, containment
for order in ascending descending shuffle;do
    mkdir "$order"
    config profile Player mp3 - album "$order"
    args=(--album-id 13 --album-id 14 --output "$PWD/$order")
    plan "${args[@]}" >"$order.plan"
    if [[ $order == shuffle ]];then args+=(--seed "$(jq -r .seed "$order.plan")");fi
    live "albums-$order" add "${args[@]}"
    verify "albums-$order"
    jq -e --slurpfile preview "$order.plan" '.examples==[.items[].relative_path] and .examples==$preview[0].examples' "albums-$order/result"
done
config profile Player mp3 - album ascending
mkdir takes
plan Record --output "$PWD/takes" > record.plan
jq -e '.selected==12 and .new_recording_count==2 and .recording_duration_seconds==540 and .add.conversions==12 and .empty.conversions==12 and ([.items[]|select(.action=="record" and .operation=="convert")]|length)==2' record.plan
fail live denied cancel Record --output "$PWD/takes"
test -z "$(ls -A takes)"
live recording yes Record --output "$PWD/takes"
check recording '.recorded==2 and .verified==12 and .new_recording_count==0'
jq -se '([.[]|select(.type=="recorded")]|length)==2 and [.[]|select(.type=="approval")|.kind]==["record"]' recording/events
verify recording
plan Record --output "$PWD/takes" > reuse
jq -e '.recording_duration_seconds==0 and .planned_conversions==12 and .add.conversions==12 and .empty.conversions==12' reuse
live rewrite empty Record --output "$PWD/takes"
check rewrite '.new==12 and .new_recording_count==0 and .recorded==null'
verify rewrite
echo PASS albums, shuffle, recording, reuse
live seed add Large
verify seed
mkdir -p out/notes
printf PDF >out/notes/file.pdf
mv out/Large/20[1-3]* staged/
hash out >large.before
plan Large >large.plan
jq -e '.selected==203 and .add.new==3 and .add.existing==200 and .planned_conversions==1 and .add.conversions==1 and .empty.conversions==1 and .choice_required and (.empty|has("music")|not) and .empty.new==203' large.plan
fail live cancelled cancel Large
check cancelled '.status=="cancelled"'
hash out |cmp large.before -
printf '%s\n' '#!/bin/bash' 'touch -t 202501021100 out/notes' > touch-parent
chmod 700 touch-parent
BB_AT_VALIDATE="$PWD/touch-parent" live plus add Large
check plus '.new==3 and .existing==200 and .verified==203'
verify plus
shasum -a 256 -c large.before >kept
mkdir staged-new; mv out/Large/20[1-3]* staged-new/
hash out |cmp large.before -
live replaced empty Large
check replaced '.new==203 and .existing==0 and .verified==203'
verify replaced
[[ $(find out -type f|wc -l) -eq 203 && ! -e out/notes ]]
shasum -a 256 -c before.sha
echo PASS 203 positions, retained 200, PDF and three answers
