#!/bin/bash
# Mixed playlist and ordinary albums. Exercise the package, including constrained MP3.
set -euo pipefail
bin=$(cd "${BOOMBOX_TEST_PACKAGE:?}/bin" && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/converted-mp3.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'echo "converted MP3 failed at $LINENO" >&2' ERR
cd "$work"
export XDG_CONFIG_HOME=$PWD/config
mkdir src limited ordinary
ff() { ffmpeg -nostdin -v error -xerror -n "$@"; }
ff -f lavfi -i color=red:s=80x80 -frames:v 1 cover.jpg
song() {
    local tone=$1 codec=$2 path=$3
    shift 3
    ff -f lavfi -i "sine=frequency=$tone:duration=2" -metadata title="Song $tone" \
        -metadata artist="Singer $tone" -c:a "$codec" "$@" "$path"
}
song 440 alac src/a.m4a
song 550 libmp3lame src/b.mp3 -metadata custom_note=Keep
song 660 flac src/c.flac -metadata custom_note=Keep
song 770 aac src/d.m4a
song 880 alac src/r.m4a
cat >src/catalog.json <<'JSON'
[{"kind":"playlist","name":"Mix","id":"AB","tracks":[
 {"id":"A","title":"ALAC","file":"a.m4a","seconds":2},
 {"id":"B","title":"MP3","file":"b.mp3","seconds":2},
 {"id":"C","title":"FLAC","file":"c.flac","seconds":2},
 {"id":"D","title":"AAC","file":"d.m4a","seconds":2},
 {"id":"R","title":"Record","file":"r.m4a","seconds":2,"protected":true}]}]
JSON
shasum -a 256 src/* >before
"$bin/boombox-config" --playlist-album-artist DJ
for command in export record; do
    "$bin/boombox-$command" --self-test-catalog "$PWD/src" --playlist-id AB --output out
done
cp out/002*.mp3 limited/
# Put opposing native and free-form flags in both orders. A demuxer can
# report only the first one. Keep a second input for the byte-copy path.
mkdir passthrough
ff -f lavfi -i sine=duration=1 -c:a libmp3lame -id3v2_version 0 clean.mp3
swift - <<'SWIFT'
import Foundation
let audio = try Data(contentsOf: URL(fileURLWithPath: "clean.mp3"))
precondition(!audio.starts(with: "ID3".utf8))
func frame(_ key: String, _ value: String) -> Data {
    let body = Data([0]) + Data(value.utf8)
    return Data(key.utf8) + Data([0,0,0,UInt8(body.count),0,0]) + body
}
for version: UInt8 in [3,4] {
    let yes = frame("TCMP","1"), no = frame("TCMP","0")
    let on = frame("TXXX","compilation\0" + "1"), off = frame("TXXX","compilation\0" + "0")
    let cases = ["off-a":yes+off, "off-b":off+yes, "off-c":no+on, "off-d":on+no,
                 "off-space":yes+frame("TXXX"," tCmp \0no"), "off-single":no,
                 "on-single":yes, "unset":Data()]
    for (name, flags) in cases {
        let tag = flags + frame("TXXX","custom_note\0Keep")
        precondition(tag.count < 128) // identical frame sizes under v2.3 and v2.4
        let header = Data("ID3".utf8) + Data([version,0,0,0,0,0,UInt8(tag.count)])
        try (header + tag + audio).write(to: URL(fileURLWithPath:"limited/\(name)-\(version).mp3"))
    }
}
SWIFT
cp limited/*.mp3 passthrough/
song 220 flac ordinary/unset.flac
for value in 0 invalid; do song 220 flac "ordinary/$value.flac" -metadata compilation="$value"; done
ff -i src/c.flac -i cover.jpg -map 0:a -map 1:v -c copy -disposition:v attached_pic \
    -metadata compilation=1 -metadata TCMP=1 ordinary/duplicate.flac
ff -i src/c.flac -c copy -metadata compilation=0 -metadata TCMP=1 ordinary/conflict.flac
shasum -a 256 out/*.* limited/* ordinary/* passthrough/* >>before
for dir in out ordinary passthrough; do (cd "$dir"; "$bin/boombox-convert" --format mp3); done
(cd limited; "$bin/boombox-convert" --format mp3 --max-sample-rate 32000)
cmp out/002*.mp3 out/converted/002*.mp3
for path in limited/*.mp3; do
    name=${path##*/}
    cmp "$path" "passthrough/converted/$name"
    ffprobe -v error -show_entries stream=sample_rate:format_tags -of json "limited/converted/$name" |
        jq -e '.streams[0].sample_rate=="32000" and .format.tags.custom_note=="Keep"' >/dev/null
