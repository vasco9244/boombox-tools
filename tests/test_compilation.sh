#!/bin/bash
# Exercise both packaged producers, the config file and the actual encoders.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
bin=$(cd "${BOOMBOX_TEST_PACKAGE:?}/bin" && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/compilation.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'echo "compilation failed at $LINENO" >&2' ERR
cd "$work"
export XDG_CONFIG_HOME=$PWD/config
mkdir -p config/boombox-tools fixtures
cfg() { "$bin/boombox-config" "$@"; }
file=config/boombox-tools/config.json
echo '{"schema_version":1,"profiles":{"A":{"format":"mp3"},"B":{"format":"flac"}},"default_profile":"A"}' > "$file"
cfg --preferences | jq -e '(has("language")|not) and .playlist_album_artist=="Various Artists" and (.artist_configured|not)'
artist='DJ "One" 夏'
album='春 / 夏 #1'
cfg --playlist-album-artist "$artist"
jq '.language="ja"' "$file" > with-key
mv with-key "$file"
cfg --use B
cfg --preferences | jq -e --arg a "$artist" '(has("language")|not) and .playlist_album_artist==$a'
jq -e 'has("language")|not' "$file"
cfg --use A
jq -e '(.profiles|length)==2 and .default_profile=="A" and .playlist_album_artist!=null' "$file"
ff() { ffmpeg -nostdin -v error -xerror -n "$@"; }
for i in 1 2 3 4; do
    ff -f lavfi -i "color=0x${i}03456:s=80x80" -frames:v 1 "fixtures/$i.jpg"
    ff -f lavfi -i "sine=frequency=$((200*i)):duration=1" -i "fixtures/$i.jpg" -map 0:a -map 1:v \
      -c:a alac -c:v copy -disposition:v attached_pic -metadata title="Song $i" -metadata artist="Artist $i" \
      -metadata album="Album $i" -metadata track=9 -metadata disc=2 "fixtures/$i.m4a"
done
shasum -a 256 fixtures/*.m4a >before
jq -n --arg album "$album" '[{id:"AB",kind:"playlist",name:$album,tracks:[(1,2,3,4,1) as $i |
    {id:($i|tostring),title:"Song \($i)",seconds:1,file:"\($i).m4a",protected:($i%2==0)}]}]' >original
run() { "$bin/boombox-$1" --self-test-catalog "$work/fixtures" --playlist-id AB --output "$2"; }
audio() { ff -i "$1" -map 0:a -c copy -f hash -hash sha256 -; }
tags() {
    local path=$1 num=$2 i=$3
    ffprobe -v error -show_entries format_tags -of json "$path" | jq -e --arg a "$artist" --arg b "$album" --arg n "$num/5" --arg i "$i" '
       .format.tags|with_entries(.key|=ascii_downcase)|
       .album==$b and .album_artist==$a and .compilation=="1" and .disc=="1/1" and .track==$n and
       .title=="Song "+$i and .artist=="Artist "+$i' >/dev/null
    ff -i "$path" -map 0:v -c copy -frames:v 1 -f image2pipe - | cmp - "fixtures/$i.jpg"
}
for dir in forward reverse; do
    mkdir "$dir"; cp original fixtures/catalog.json
    echo 'old list' > "$dir/playlist-AB.m3u8"
    cfg --playlist-album-artist "$artist"
    for producer in export record; do
        "$bin/boombox-$producer" --verbose --self-test-catalog "$work/fixtures" --dry-run --playlist-id AB --output "$dir" >preview 2>details
        [[ $(grep -Fc '] ID ' details) == 5 ]]
    done
    if [[ $dir == forward ]]; then run export "$dir"; else run record "$dir"; fi
    jq '.[0].name="renamed"' original >fixtures/catalog.json
    cfg --playlist-album-artist Other
    if [[ $dir == forward ]]; then run record "$dir"; else run export "$dir"; fi
    [[ $(cat "$dir/playlist-AB.m3u8") == 'old list' && $(find "$dir" -name '*.m3u8'|wc -l) -eq 1 ]]
    for n in {1..5}; do
        i=$n; if (( n==5 )); then i=1; fi
        path="$dir/00$n Song $i.m4a"
        tags "$path" "$n" "$i"
        [[ $(audio "$path") == "$(audio fixtures/$i.m4a)" ]]
        [[ $(shasum -a 256 <"$path") == "$(jq -r --arg k "00$n" '.completed[$k].sha256' "$dir/.playlist-AB.json")  -" ]]
    done
done
for f in forward/*.m4a; do cmp "$f" "reverse/${f#*/}"; done
cfg --clear-playlist-album-artist
for fmt in mp3 aac flac alac; do
    mkdir "$fmt"; cp 'forward/001 Song 1.m4a' "$fmt/song.m4a"
    (cd "$fmt"; "$bin/boombox-convert" --format "$fmt")
    tags "$fmt"/converted/song.* 1 1
    if [[ $fmt == alac ]]; then cmp "$fmt/song.m4a" "$fmt/converted/song.m4a"; fi
