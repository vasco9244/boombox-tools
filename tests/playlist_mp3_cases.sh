#!/bin/bash
# Called by test_compilation.sh. Check decoded tags and the ID3 frames separately:
# ffprobe can report 1 even when a second compilation value is still present.
set -euo pipefail
bin=$(cd "${BOOMBOX_TEST_PACKAGE:?}/bin" && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/playlist-mp3.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'echo "playlist MP3 failed at $LINENO" >&2' ERR
cd "$work"
export XDG_CONFIG_HOME="$PWD/config"
mkdir fixture
ff() { ffmpeg -nostdin -v error -xerror -n "$@"; }
packets() { ff "$@" -map 0:a:0 -c copy -f hash -hash sha256 -; }
run() {
    local command=$1 dir=$2
    shift 2
    "$bin/boombox-$command" --self-test-catalog "$work/fixture" --playlist-id AB --output "$dir" "$@"
}
"$bin/boombox-config" --playlist-album-artist DJ
for version in 4 3; do
    for flag in 0 1 none; do
        id=v${version}_$flag
        tags=(-metadata title="$id" -metadata artist=Singer -metadata custom_note="Keep-$id"
              -metadata album=Old -metadata album_artist=Other -metadata track=8/8 -metadata disc=2/2)
        if [[ $flag != none ]]; then tags+=(-metadata compilation="$flag"); fi
        ff -f lavfi -i "sine=frequency=$((version*100)):duration=1" -id3v2_version "$version" "${tags[@]}" "fixture/$id.mp3"
    done
done
ff -f lavfi -i 'sine=duration=1' -c:a alac fixture/Last.m4a
shasum -a 256 fixture/* >before
jq -n '[{kind:"playlist",id:"AB",name:"Mix",tracks:([("v4_0","v4_1","v4_none","v3_0","v3_1","v3_none") as $id |
    {id:$id,title:$id,file:($id+".mp3"),seconds:1}] +
    [{id:"G",title:"Last",file:"Last.m4a",seconds:1,protected:true}])}]' >full.json
jq '.[0].tracks[] += {start:0.2,stop:0.8}' full.json >cut.json
for mode in full cut; do
    cp "$mode.json" fixture/catalog.json
    run export "$mode"
    jq -e '(.completed|length)==6' "$mode/.playlist-AB.json" >/dev/null
    (cd "$mode" && "$bin/boombox-convert" --format mp3)
    for path in "$mode"/*.mp3; do
        name=${path##*/}
        id=${name#* }
        id=${id%.mp3}
        n=${name%% *}
        cmp "$path" "$mode/converted/$name"
        ffprobe -v error -show_entries format_tags -of json "$path" |
            jq -e --arg i "$id" --arg t "$((10#$n))/7" '.format.tags |
              .title==$i and .artist=="Singer" and .custom_note=="Keep-"+$i and
              .album=="Mix" and .album_artist=="DJ" and .disc=="1/1" and .track==$t and .compilation=="1"' >/dev/null
        if [[ $mode == full ]]; then
            expected=$(packets -i "fixture/$id.mp3")
        else
            expected=$(packets -ss 0.2 -i "fixture/$id.mp3" -t 0.6)
        fi
        [[ $(packets -i "$path") == "$expected" ]]
    done
done

# Recreate legacy pending and completed files with matching hashes.
cp full.json fixture/catalog.json
mkdir good bad stale identical
swift - full/*.mp3 cut/*.mp3 <<'SWIFT'
import Foundation
import CryptoKit
func size(_ bytes:Data, bits:Int) -> Int { bytes.reduce(0) { ($0 << bits) + Int($1) } }
for path in CommandLine.arguments.dropFirst() {
    let data = try Data(contentsOf:URL(fileURLWithPath:path))
    let end = 10 + size(data[6..<10],bits:7)
    var p = 10, frames = [String]()
    while p < end && data[p] != 0 {
        frames.append(String(decoding:data[p..<p+4],as:UTF8.self))
        p += 10 + size(data[p+4..<p+8],bits:data[3] == 4 ? 7 : 8)
    }
    // Only custom_note should remain in TXXX, irrespective of the old flag.
    guard p <= end, frames.filter({$0=="TCMP"}).count == 1, frames.filter({$0=="TXXX"}).count == 1
        else { print("Unexpected ID3 frames",path,frames); exit(1) }
}
for dir in ["good","bad","stale","identical"] {
    let name = dir == "stale" ? "004 v3_0.mp3" : "001 v4_0.mp3"
    var data = try Data(contentsOf:URL(fileURLWithPath:"full/"+name))
    if dir != "good" {
        let value = dir == "stale" ? "\0compilation\u{0}0\0" : "\u{3}TCMP\u{0}" + (dir == "identical" ? "1" : "0") + "\0"
        let frame = Data("TXXX".utf8) + Data([0,0,0,UInt8(value.utf8.count),0,0]) + Data(value.utf8)
        let length = size(data[6..<10],bits:7) + frame.count
        data.replaceSubrange(6..<10,with:[21,14,7,0].map { UInt8((length >> $0) & 127) })
        data.insert(contentsOf:frame,at:10)
    }
    let url = URL(fileURLWithPath:dir+"/"+name)
    try data.write(to:url)
    var s = stat()
    guard lstat(url.path,&s)==0 else { exit(1) }
    let hash = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    let stamp:[String:Any] = ["inode":s.st_ino,"size":s.st_size,"seconds":s.st_mtimespec.tv_sec,
                             "nanos":s.st_mtimespec.tv_nsec,"hash":hash]
    try JSONSerialization.data(withJSONObject:["filename":name,"stamp":stamp]).write(to:URL(fileURLWithPath:dir+".stamp"))
}
SWIFT
jq -cS 'del(.checksum) | .completed={}' full/.playlist-AB.json >unsigned
sum=$(tr -d '\n' <unsigned | shasum -a 256 | awk '{print $1}')
for dir in good bad identical; do
    jq --arg sum "$sum" '.checksum=$sum' unsigned >"$dir/.playlist-AB.json"
    jq --slurpfile copy "$dir.stamp" '{signature,compilation,pending:{"001":$copy[0]}}' unsigned >"$dir/.playlist-AB.copies.json"
done
run export good --dry-run
cp -R good no-settings
jq 'del(.compilation)' good/.playlist-AB.copies.json >no-settings/.playlist-AB.copies.json
# Same plan, canonical TCMP=1 but a second TXXX:compilation=0 on track 004.
jq -cS --slurpfile copy stale.stamp '.completed["004"]={filename:$copy[0].filename,sha256:$copy[0].stamp.hash}' unsigned >completed
sum=$(tr -d '\n' <completed | shasum -a 256 | awk '{print $1}')
jq --arg sum "$sum" '.checksum=$sum' completed >stale/.playlist-AB.json
for dir in bad identical stale no-settings; do
    shasum -a 256 "$dir"/*.mp3 "$dir"/.playlist-AB*.json >held
    case $dir in
        stale) message='Cannot save and verify compilation tags' ;;
        no-settings) message='Missing or mismatched pending copy settings' ;;
        *) message='Pending copy' ;;
    esac
    for cmd in record export; do
        for step in preview execute; do
            rc=0
            if [[ $step == preview ]]; then run "$cmd" "$dir" --dry-run 2>err || rc=$?
            else run "$cmd" "$dir" 2>err || rc=$?; fi
            [[ $rc == 1 ]]
            [[ $(find "$dir" -name '*.mp3' | wc -l) -eq 1 ]]
            [[ ! -e "$dir/007 Last.m4a" ]]
            if grep -q 'TEST Play' err; then exit 1; fi
            grep -Fq "$message" err
            shasum -a 256 -c held >/dev/null
        done
    done
done
run record full --dry-run
run record full 2>err
[[ $(grep 'TEST Play' err) == 'TEST Play 007' ]]
jq -e '(.completed|length)==7' full/.playlist-AB.json >/dev/null
shasum -a 256 -c before
echo 'PASS MP3 ID3v2.3/4 full and cut, compilation 0/1/missing, custom tags, packets, passthrough, pending and completed conflicts'