done
[[ $(ffprobe -v error -select_streams a:0 -show_entries stream=sample_rate -of csv=p=0 limited/converted/002*.mp3) == 32000 ]]
ff -i ordinary/converted/duplicate.mp3 -map 0:v -c copy -frames:v 1 -f image2pipe - | cmp - cover.jpg
for path in out/converted/003* limited/converted/002* ordinary/converted/duplicate.mp3; do
    ffprobe -v error -show_entries format_tags -of json "$path" |
        jq -e '.format.tags|with_entries(.key|=ascii_downcase)|.custom_note=="Keep"' >/dev/null
done
for i in {1..5}; do
    ffprobe -v error -show_entries format_tags -of json out/converted/00"$i"*.mp3 |
        jq -e --arg i "$i" --arg tone "$((330+i*110))" '.format.tags|with_entries(.key|=ascii_downcase)|
          .compilation=="1" and .title=="Song "+$tone and .artist=="Singer "+$tone and
          .album=="Mix" and .album_artist=="DJ" and .disc=="1/1" and .track==$i+"/5"' >/dev/null
done
# Check the actual frames. A demuxer that merges aliases would hide this regression.
swift - out/converted/*.mp3 limited/converted/*.mp3 ordinary/converted/*.mp3 <<'SWIFT'
import AVFoundation
import Foundation

func number(_ data: Data, bits: Int) -> Int { data.reduce(0) { ($0 << bits) + Int($1) } }
let encodings: [String.Encoding] = [.isoLatin1, .utf16, .utf16BigEndian, .utf8]
let paths = CommandLine.arguments.dropFirst()
guard paths.count == 11 + 16 else { exit(1) }
for path in paths {
    let url = URL(fileURLWithPath: path)
    let data = try Data(contentsOf: url)
    guard data.starts(with: "ID3".utf8), [3, 4].contains(data[3]) else { exit(1) }
    let end = 10 + number(data[6..<10], bits: 7)
    var offset = 10, flags = [String](), aliases = [String]()
    while offset < end && data[offset] != 0 {
        let id = String(decoding: data[offset..<offset+4], as: UTF8.self)
        let size = number(data[offset+4..<offset+8], bits: data[3] == 3 ? 8 : 7)
        if id == "TCMP" || id == "TXXX" {
            let text = String(data: data[offset+11..<offset+10+size],
                              encoding: encodings[Int(data[offset+10])])!
                .trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
            if id == "TCMP" { flags.append(text) }
            else if let key = text.components(separatedBy: "\0").first,
                    ["compilation", "tcmp"].contains(key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) { aliases.append(key) }
        }
        offset += 10 + size
    }
    let metadata = try await AVURLAsset(url: url).loadMetadata(for: .id3Metadata)
    let found = metadata.filter { $0.identifier?.rawValue == "id3/TCMP" }.count
    let name = url.lastPathComponent
    let expected: [String]
    if name == "unset.mp3" || name.hasPrefix("unset-") { expected = [] }
    else if ["0.mp3", "invalid.mp3", "conflict.mp3"].contains(name) || name.hasPrefix("off-") { expected = ["0"] }
    else { expected = ["1"] }
    print(path, "TCMP", flags, "aliases", aliases, "AVFoundation", found)
    guard flags == expected, aliases.isEmpty, found == expected.count else { exit(1) }
}
SWIFT
shasum -a 256 -c before
echo 'PASS MP3 conversion and passthrough, native compilation frames, artwork and custom tags'
