// Synthetic ID3v2.3 inputs and independent acceptance checks. No product code.
import Foundation
import AVFoundation

func bytes(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }
func word(_ n: Int, width: Int = 8) -> Data {
    Data((0...3).reversed().map { UInt8((n >> ($0 * width)) & ((1 << width) - 1)) })
}
func frame(_ key: String, _ value: Data) -> Data {
    Data(key.utf8) + word(value.count) + Data([0,0]) + value
}
func text(_ key: String, _ value: String) -> Data { frame(key, Data([0]) + Data(value.utf8)) }

let cover = try bytes("cover.jpg")
let audio = try bytes("audio.mp3")
precondition(!audio.starts(with: "ID3".utf8) && cover.suffix(2) == Data([255,217]))
let picture = frame("APIC", Data([0]) + Data("image/jpeg\0".utf8) + Data([3,0]) + cover)
let title = text("TIT2","Song"), artist = text("TPE1","Artist")
let on = text("TCMP","1"), off = text("TCMP","0")
let yes = text("TXXX","compilation\0" + "1"), no = text("TXXX","compilation\0" + "0")
let cases: [([Data], [String])] = [
    ([picture], []), ([picture,title], []), ([title,picture], []),
    ([title,picture,artist], []), ([artist,picture,title], []),
    ([picture,title,artist], []), ([title,artist,picture], []),
    ([picture,off], ["0"]), ([picture,on], ["1"]),
    ([picture,on,no], ["0"]), ([picture,off,yes], ["0"]),
    ([picture,no,on], ["0"]), ([picture,yes,off], ["0"]),
    ([on,picture,no], ["0"]), ([yes,picture,off], ["0"])
]

func makeTag(_ frames: [Data], unsync: Bool, padding: Int = 1024, extended: Bool = false) -> Data {
    let header = extended ? word(6) + Data([0,0]) + word(padding) : Data()
    let raw = header + frames.reduce(Data(), +) + Data(repeating: 0, count: padding)
    var body = Data()
    for (i, byte) in raw.enumerated() {
        body.append(byte)
        if unsync && byte == 255 && (i+1 == raw.count || raw[i+1] == 0 || raw[i+1] >= 224) { body.append(0) }
    }
    precondition(!unsync || body.count > raw.count)
    let flags: UInt8 = (unsync ? 128 : 0) | (extended ? 64 : 0)
    return Data([73,68,51,3,0,flags]) + word(body.count, width: 7) + body
}

// Read the encoded output by physical frame boundaries. Do not use FFmpeg
// for either side of the artwork or title/artist comparison.
func check(_ path: String, names: [String], artists: [String], expected: [String], artwork: [Data]) async throws {
    let data = try bytes(path)
    precondition(data.starts(with: [73,68,51,3,0,0]))
    let end = 10 + data[6..<10].reduce(0) { $0 * 128 + Int($1) }
    var i = 10, images = [Data](), tags = [String:[String]]()
    while i < end && data[i] != 0 {
        let id = String(decoding: data[i..<i+4], as: UTF8.self)
        let n = data[i+4..<i+8].reduce(0) { $0 * 256 + Int($1) }
        precondition(n > 0 && i+10+n <= end)
        let body = data.subdata(in: i+10..<i+10+n)
        if id == "APIC" {
            let kind = body[1...].firstIndex(of: 0)! + 1
            precondition(body[kind] == 3)
            let width = [1,2].contains(body[0]) ? 2 : 1
            var pos = kind + 1
            while !body[pos..<pos+width].allSatisfy({$0 == 0}) { pos += width }
            images.append(Data(body[(pos+width)...]))
        } else if ["TCMP","TXXX","TIT2","TPE1"].contains(id) {
            let enc: [String.Encoding] = [.isoLatin1,.utf16,.utf16BigEndian,.utf8]
            let value = String(data: body.dropFirst(),encoding: enc[Int(body[0])])!
                .trimmingCharacters(in: CharacterSet(charactersIn:"\0\u{feff}"))
            if id == "TXXX" {
                let key = value.components(separatedBy:"\0")[0].trimmingCharacters(in:.whitespacesAndNewlines)
                precondition(!["tcmp","compilation"].contains(key.lowercased()))
            }
            tags[id,default:[]].append(value)
        }
        i += 10+n
    }
    guard images == artwork, tags["TIT2",default:[]] == names,
          tags["TPE1",default:[]] == artists, tags["TCMP",default:[]] == expected else {
        print("FAIL",path,"APIC",images.map(\.count),"expected",artwork.map(\.count),tags)
        exit(1)
    }
    let av = try await AVURLAsset(url:URL(fileURLWithPath:path)).loadMetadata(for:.id3Metadata)
    var pictures = [Data](), strings = [String:[String]]()
    for item in av {
        guard let key = item.identifier?.rawValue else { continue }
        if key == "id3/APIC" { pictures.append(try await item.load(.dataValue) ?? Data()) }
        if key == "id3/TIT2" || key == "id3/TPE1" { strings[key,default:[]].append(try await item.load(.stringValue) ?? "") }
    }
    precondition(pictures == artwork && strings["id3/TIT2",default:[]] == names && strings["id3/TPE1",default:[]] == artists)
}

func exercise(_ file: String, _ tag: Data, _ names: [String], _ artists: [String], _ flags: [String], artwork: [Data] = [cover]) async throws {
    let input = tag + audio
    if CommandLine.arguments.last == "generate" {
        try input.write(to: URL(fileURLWithPath:"encode/"+file), options:.withoutOverwriting)
        return
    }
    for prefix in ["encode","copy","copy/converted"] {
        let got = try bytes(prefix+"/"+file)
        precondition(got == input)
    }
    try await check("encode/converted/"+file, names:names, artists:artists, expected:flags, artwork:artwork)
}

