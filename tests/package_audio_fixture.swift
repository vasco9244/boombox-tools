// Synthetic manifests and ISO BMFF metadata only. No media samples or encryption material.
import Foundation

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
func word(_ n: Int, width: Int = 4) -> Data {
    Data((0..<width).reversed().map { UInt8(truncatingIfNeeded: n >> ($0 * 8)) })
}
func text(_ s: String) -> Data { Data(s.utf8) }
func zeros(_ n: Int) -> Data { Data(repeating: 0, count: n) }
func box(_ type: String, _ body: Data) -> Data { word(body.count + 8) + text(type) + body }

func entry(_ rate: Int, _ depth: Int, original: String = "alac") -> Data {
    // stsd's legacy sample-size field may say 16 even for a 24-bit codec configuration.
    let header = zeros(6) + word(1, width: 2) + zeros(8) + word(2, width: 2) +
        word(16, width: 2) + zeros(4) + word(min(rate, 65535) << 16)
    let settings = zeros(4) + word(4096) + Data([0, UInt8(depth), 40, 10, 14, 2]) +
        word(255, width: 2) + zeros(8) + word(rate)
    return box("enca", header + box("alac", settings) + box("sinf", box("frma", text(original))))
}

func track(_ id: Int, _ kind: String, entries: [Data]) -> Data {
    let stsd = box("stsd", zeros(4) + word(entries.count) + entries.reduce(Data(), +))
    let handler = box("hdlr", zeros(8) + text(kind) + zeros(12))
    let mdia = box("mdia", handler + box("minf", box("stbl", stsd)))
    return box("trak", box("tkhd", zeros(12) + word(id) + zeros(64)) + mdia)
}
func initialization(original: String = "alac") -> Data {
    let unused = entry(192000, 32)
    let audio = track(7, "soun", entries: [entry(44100, 16), entry(48000, 24, original: original), entry(96000, 24)])
    let defaults = box("trex", zeros(4) + word(7) + word(3) + zeros(12))
    return box("ftyp", text("iso5") + zeros(4)) + box("moov", track(1, "vide", entries: [unused]) +
        track(2, "soun", entries: [unused]) + audio + box("mvex", defaults))
}
func fragment(_ index: Int?, id: Int = 7) -> Data {
    let selected = index.map { zeros(8) + word($0) } ?? Data() // optional base_data_offset precedes index
    let tfhd = box("tfhd", word(index == nil ? 0 : 3) + word(id) + selected)
    let trun = box("trun", zeros(4) + word(1))
    return box("moof", box("traf", tfhd + trun)) + box("mdat", text("not a source of format metadata"))
}
var rows: [[String: Any]] = []
func make(_ name: String, original: String = "alac", fragments: [Data], initPath: String = "map",
          initBytes: Data? = nil, symlink: Bool = false, secondMap: Bool = false) throws {
    let root = output.appendingPathComponent(name + ".movpkg"), stream = root.appendingPathComponent("media")
    try FileManager.default.createDirectory(at: stream, withIntermediateDirectories: true)
    try text("<MoviePackage><BootImage>start.xml</BootImage></MoviePackage>").write(to: root.appendingPathComponent("root.xml"))
    try text("<HLSMoviePackage><Streams><Stream Path=\"media\"><Complete>YES</Complete></Stream></Streams></HLSMoviePackage>").write(to: root.appendingPathComponent("start.xml"))
    try text("<HLSPersistentStreamInfoRoot><BootImage>metadata.xml</BootImage></HLSPersistentStreamInfoRoot>").write(to: stream.appendingPathComponent("StreamInfoRoot.xml"))
    let links = fragments.indices.map { "<SEG PATH=\"part\($0)\"/>" }.joined()
    let maps = "<ISEG PATH=\"\(initPath)\"/>" + (secondMap ? "<ISEG PATH=\"other\"/>" : "")
    try text("<StreamInfo><Complete>YES</Complete><MediaInitializationSegments>\(maps)</MediaInitializationSegments><MediaSegments>\(links)</MediaSegments></StreamInfo>")
        .write(to: stream.appendingPathComponent("metadata.xml"))
    let decoy = root.appendingPathComponent("unused.initfrag")
    try initialization().write(to: decoy)
    let map = stream.appendingPathComponent("map")
    if symlink { try FileManager.default.createSymbolicLink(at: map, withDestinationURL: decoy) }
    else { try (initBytes ?? initialization(original: original)).write(to: map) }
    for (i, part) in fragments.enumerated() { try part.write(to: stream.appendingPathComponent("part\(i)")) }
    rows.append(["id":String(format:"%016X",rows.count+1),"title":name,"file":name+".movpkg","seconds":1,"protected":true,
                 "librarySampleRate":name == "RateChanges" ? 44100 : 0])
}
try make("Explicit", fragments:[fragment(2)])
try make("Default", fragments:[fragment(nil)])
try make("RateChanges", fragments:[fragment(2) + fragment(3)])
try make("DepthChanges", fragments:[fragment(1),fragment(2)])
try make("OtherCodec", original:"mp4a", fragments:[fragment(2)])
try make("BadIndex", fragments:[fragment(4)])
try make("WrongTrack", fragments:[fragment(1, id:1)])
try make("BadMap", fragments:[fragment(1)], initBytes:word(1)+text("moov")+Data(repeating:255,count:8))
try make("Traversal", fragments:[fragment(1)], initPath:"../unused.initfrag")
try make("Symlink", fragments:[fragment(1)], symlink:true)
try make("AmbiguousMaps", fragments:[fragment(1)], secondMap:true)
let catalog: [[String:Any]] = [["kind":"playlist","name":"Packages","id":"000000000000ABCD","tracks":rows]]
try JSONSerialization.data(withJSONObject: catalog).write(to: output.appendingPathComponent("catalog.json"))
