#!/bin/bash
# Use the packaged CLI and real files. Only library input and captured PCM/ALAC are synthetic.
set -euo pipefail
same_audio() {
    local a b
    a=$(ffmpeg -nostdin -v error -i "$1" -map 0:a:0 -c copy -f hash -hash sha256 -)
    b=$(ffmpeg -nostdin -v error -i "$2" -map 0:a:0 -c copy -f hash -hash sha256 -)
    [[ $a == SHA256=* && "$a" == "$b" ]] || exit 1
}
pkg=${BOOMBOX_TEST_PACKAGE:?}
bin=$(cd "$pkg/bin" && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/collection-workflow.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
work=$(cd "$work" && pwd -P)
fixture="$work/fixture"
mkdir "$fixture"
out="$work/out"
proof="$work/evidence"
if [[ $# == 2 && $1 == --evidence ]]; then
    proof=$2
    [[ $proof == /* && ! -e $proof && ! -L $proof ]] || exit 1
elif [[ $# != 0 ]]; then exit 2; fi
mkdir "$proof"
cd "$work"
for sample in 'First 440 1.25' 'Second 550 2.50' 'Third 660 3.75'; do
    read -r name hz seconds <<< "$sample"
    ffmpeg -nostdin -v error -f lavfi -i "sine=frequency=$hz:sample_rate=48000:duration=$seconds" -c:a alac "$fixture/$name.m4a"
    ffprobe -v error -select_streams a:0 -show_entries stream=duration_ts,time_base -of json "$fixture/$name.m4a" |
        jq -e --argjson seconds "$seconds" '.streams[0] | .time_base=="1/48000" and .duration_ts==($seconds*48000)' >/dev/null
done
a=00000000000000A1
b=00000000000000A2
p=00000000000000B1
edge=00000000000000B2
jq -n --arg a "$a" --arg b "$b" --arg p "$p" --arg e "$edge" '
    {id:"0000000000000001", title:"First",  file:"First.m4a",  seconds:1.25, disc:1, track:2} as $one |
    {id:"0000000000000002", title:"Second", file:"Second.m4a", seconds:2.5,  disc:2, track:1, protected:true} as $two |
    {id:"0000000000000003", title:"Third",  file:"Third.m4a",  seconds:3.75, disc:1, track:1} as $three |
    [{kind:"album",id:$a,name:"同名",artist:"A",tracks:[$two,$one]},
     {kind:"album",id:$b,name:"同名",artist:"B",tracks:[$three]},
     {kind:"album",id:"00000000000000A3",name:"単独盤",tracks:[$one]},
     {kind:"playlist",id:$p,name:"選曲",tracks:[$one,$two,$three]},
     {kind:"playlist",id:"00000000000000C4",name:"選曲-hits",tracks:[$one,$two,$three]},
     {kind:"playlist",id:"00000000000000C0",name:"空",tracks:[]},
     {kind:"playlist",id:"00000000000000C1",name:"長時間",tracks:[($one + {seconds:3661.75})]},
     {kind:"playlist",id:"00000000000000C2",name:"桁揃え",tracks:[
        ["A","夜","か\u3099","e\u0301","👩‍💻","ｶﾅ","７","9:27","Ab山","十曲目"] | to_entries[] |
        $one + {title:.value, seconds:(if .key==9 then 3661.75 else 1.25 end)}]},
     {kind:"playlist",id:"00000000000000C3",name:"長い曲名",tracks:[($one + {title:("あA" * 50)})]},
     {kind:"playlist",id:$e,name:"../検査",tracks:[
        ($one + {title:"改行\nと\"引用\""}),
        ($two + {start:0.5,stop:1.75}),
        ($three + {musical:false}),
        ($one + {file:"unreadable.movpkg"}),
        ($one + {file:"missing.m4a",seconds:0,disc:0,track:0})]}]' > "$fixture/catalog.json"
call() { local name=$1; shift; "$bin/boombox-$name" --self-test-catalog "$fixture" "$@" </dev/null; }
# Keep stdout on a real terminal while retaining stderr separately. The marker
# lets macOS script(1) echo its input EOF without adding it to our comparison.
tty_tracks() {
    local errors=$1; shift
    /usr/bin/script -q /dev/null /bin/bash -c '
        [[ -t 1 ]] || exit 1
        exec 2>"$1"; shift
        stty cols "${TRACKS_TEST_COLUMNS:-80}" || exit 1
        printf "\nBEGIN_TRACKS\n"
        exec "$@"
    ' bash "$errors" "$bin/boombox-tracks" --self-test-catalog "$fixture" "$@" </dev/null |
        tr -d '\r' | sed '1,/^BEGIN_TRACKS$/d'
}
query() { call tracks --format json "$@"; }
rejected() {
    local expected=$1 actual=0; shift
    "$@" >"$work/rejected.out" 2>"$work/rejected.err" || actual=$?
    [[ $actual == "$expected" ]] || { echo "Expected $expected; got $actual: $*" >&2; return 1; }
}
pass() { printf 'PASS %s\n' "$*" | tee -a "$proof/checks.txt"; }
query --list > "$proof/collections.json"
call tracks --list > "$work/collections.txt"
jq -r '.data.items[] |
    .kind + " “" + .name + "”" +
    (if .display_artist then " — " + .display_artist else "" end) +
    " / tracks " + (.count|tostring) + " [" + .kind + "-id: " + .id + "]" +
    (if .kind=="album" then " / Album artist: " + (.artist // "unknown") else "" end)' "$proof/collections.json" | cmp - "$work/collections.txt"
jq -e --arg a "$a" --arg b "$b" '
    .command=="boombox-tracks" and .schema_version=="1.0" and .type=="query" and .data.operation=="collections" and
    ([.data.items[]|select(.name=="同名")|[.kind,.id,.artist]] == [["album",$a,"A"],["album",$b,"B"]]) and
    any(.data.items[]; .kind=="album" and .name=="単独盤" and .artist==null) and
    any(.data.items[]; .kind=="playlist" and .artist==null)' "$proof/collections.json" >/dev/null
ids=($(jq -r '.data.items[] | select(.name=="同名") | .id' "$proof/collections.json"))
query --album-id "${ids[0]}" > "$proof/album-a.json"
query --album-id "${ids[1]}" > "$proof/album-b.json"
jq -e '[.data.items[].id]==["0000000000000001","0000000000000002"]' "$proof/album-a.json" >/dev/null
jq -e '[.data.items[].id]==["0000000000000003"]' "$proof/album-b.json" >/dev/null
rejected 1 query --album "同名"
jq -e '.type=="result" and .data.errors[0].code=="selection.ambiguous" and (.data.errors[0].details.candidates|length)==2' "$work/rejected.out" >/dev/null
rejected 2 query --plan --playlist-id "$p"
jq -e '.data.reason=="usage" and .data.exit_code==2 and .data.errors[0].code=="usage.invalid"' "$work/rejected.out" >/dev/null
rejected 2 call tracks --plan --playlist-id "$p"
[[ ! -s "$work/rejected.out" ]] || exit 1
grep -q -- 'Unknown option --plan' "$work/rejected.err"
rejected 2 call tracks --format tsv --list
[[ ! -s "$work/rejected.out" && -s "$work/rejected.err" ]] || exit 1
pass "1/8 noninteractive collection discovery and round-trip IDs for identically named albums"

# Before recording, planning must not create a lock or an output folder.
lock="$fixture/recording.lock"
[[ ! -e "$lock" && ! -L "$lock" ]] || exit 1
for command in export record; do
    call "$command" --collection-folder --dry-run --output "$work/no-output" --playlist-id "$p" >/dev/null
    [[ ! -e "$work/no-output" && ! -e "$lock" && ! -L "$lock" ]] || exit 1
done

# Never swallow a misplaced preview flag as a path and start writing audio.
mkdir "$work/invalid-destination"
(
    cd "$work/invalid-destination"
    rejected 2 call export --playlist 選曲 --dry-run
    rejected 2 call export --output --dry-run --playlist 選曲
    rejected 2 call export --playlist-id "$p" --output first --output second
    rejected 2 call export --playlist-id "$p" ""
    rejected 2 call export --playlist-id --dry-run
    for command in export record; do
        "$bin/boombox-$command" -h > "$work/help-short"
        "$bin/boombox-$command" --help > "$work/help-long"
        [[ -s "$work/help-short" ]] || exit 1
        cmp "$work/help-short" "$work/help-long"
        for flag in -h --help --dry-run; do
            rejected 2 call "$command" --playlist 選曲 "$flag"
            rejected 2 call "$command" --output "$flag" --playlist-id "$p"
        done
        rejected 2 call "$command" --playlist-id "$p" -h
        rejected 2 call "$command" --playlist-id -h
        # Parsing must fail before any library lookup, even if the catalog is missing.
        rejected 2 "$bin/boombox-$command" --self-test-catalog "$work/absent" --playlist 選曲 -h
    done
    [[ -z $(ls -A) ]] || exit 1

    # A literal folder named -h is still accessible via an explicit relative path.
    call export --output ./-h --playlist 選曲
    call record --output ./-h --playlist-id "$p"
    for pair in '001 First' '002 Second' '003 Third'; do
        same_audio "$fixture/${pair#* }.m4a" "./-h/$pair.m4a"
    done
    for command in export record; do
        call "$command" --output -holiday-mix --playlist 選曲-hits
    done
    diff <(jq -r '.completed[].filename' "./-h/.playlist-$p.json"|sort) <(jq -r '.completed[].filename' "./-holiday-mix/.playlist-00000000000000C4.json"|sort)
)
echo "PASS leading help, misplaced flags rejected before output, literal ./-h and hyphenated names"

query --playlist-id "$p" > "$proof/playlist.json"
jq -e '[.data.items[]|[.ordinal,.disc,.track,.title,.duration_seconds]]==[[1,1,2,"First",1.25],[2,2,1,"Second",2.5]]' "$proof/album-a.json" >/dev/null
jq -e '[.data.items[]|[.ordinal,.title,.duration_seconds]]==[[1,"First",1.25],[2,"Second",2.5],[3,"Third",3.75]]' "$proof/playlist.json" >/dev/null
query --playlist-id "$edge" > "$proof/edge.json"
jq -e '.data.items[0].title=="改行\nと\"引用\""' "$proof/edge.json" >/dev/null
call tracks --format tsv --playlist-id "$p" > "$proof/playlist.tsv" 2> "$work/playlist.err"
cut -f1-9 "$proof/playlist.tsv" > "$work/list-columns"
cat <<'TABLE' | cmp - "$work/list-columns"
No	Title	元音源の周波数	ビット深度	サンプル形式	演奏時間（秒）	ID	Disc	Track
1	First	48 kHz	16 bit	Integer PCM	1.25	0000000000000001	1	2
2	Second	48 kHz	16 bit	Integer PCM	2.5	0000000000000002	2	1
3	Third	48 kHz	16 bit	Integer PCM	3.75	0000000000000003	1	1
TABLE
jq -e '.data.operation=="tracks" and .data.track_count==3 and
    .data.counts=={export:2,record:1,excluded:0,review:0} and
    .data.total_duration_seconds==7.5 and .data.recording_duration_seconds==2.5 and
    [.data.items[]|[.action,.reason]]==[["export",null],["record","DRM protected"],["export",null]]' "$proof/playlist.json" >/dev/null
cut -f10-11 "$proof/playlist.tsv" > "$work/list-actions"
printf 'Action\t判定理由\nexport\t\nrecord\tDRM protected\nexport\t\n' | cmp - "$work/list-actions"
call tracks --format text --playlist-id "$p" > "$proof/playlist.txt" 2> "$work/text.err"
# Even a .tsv destination receives human text unless the caller requests TSV.
call tracks --playlist-id "$p" > "$work/default.tsv" 2> "$work/default.err"
cmp "$work/default.tsv" "$proof/playlist.txt"
cmp "$work/default.err" "$work/text.err"
tty_tracks "$work/tty.err" --playlist-id "$p" > "$work/tty.out"
cmp "$work/tty.out" "$proof/playlist.txt"
cmp "$work/tty.err" "$work/text.err"
grep -E '^ +1  First +0:01 +48 kHz +16 bit +Integer PCM +Export$' "$proof/playlist.txt" >/dev/null
grep -E '^ +2  Second +0:02 +48 kHz +16 bit +Integer PCM +Record$' "$proof/playlist.txt" >/dev/null
grep -E '^ +3  Third +0:03 +48 kHz +16 bit +Integer PCM +Export$' "$proof/playlist.txt" >/dev/null
printf 'Total duration  0:07\nRecording time  0:02\n' | cmp - <(tail -n 2 "$proof/playlist.txt")
call tracks --format text --playlist "長時間" > "$work/long.txt"
grep -E 'First +1:01:01 +48 kHz' "$work/long.txt" >/dev/null
printf 'Total duration  1:01:01\nRecording time     0:00\n' | cmp - <(tail -n 2 "$work/long.txt")

# 6 cells in the title column. These paddings are independent of the formatter
# and cover a decomposed kana/accent, full- and half-width text and a ZWJ emoji.
call tracks --playlist "桁揃え" > "$proof/aligned.txt"
titles=(A 夜 $'か\xE3\x82\x99' $'e\xCC\x81' 👩‍💻 ｶﾅ ７ 9:27 Ab山 十曲目)
padding=(5 4 4 5 4 4 4 2 2 0)
{
    printf 'No.  title   duration    Rate   Depth  Sample type  Action\n'
    for ((i=0; i<10; i++)); do
        clock=0:01; [[ $i != 9 ]] || clock=1:01:01
        printf '%3d  %s%*s  %8s  48 kHz  16 bit  Integer PCM  Export\n' \
            "$((i+1))" "${titles[i]}" "${padding[i]}" '' "$clock"
    done
} > "$work/expected-aligned"
head -n 11 "$proof/aligned.txt" | cmp - "$work/expected-aligned"

# The 150-cell title must survive several physical lines on the 80-column
# redirected display. Continuation lines contain only title cells.
call tracks --playlist "長い曲名" > "$work/wrapped.txt"
LC_ALL=C awk '
    NR==1 { next }
    /^$/ { exit }
    {
        line=$0
        gsub(/あ/, "aa", line);
        if (length(line)>80 || !match($0, /(あ|A)+/)) exit 1
        if (NR>2 && substr($0,1,RSTART-1)!="     ") exit 1
        if (NR>2 && substr($0,RSTART+RLENGTH) !~ /^ *$/) exit 1
        printf "%s", substr($0,RSTART,RLENGTH)
        lines++
    }
    END { if (lines<2) exit 1 }
' "$work/wrapped.txt" > "$work/wrapped-title"
jq -jr '.[] | select(.name=="長い曲名") | .tracks[0].title' "$fixture/catalog.json" | cmp - "$work/wrapped-title"
tty_tracks "$work/tty-80.err" --playlist "長い曲名" > "$work/tty-80.txt"
cmp "$work/tty-80.txt" "$work/wrapped.txt"
TRACKS_TEST_COLUMNS=240 tty_tracks "$work/tty-wide.err" --playlist "長い曲名" > "$work/tty-wide.txt"
grep -F "$(cat "$work/wrapped-title")" "$work/tty-wide.txt" >/dev/null
tty_tracks "$work/tty-tsv.err" --format tsv --playlist-id "$p" > "$work/tty-tsv.out"
cmp "$work/tty-tsv.out" "$proof/playlist.tsv"
cmp "$work/tty-tsv.err" "$work/playlist.err"
call tracks --format tsv --playlist "空" > "$work/empty-tsv" 2> "$work/empty.err"
query --playlist "空" > "$work/empty-json"
jq -e '.data.operation=="tracks" and .data.items==[] and .data.track_count==0 and
    .data.counts=={export:0,record:0,excluded:0,review:0} and
    .data.total_duration_seconds==0 and .data.recording_duration_seconds==0' "$work/empty-json" >/dev/null
head -n 1 "$proof/playlist.tsv" | cmp - "$work/empty-tsv"
sed -n '/^Tracks/,$p' "$work/empty.err" > "$work/empty-summary"
printf 'Tracks\t0\nexport (tracks)\t0\nrecord (tracks)\t0\nexcluded (tracks)\t0\nreview (tracks)\t0\nTotal seconds\t0.0\nRecording seconds\t0.0\n' | cmp - "$work/empty-summary"
pass "2/8 album and playlist order, durations, default text on terminals and redirects, explicit TSV"

call tracks --format tsv --playlist-id "$edge" > "$proof/edge.tsv" 2> "$work/edge.err"
# Assert the entire TSV listing, including empty reasons, unknown duration,
# each action count and the recording-only estimate after playback range trimming.
jq -r '
    def display: if .==null then "unknown" else tostring end;
    def clean: gsub("[\t\r\n]"; " ");
    "No\tTitle\t元音源の周波数\tビット深度\tサンプル形式\t演奏時間（秒）\tID\tDisc\tTrack\tAction\t判定理由",
    (.data.items[] | [.ordinal,(.title|clean),
        (if .source_sample_rate_hz then ((.source_sample_rate_hz/1000)|tostring)+" kHz" else "unknown" end),
        (if .source_bit_depth then (.source_bit_depth|tostring)+" bit" else "unknown" end),
        ({"integer":"Integer PCM","float":"Floating-point PCM"}[.source_sample_format//""]//"unknown"),
        (.duration_seconds|display),.id,(.disc|display),(.track|display),.action,((.reason//"")|clean)] | @tsv)' "$proof/edge.json" | cmp - "$proof/edge.tsv"
sed -n '/^Tracks/,$p' "$work/edge.err" > "$work/edge-summary"
jq -r '
    def display: if .==null then "unknown" else tostring end;
    (.data | "Tracks\t"+(.track_count|tostring),
      (["export","record","excluded","review"][] as $k | $k+" (tracks)\t"+(.counts[$k]|tostring)),
      "Total seconds\t"+(.total_duration_seconds|display),
      "Recording seconds\t"+(.recording_duration_seconds|display))' "$proof/edge.json" | cmp - "$work/edge-summary"
call tracks --format text --playlist-id "$edge" > "$work/edge.txt"
printf 'Total duration  unknown\nRecording time     0:01\n' | cmp - <(tail -n 2 "$work/edge.txt")
jq -e '.data.total_duration_seconds==null and .data.items[-1].duration_seconds==null and
    .data.items[-1].source_sample_format==null' "$proof/edge.json" >/dev/null
# Real runs against the synthetic catalog leave a lock. Planning must preserve it.
lock_state() {
    [[ -f "$lock" && ! -L "$lock" ]] || exit 1
    stat -f '%d:%i:%.9Fm:%.9Fc:%z' "$lock"
    shasum -a 256 "$lock"
}
lock_state > "$work/lock-before"
for args in "$p:playlist" "$edge:edge"; do
    id=${args%:*}; prefix=${args#*:}
    for command in export record; do
        call "$command" --dry-run --output "$work/no-output" --playlist-id "$id" > "$proof/$prefix-$command.txt"
        verb=PENDING
        awk -v verb="$verb" '$2==verb {print $1+0}' "$proof/$prefix-$command.txt" > "$work/ordinals"
        jq -r --arg action "$command" '.data.items[]|select(.action==$action)|.ordinal' "$proof/$prefix.json" | cmp - "$work/ordinals"
    done
done
jq -e '.data.counts=={export:1,record:1,excluded:1,review:2} and [.data.items[].action]==["export","record","excluded","review","review"]' "$proof/edge.json" >/dev/null
pass "3/8 planned ordinals match both real dry-runs; excluded and indeterminate tracks separated"

jq -e '.data.recording_duration_seconds==1.25' "$proof/edge.json" >/dev/null
jq -e '.data.recording_duration_seconds==0' "$proof/album-b.json" >/dev/null
for command in export record; do
    call "$command" --collection-folder --dry-run --output "$work/no-output" --playlist-id "$p" >/dev/null
done
[[ ! -e "$work/no-output" && ! -L "$work/no-output" ]] || exit 1
lock_state | cmp - "$work/lock-before"
pass "4/8 recording-only duration, zero, Music playback bounds and read-only planning"

jq -se 'map(.data.track_count)|add==3' "$proof/album-a.json" "$proof/album-b.json" >/dev/null
jq -se 'map(.data.recording_duration_seconds)|add==2.5' "$proof/album-a.json" "$proof/album-b.json" >/dev/null
pass "5/8 two independent album queries aggregate in the caller"

for id in "$a" "$b"; do
    call export --collection-folder --output "$out" --album-id "$id"
    call record --collection-folder --output "$out" --album-id "$id"
done
folderA="$out/同名 [album-$a]"
folderB="$out/同名 [album-$b]"
cmp "$fixture/First.m4a" "$folderA/001 First.m4a"
cmp "$fixture/Second.m4a" "$folderA/002 Second.m4a"
cmp "$fixture/Third.m4a" "$folderB/001 Third.m4a"
[[ $(find "$out" -mindepth 1 -maxdepth 1 -type d | wc -l) -eq 2 ]] || exit 1
call export --collection-folder --output "$out" --album-id 00000000000000A3
cmp "$fixture/First.m4a" "$out/単独盤/001 First.m4a"
pass "6/8 two distinct album folders with original numbered pre-conversion audio"

dest="$out/選曲"
call record --collection-folder --output "$out" --playlist-id "$p"
call export --collection-folder --output "$out" --playlist-id "$p"
for pair in '001 First' '002 Second' '003 Third'; do same_audio "$fixture/${pair#* }.m4a" "$dest/$pair.m4a"; done
[[ $(find "$dest" -name '*.m4a' | wc -l) -eq 3 ]] || exit 1
pass "7/8 mixed-album playlist exports 001/003 and records 002 into one named folder"

mkdir "$work/outside" "$work/unsafe"
ln -s "$work/outside" "$work/unsafe/選曲"
for command in export record; do
    rejected 1 call "$command" --collection-folder --output "$work/unsafe" --playlist-id "$p"
    rejected 1 call "$command" --collection-folder --output "$out" --playlist-id "$p"
done
[[ -z $(ls -A "$work/outside") ]] || exit 1
call export --collection-folder --output "$work/unsafe" --playlist-id "$edge"
[[ -f "$work/unsafe/_.._検査/001 改行_と_引用_.m4a" && ! -e "$work/検査" ]] || exit 1
for pair in '001 First' '002 Second' '003 Third'; do same_audio "$fixture/${pair#* }.m4a" "$dest/$pair.m4a"; done
mkdir "$work/flat"
(
    cd "$work/flat"
    call export --playlist-id "$p"
    cp ".playlist-$p.json" "$work/before-record.json"
    call record --playlist-id "$p"
)
for pair in '001 First' '002 Second' '003 Third'; do cmp "$dest/$pair.m4a" "$work/flat/$pair.m4a"; done
for directory in "$dest" "$work/flat"; do
    sessions=("$directory"/record-session-*.json)
    [[ ${#sessions[@]} == 1 ]] || exit 1
    call record --dry-run --resume "${sessions[0]}" > "$proof/resume-dry.txt"
    grep -q '002 VERIFIED .*Completed' "$proof/resume-dry.txt"
    call record --resume "${sessions[0]}"
    same_audio "$fixture/Second.m4a" "$directory/002 Second.m4a"
    rejected 2 call record --collection-folder --resume "${sessions[0]}"
done
# Rewinding only the journal leaves an inconsistent shared completion.
# Even a take in the current range must not be replayed over that history.
journal=("$dest"/record-session-*.json)
jq '.finished = {} | .rows = [.rows[0]]' "${journal[0]}" > "$work/interrupted.json"
cat "$work/interrupted.json" > "${journal[0]}"
mv "$dest/002 Second.m4a" "$work/before-resume.m4a"
state="$dest/.playlist-$p.json"
cp "$state" "$work/complete.json"
for mode in preview run; do
    args=()
    if [[ $mode == preview ]]; then args=(--dry-run); fi
    rejected 1 call record ${args[@]+"${args[@]}"} --resume "${journal[0]}"
    grep -Fq '002 Second.m4a' "$work/rejected.err"
    if grep -Fq 'TEST Play' "$work/rejected.err"; then exit 1; fi
    cmp "$state" "$work/complete.json"
    cmp "${journal[0]}" "$work/interrupted.json"
    [[ ! -e "$dest/002 Second.m4a" ]] || exit 1
done
# Model a real interruption before the recording with a production checkpoint
# from the identical export. Verify that only the missing take differs.
jq -e '(.completed | keys)==["001","003"]' "$work/before-record.json" >/dev/null
diff -u <(jq -S 'del(.checksum,.completed["002"])' "$state") <(jq -S 'del(.checksum)' "$work/before-record.json")
cp "$work/before-record.json" "$state"
call record --dry-run --resume "${journal[0]}" > "$proof/interrupted-dry.txt"
cmp "$state" "$work/before-record.json"
[[ ! -e "$dest/002 Second.m4a" ]] || exit 1
call record --resume "${journal[0]}"
cmp "$work/before-resume.m4a" "$dest/002 Second.m4a"
diff -u <(jq -S . "$work/complete.json") <(jq -S . "$state")
jq -e '.finished["002"].sample == false' "${journal[0]}" >/dev/null
pass "8/8 path confinement, overwrite protection, default flat output and resume"

(cd "$out"; find . -type f -name '*.m4a' -exec shasum -a 256 {} + | LC_ALL=C sort) > "$proof/output.sha256"
"$bin/boombox-tracks" --version > "$proof/build.txt"