done
shasum -a 256 -c before
# Identical ALAC packets with and without old values, in both metadata layouts.
cfg --playlist-album-artist TestDJ
for values in old blank; do
    fields=(-metadata title=Moon -metadata artist=Artist -metadata comment=Preserved -metadata custom_note=PreserveMe)
    if [[ $values == old ]]; then
        fields+=(-metadata album=Old -metadata album_artist=OldArtist -metadata compilation=0 -metadata track=9/14 -metadata disc=2/2)
    fi
    for layout in standard mdta; do
        flags=+faststart
        if [[ $layout == mdta ]]; then flags=+use_metadata_tags; fi
        ff -i fixtures/1.m4a -map 0:a -map_metadata -1 -c:a copy "${fields[@]}" -movflags "$flags" "fixtures/$layout-$values.m4a"
    done
done
shasum -a 256 fixtures/*.m4a > before
jq -n '[{id:"AB",kind:"playlist",name:"NewMix",tracks:[
    ("standard-old","mdta-old","standard-blank","mdta-blank") as $f |
    {id:$f,title:"Moon",file:($f+".m4a"),seconds:1}]}]' > fixtures/catalog.json
for lang in ja en; do
    export LANG=${lang}_JP.UTF-8
    if [[ $lang == en ]]; then export LANG=en_US.UTF-8; fi
    rc=0
    "$bin/boombox-export" --self-test-catalog "$work/fixtures" --playlist-id AB --output layouts 2>layout.log || rc=$?
    [[ $rc == 1 && $(grep -Ec '^00[24] FAILED .*mdta' layout.log) == 2 ]] || exit 1
    [[ ! -e 'layouts/002 Moon.m4a' && ! -e 'layouts/004 Moon.m4a' && ! -e layouts/.playlist-AB.copies.json ]] || exit 1
    jq -e '(.completed|keys)==["001","003"]' layouts/.playlist-AB.json >/dev/null
    if [[ $lang == ja ]]; then
        shasum -a 256 layouts/*.m4a layouts/.playlist-AB.json > kept
    else
        shasum -a 256 -c kept
    fi
done
for n in 1 3; do
    path="layouts/00$n Moon.m4a"
    ffprobe -v error -show_entries format_tags -of json "$path" | jq -e --arg n "$n/4" '
        .format.tags | .album=="NewMix" and .album_artist=="TestDJ" and .compilation=="1" and
        .track==$n and .disc=="1/1" and .title=="Moon" and .artist=="Artist" and .comment=="Preserved"' >/dev/null
    [[ $(audio "$path") == "$(audio fixtures/1.m4a)" ]]
done
# Reject original mdta before a trim can silently remove custom metadata.
ff -f lavfi -i 'sine=frequency=441:duration=3' -c:a alac -metadata album=Old \
    -metadata custom_note=PreserveMe -movflags +use_metadata_tags fixtures/trim.m4a
ffprobe -v error -show_entries format_tags=custom_note -of json fixtures/trim.m4a |
    jq -e '.format.tags.custom_note=="PreserveMe"' >/dev/null
shasum -a 256 fixtures/trim.m4a > trim.before
cp fixtures/catalog.json layouts.json
jq '.[0].tracks |= [.[0]+{file:"trim.m4a",seconds:3,start:0.5,stop:2.5}]' layouts.json > fixtures/catalog.json
rc=0
run export trimmed 2>trim.err || rc=$?
[[ $rc == 1 && -z $(find trimmed -name '*.m4a' -o -name '*-trim.log') ]]
grep -Fq mdta trim.err
jq -e '.completed=={}' trimmed/.playlist-AB.json >/dev/null
shasum -a 256 -c trim.before

# Reconstruct an old receipt whose hash and checksum really match a
# keyed movie. Metadata evidence is required even when both hashes match.
cp layouts.json fixtures/catalog.json
mkdir legacy
cp layouts/*.m4a legacy/
cp fixtures/mdta-old.m4a 'legacy/002 Moon.m4a'
sha=$(shasum -a 256 < 'legacy/002 Moon.m4a' | awk '{print $1}')
jq -cS --arg hash "$sha" 'del(.checksum) | .completed["002"]={filename:"002 Moon.m4a",sha256:$hash}' \
    layouts/.playlist-AB.json > unsigned
checksum=$(tr -d '\n' < unsigned | shasum -a 256 | awk '{print $1}')
jq --arg checksum "$checksum" '.checksum=$checksum' unsigned > legacy/.playlist-AB.json
shasum -a 256 legacy/.playlist-AB.json legacy/*.m4a > legacy.before
for kind in export record; do
    rc=0
    "$bin/boombox-$kind" --self-test-catalog "$work/fixtures" --playlist-id AB --output legacy --dry-run 2>legacy.err || rc=$?
    [[ $rc == 1 ]]
    grep -Fq mdta legacy.err
    rc=0
    run "$kind" legacy 2>legacy.err || rc=$?
    [[ $rc == 1 ]]
    grep -Fq mdta legacy.err
    shasum -a 256 -c legacy.before
done
echo 'PASS mdta before trim, intact custom tag, matching legacy receipt refused'

# FFmpeg's MOV muxer drops free-form iTunes tags with -map_metadata 0.
# Insert two distinct keys into the trailing moov of a synthetic ALAC.
ff -f lavfi -i 'sine=frequency=550:duration=3' -c:a alac -metadata title=Song -metadata artist=Singer \
    -metadata comment=Keep -metadata album=Source bare.m4a
ff -i bare.m4a -c:a aac lossy.m4a
ff -i bare.m4a -c:a flac -metadata ' tCmP =0' -metadata ' custom_note =Keep' -metadata FAKE=0 fixtures/alias.flac
swift - <<'SWIFT'
import Foundation
func size(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
func box(_ key:String, _ body:Data) -> Data { size(8+body.count) + Data(key.utf8) + body }
func field(_ name: String, _ value: String) -> Data {
    let domain = box("mean",size(0) + Data("com.apple.iTunes".utf8))
    let key = box("name",size(0) + Data(name.utf8))
    let field = box("data",size(1) + size(0) + Data(value.utf8))
    return box("----",domain + key + field)
}
let items = field("custom_note","PreserveMe") + field("second_field","Two")
try items.write(to:URL(fileURLWithPath:"items"),options:.withoutOverwriting)
func insert(_ input: String, _ items: Data, _ result: String) throws {
    var data = try Data(contentsOf:URL(fileURLWithPath:input))
    var p = 0, end = data.count
    for type in ["moov","udta","meta","ilst"] {
        while true {
            precondition(p+8 <= end)
            let n = data[p..<p+4].reduce(0) { $0*256 + Int($1) }
            precondition(n>=8 && p+n<=end)
            if data[p+4..<p+8].elementsEqual(type.utf8) {
                end = p+n
                if type == "moov" { precondition(end == data.count) }
                data.replaceSubrange(p..<p+4,with:size(n+items.count))
                p += type == "meta" ? 12 : 8
                break
            }
            p += n
        }
    }
    data.insert(contentsOf:items,at:end)
    try data.write(to:URL(fileURLWithPath:"fixtures/"+result+".m4a"),options:.withoutOverwriting)
}
try insert("bare.m4a",items,"custom")
let legacy = items + field("FAKE","0") + field(" tCmP ","0") + field(" Compilation ","no")
try insert("bare.m4a",legacy,"alac")
try insert("lossy.m4a",legacy,"aac")
SWIFT
shasum -a 256 fixtures/custom.m4a > custom.before
for mode in whole cut; do
    jq --arg mode "$mode" '.[0].tracks |= [.[0]+{file:"custom.m4a",seconds:3}+
        (if $mode=="cut" then {start:0.5,stop:2.5} else {} end)]' layouts.json > fixtures/catalog.json
    run export "$mode"
    path="$mode/001 Moon.m4a"
    ffprobe -v error -show_entries format_tags:format=duration -of json "$path" |
        jq -e --arg mode "$mode" '(.format.duration|tonumber) as $s |
        (if $mode=="cut" then $s>1.8 and $s<2.2 else $s==3 end) and
        (.format.tags | .custom_note=="PreserveMe" and .second_field=="Two" and
          .title=="Song" and .artist=="Singer" and .comment=="Keep" and
          .album=="NewMix" and .album_artist=="TestDJ" and .track=="1/1")' >/dev/null
    jq -e --arg sha "$(shasum -a 256 < "$path" | awk '{print $1}')" \
        '.completed["001"].sha256==$sha' "$mode/.playlist-AB.json" >/dev/null
done
swift -e 'import Foundation
func bytes(_ name:String) throws -> Data { try Data(contentsOf:URL(fileURLWithPath:name)) }
let items = try bytes("items")
for path in CommandLine.arguments.dropFirst() {
    guard try bytes(path).range(of:items) != nil else { exit(1) }
}' whole/*.m4a cut/*.m4a
shasum -a 256 -c custom.before
echo 'PASS full and trimmed ALAC preserve both free-form atoms byte-for-byte'

# Removed aliases must stay absent even after restoring tags on a trim.
shasum -a 256 fixtures/{alac.m4a,aac.m4a,alias.flac} > aliases.before
jq -n '[{id:"AB",kind:"playlist",name:"NewMix",tracks:([
    ("alac","aac") as $f | ({}, {start:0.5,stop:2.5}) as $range |
    {id:$f,title:$f,file:($f+".m4a"),seconds:3}+$range
] + [{id:"F",title:"FLAC",file:"alias.flac",seconds:3}])}]' > fixtures/catalog.json
run export aliases
cfg --playlist-album-artist Other
"$bin/boombox-record" --self-test-catalog "$work/fixtures" --playlist-id AB --output aliases --dry-run 2>matched
grep -Fq TestDJ matched
cfg --playlist-album-artist TestDJ
for i in {1..5}; do
    ffprobe -v error -show_entries format_tags -of json aliases/00"$i"* |
        jq -e --arg i "$i" '.format.tags|with_entries(.key|=ascii_downcase)|
         .album=="NewMix" and .album_artist=="TestDJ" and .artist=="Singer" and .track==$i+"/5" and
         .compilation=="1" and .fake=="0" and (.custom_note=="PreserveMe" or .[" custom_note "]=="Keep") and
         ([keys[]|select(test("^ *(tcmp|compilation) *$"))]==["compilation"])' >/dev/null
done
shasum -a 256 -c aliases.before

# Restore a stale alias without changing lengths. Both the file digest and
# the journal checksum match, so only inspecting the tags can reject it.
for example in 001 004 005 005-equal; do
    n=${example%%-*}
    dir=stale-$example
    cp -R aliases "$dir"
    paths=("$dir/$n"*)
    path=${paths[0]}
    swift - "$path" "$example" <<'SWIFT'
import Foundation
let url = URL(fileURLWithPath: CommandLine.arguments[1])
var data = try Data(contentsOf:url)
let equal = CommandLine.arguments[2] == "005-equal"
let key = Data((equal ? "FAKE=0" : "FAKE").utf8)
guard let pos = data.range(of:key), data[pos.upperBound...].range(of:key) == nil else { exit(1) }
data.replaceSubrange(pos,with:(equal ? "TCMP=1" : "TCMP").utf8)
try data.write(to:url)
SWIFT
    sha=$(shasum -a 256 < "$path" | awk '{print $1}')
    jq -cS --arg n "$n" --arg sha "$sha" 'del(.checksum)|.completed[$n].sha256=$sha' aliases/.playlist-AB.json > unsigned
    checksum=$(tr -d '\n' < unsigned | shasum -a 256 | awk '{print $1}')
    jq --arg checksum "$checksum" '.checksum=$checksum' unsigned > "$dir/.playlist-AB.json"
    cp -R "$dir" "intact-$example"
    for kind in export record; do
        for mode in --dry-run execute; do
            args=(--self-test-catalog "$work/fixtures" --playlist-id AB --output "$dir")
            if [[ $mode == --dry-run ]]; then args+=(--dry-run); fi
            rc=0
            "$bin/boombox-$kind" "${args[@]}" 2>legacy.err || rc=$?
            [[ $rc == 1 ]]
            grep -Fq 'Cannot save and verify compilation tags' legacy.err
            diff -qr "intact-$example" "$dir"
        done
    done
done
echo 'PASS playlist aliases removed and contradictory M4A and FLAC receipts refused'
cp layouts.json fixtures/catalog.json

# An independent reader reporting a conflicting album must stop publication.
mkdir probe
cat > probe/ffprobe <<'SH'
#!/bin/bash
echo '{"format":{"tags":{"album":"Old;NewMix","album_artist":"TestDJ","track":"1/1","disc":"1/1","compilation":"1"}}}'
SH
chmod +x probe/ffprobe
jq '.[0].tracks |= .[:1]' fixtures/catalog.json > single
mv single fixtures/catalog.json
rc=0
BOOMBOX_TOOLS_PATH="$work/probe:$PATH" run export conflict || rc=$?
[[ $rc == 1 && -z $(find conflict -name '*.m4a' -o -name '.tags-*') ]]
jq -e '.completed=={}' conflict/.playlist-AB.json >/dev/null
shasum -a 256 -c before
cp original fixtures/catalog.json
cfg --clear-playlist-album-artist
echo 'PASS standard M4A, mdta refusal, independent tag check and preserved originals and completions'
mkdir version-one
echo '{"format":1,"playlistID":"AB"}' > version-one/.playlist-AB.json
if run export version-one; then exit 1; fi
[[ -z $(find version-one -name '*.m4a') ]]
echo 'PASS five occurrences, dual order, frozen names, settings, packets, cover, hash, four formats, legacy refusal'

# Change the name binding or the file contents after reading the original
# tags, just before the real segment copier opens its input.
export LAB_ROOT=$PWD REAL_FFMPEG="$(command -v ffmpeg)"
mkdir change
cat >change/ffmpeg <<'SH'
#!/bin/bash
set -eu
cd "$LAB_ROOT"
if [[ $CHANGE == restored_time ]]; then
    # Keep identity, size and mtime while changing bytes inside the source.
    printf 'abcd' | dd of=fixtures/source.m4a bs=1 seek=20 conv=notrunc 2>/dev/null
    touch -r fixtures/1.m4a fixtures/source.m4a
elif [[ $CHANGE == replace ]]; then
    cp fixtures/2.m4a replacement
    mv replacement fixtures/source.m4a
else
    cat fixtures/2.m4a >fixtures/source.m4a
fi
touch "called-$CHANGE"
exec "$REAL_FFMPEG" "$@"
SH
chmod +x change/ffmpeg
jq '.[0].tracks |= .[:1] | .[0].tracks[0] += {file:"source.m4a",start:0.2,stop:0.8}' original >fixtures/catalog.json
for CHANGE in restored_time replace modify; do
    export CHANGE
    cp -p fixtures/1.m4a fixtures/source.m4a
    rc=0
    BOOMBOX_TOOLS_PATH="$PWD/change:$PATH" "$bin/boombox-export" --events --self-test-catalog "$PWD/fixtures" \
        --playlist-id AB --output "$CHANGE" >"$CHANGE.jsonl" 2>err || rc=$?
    [[ -f called-$CHANGE && $rc == 1 ]]
    if [[ $CHANGE == restored_time ]]; then
        if cmp -s fixtures/1.m4a fixtures/source.m4a; then exit 1; fi
        [[ $(stat -f '%z %.9Fm' fixtures/1.m4a) == "$(stat -f '%z %.9Fm' fixtures/source.m4a)" ]]
    else
        cmp fixtures/2.m4a fixtures/source.m4a
    fi
    jq -es '.[-1].data | .status=="failed" and .summary.playlist_count==0 and .artifacts==[]' "$CHANGE.jsonl"
    jq -e '.completed=={}' "$CHANGE/.playlist-AB.json"
    [[ ! -e "$CHANGE/.playlist-AB.copies.json" && -z $(find "$CHANGE" -name "*.m4a" -o -name ".boombox-export-*") ]]
    echo "PASS trim source $CHANGE rejected without a saved file or completion"
done
cmp fixtures/2.m4a fixtures/source.m4a

# Attribute updates alone must not reject an unchanged source. Also restore
# bytes and mtime after an in-place edit while FFmpeg is actually running:
# the resulting audio must still match the tags from the original input.
cp -p fixtures/1.m4a fixtures/source.m4a
run export stable
mkdir metadata scratch
export TMPDIR="$PWD/scratch"
cat > metadata/ffmpeg <<'SH'
#!/bin/bash
set -eu
cd "$LAB_ROOT"
touch "called-$CHANGE"
[[ -z $(find "$TMPDIR" -name '.boombox-trim-*') ]]
[[ $(stat -L -f %z /dev/fd/0) == "$(stat -f %z fixtures/1.m4a)" ]]
if [[ $CHANGE == swapback ]]; then
    mv fixtures/source.m4a saved
    cp fixtures/2.m4a fixtures/source.m4a
    "$REAL_FFMPEG" "$@"
    mv saved fixtures/source.m4a
    exit 0
fi
if [[ $CHANGE == attributes ]]; then
    chmod u+x fixtures/source.m4a
    chmod u-x fixtures/source.m4a
    exec "$REAL_FFMPEG" "$@"
fi
cat fixtures/2.m4a > fixtures/source.m4a
"$REAL_FFMPEG" "$@"
cat fixtures/1.m4a > fixtures/source.m4a
touch -r fixtures/1.m4a fixtures/source.m4a
SH
chmod +x metadata/ffmpeg
for CHANGE in attributes transient swapback; do
    export CHANGE
    BOOMBOX_TOOLS_PATH="$PWD/metadata:$PATH" "$bin/boombox-export" --events --self-test-catalog "$PWD/fixtures" \
        --playlist-id AB --output "$CHANGE" >"$CHANGE.jsonl" 2>err
    [[ -f called-$CHANGE && ! -e "$CHANGE/.playlist-AB.copies.json" ]]
    jq -es '.[-1].data | .status=="success" and .summary.playlist_count==1 and (.artifacts|length)==1' "$CHANGE.jsonl"
    cmp fixtures/1.m4a fixtures/source.m4a
    cmp stable/*.m4a "$CHANGE"/*.m4a
    [[ -z $(find "$CHANGE" -name ".boombox-export-*") ]]
    echo "PASS trim $CHANGE preserves original tags and audio together"
done

# Force a short write without consuming the host's free space. There must
# be neither a published file nor a surviving snapshot, even on error.
[[ $(stat -f %z fixtures/source.m4a) -gt 16384 ]]
rc=0
(
    trap '' XFSZ
    ulimit -f 16
    "$bin/boombox-export" --events --self-test-catalog "$PWD/fixtures" --playlist-id AB --output limited
) >limited.jsonl 2>err || rc=$?
[[ $rc == 1 && ! -e limited/.playlist-AB.copies.json ]]
jq -es '.[-1].data | .status=="failed" and .summary.playlist_count==0 and .artifacts==[]' limited.jsonl
jq -e '.completed=={}' limited/.playlist-AB.json
[[ -z $(find limited scratch -name '.boombox-*' -o -name '*.m4a' -o -name '*-trim.log') ]]
cmp fixtures/1.m4a fixtures/source.m4a
echo 'PASS trim short write leaves neither snapshot nor output'

/bin/bash "$here/playlist_mp3_cases.sh"
/bin/bash "$here/converted_mp3.sh"
/bin/bash "$here/mp3_unsync.sh"