for (i, test) in cases.enumerated() {
    for unsync in [true,false] {
        let file = "\(i)-\(unsync ? "unsync":"plain").mp3"
        try await exercise(file, makeTag(test.0, unsync:unsync),
                           test.0.contains(title) ? ["Song"] : [],
                           test.0.contains(artist) ? ["Artist"] : [], test.1)
    }
}

// Escaping the UTF-16 BOM can hide the picture stream from the initial probe.
let song = frame("TIT2", Data([1]) + "テスト曲".data(using:.utf16)!)
let singer = frame("TPE1", Data([1]) + "歌手".data(using:.utf16)!)
let art = frame("APIC", Data([1]) + Data("image/jpeg\0".utf8) + Data([3,255,254,0,0]) + cover)
for (i, frames) in [[song,art,singer], [song,singer,art], [art,song,singer]].enumerated() {
    for padding in [0,1024] {
        for ext in [true,false] {
            let tag = makeTag(frames,unsync:true,padding:padding,extended:ext)
            try await exercise("utf16-\(i)-\(padding)-\(ext).mp3", tag, ["テスト曲"], ["歌手"], [])
        }
    }
}

// The input order and picture descriptions are independent of APIC type.
let other = try bytes("other.jpg")
precondition(other != cover && other.suffix(2) == Data([255,217]))
func apic(_ type: UInt8, _ description: String, _ image: Data) -> Data {
    frame("APIC", Data([0]) + Data("image/jpeg\0".utf8) + Data([type]) +
          Data(description.utf8) + Data([0]) + image)
}
let front = apic(3, "Front", cover), alt = apic(0, "Other", other), back = apic(4, "Back", other)
let unsupported = frame("APIC", Data([0]) + Data("image/gif\0".utf8) + Data([3]) +
                        Data("Preview\0".utf8) + (try bytes("other.gif")))
let layouts: [(String, [Data], [Data])] = [
    ("other-front", [alt,front], [cover]), ("front-other", [front,alt], [cover]),
    ("back-front", [back,front], [cover]), ("front-back", [front,back], [cover]),
    ("only-front", [front], [cover]), ("only-other", [alt], [other]),
    ("other-back", [alt,back], []), ("back-other", [back,alt], []),
    ("gif-only", [unsupported], []), ("gif-front", [unsupported,front], [cover])
]
for (name, frames, expected) in layouts {
    for unsync in [false,true] {
        let tag = makeTag(frames + [title,artist], unsync:unsync)
        try await exercise("\(name)-\(unsync ? "unsync":"plain").mp3", tag, ["Song"], ["Artist"], [], artwork:expected)
    }
}

// A missing APIC is a positive expectation, even when the tag is empty.
// PRIV supplies a real escape without adding a picture or a text field.
let opaque = frame("PRIV", Data("example.test\0".utf8) + Data([255,224,0,17]))
let noFront: [(String, [Data], Bool)] = [
    ("text", [title,artist], false),
    ("private-plain", [opaque,title,artist], false),
    ("private-unsync", [opaque,title,artist], true),
    ("back-plain", [back,title,artist], false),
    ("back-unsync", [back,title,artist], true),
    ("title-only", [title], false), ("artist-only", [artist], false),
    ("neither-plain", [opaque], false), ("neither-unsync", [opaque], true)
]
for (name, frames, unsync) in noFront {
    try await exercise("\(name).mp3", makeTag(frames, unsync:unsync),
                       frames.contains(title) ? ["Song"] : [],
                       frames.contains(artist) ? ["Artist"] : [], [], artwork:[])
}
// A writer may set the unsynchronisation flag even if there are no
// frames to escape. Keep makeTag's real-escape requirement for other tests.
let emptyTags: [(String, UInt8, Int)] = [
    ("empty", 0, 0), ("empty-unsync", 0x80, 0),
    ("padded", 0, 16), ("padded-unsync", 0x80, 16)
]
for (name, flag, length) in emptyTags {
    let tag = Data([73,68,51,3,0,flag]) + word(length, width:7) + Data(repeating:0, count:length)
    try await exercise("\(name).mp3", tag, [], [], [], artwork:[])
}

// The fault shim captures the actual encoded file, not just the argument list.
// Prove that each failure involved the intended change, with valid audio tags.
if CommandLine.arguments.last == "check" {
    for (name, frames, _) in noFront {
        try await check("extra-\(name)/interim.mp3",
                        names:frames.contains(title) ? ["Song"] : [],
                        artists:frames.contains(artist) ? ["Artist"] : [],
                        expected:[], artwork:[cover])
    }
    for (name, _, _) in emptyTags {
        try await check("extra-\(name)/interim.mp3", names:[], artists:[], expected:[], artwork:[cover])
        try await check("add-title-\(name)/interim.mp3", names:["Unexpected"], artists:[], expected:[], artwork:[])
        try await check("add-artist-\(name)/interim.mp3", names:[], artists:["Unexpected"], expected:[], artwork:[])
    }
    for variant in ["plain", "unsync"] {
        for field in ["title", "artist", "text"] {
            try await check("drop-\(field)-\(variant)/interim.mp3",
                            names:field == "artist" ? ["Song"] : [],
                            artists:field == "title" ? ["Artist"] : [],
                            expected:[], artwork:[cover])
        }
    }
}
