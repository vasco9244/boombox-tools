import Foundation
import Darwin
import iTunesLibrary

struct Failure: LocalizedError {
    let message: String
    var exitCode: Int32 = 1
    var errorDescription: String? { message }
}
func report(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
func check(_ ok: Bool, _ label: String) throws {
    guard ok else { throw Failure(message: "FAIL " + label) }
    print("PASS " + label)
}
func reject(_ label: String, _ expected: String, _ body: () throws -> Void) throws {
    do { try body() } catch {
        if !error.localizedDescription.contains(expected) {
            throw Failure(message: "FAIL \(label) unexpected error: \(error.localizedDescription)")
        }
        print("PASS " + label)
        return
    }
    throw Failure(message: "FAIL accepted " + label)
}

// A different physical file for each ID. Even the stale rows have valid audio.
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let audio = try Data(contentsOf: root.appendingPathComponent("sample.m4a"))
let albumName = "合成アルバム"
func makeTrack(_ id: Int, _ number: Int) throws -> Track {
    let file = root.appendingPathComponent("テスト \(id).m4a")
    try audio.write(to: file, options: .withoutOverwriting)
    return Track(title: "Song \(number)", id: String(format: "%016llX", id), protected: false,
                 song: true, location: file, totalTime: 1.25, originalTrack: number, librarySampleRate: 44100)
}
func album(_ tracks: [Track], id: String = "0000000000000A01") -> MusicCollection {
    MusicCollection(kind: .album, id: id, name: albumName, artist: "", items: [], syntheticTracks: tracks)
}

typealias Row = [String: Any]
func row(_ t: Track) -> Row {
    ["id": t.id, "title": t.title, "album": albumName, "artist": "", "albumArtist": "",
     "disc": t.originalDisc, "track": t.originalTrack, "duration": t.totalTime, "start": t.startTime,
     "finish": t.trimEnd ?? t.totalTime, "location": t.location?.path ?? "",
     "sampleRate": t.librarySampleRate, "mediaKind": "song", "compilation": t.albumCompilation]
}
func absent(_ t: Track) -> Row { ["id": t.id, "count": 0] }
func snapshot(_ rows: [Row], checks: [Row] = []) -> AlbumLookup {
    { _, _ in try JSONSerialization.data(withJSONObject: ["status": "ok", "rows": rows, "checks": checks]) }
}
func resolve(_ api: [Track], _ lookup: @escaping AlbumLookup) throws -> [Track] {
    let target = album(api)
    return try target.resolved(in: [target], lookup: lookup).tracks
}

let current = try (1...68).map { try makeTrack($0, $0) }
let stale = try [4, 11, 63].map { try makeTrack(100 + $0, $0) }
let api = album(stale + current.reversed())
let resolved = try api.resolved(in: [api]) { name, ids in
    guard name == albumName, ids.count == 71, Set(ids) == Set((current + stale).map(\.id)) else {
        throw Failure(message: "FAIL requested album or IDs")
    }
    return try snapshot(current.map(row), checks: stale.map(absent))(name, ids)
}
try check(resolved.collection.count == 68 && resolved.tracks.map(\.id) == current.map(\.id),
          "71 API rows resolve to 68 current IDs in track order with all disc numbers omitted")
try check(try stale.allSatisfy { try Data(contentsOf: $0.location!) == audio }, "stale files remain untouched")

let a = current[0], b = current[1]
let subset = try resolve([b, a], snapshot([row(a)], checks: [absent(b)]))
try check(subset.map(\.id) == [a.id], "stale non-colliding row excluded")
let peer = try makeTrack(201, 1)
let other = album([peer], id: "0000000000000A02")
let selected = album([a])
try check(try resolve([a], snapshot([row(a)])).first?.albumCompilation == false, "accept compilation false")
var compiled = b
compiled.albumCompilation = true
let mixed = try resolve([a, compiled], snapshot([row(compiled), row(a)]))
try check(mixed.map(\.albumCompilation) == [false, true], "per-track compilation flags follow IDs")
try reject("selected track compilation changed", "compilation flag") {
    var changed = row(b)
    changed["compilation"] = true
    _ = try resolve([a, b], snapshot([row(a), changed]))
}
try reject("same-name album compilation changed with identical album artist", "membership") {
    var changed = row(peer)
    changed["compilation"] = true
    _ = try selected.resolved(in: [other, selected], lookup: snapshot([changed, row(a)]))
}
var compiledPeer = peer
compiledPeer.albumCompilation = true
let sibling = album([compiledPeer], id: other.id)
let distinct = try selected.resolved(in: [sibling, selected], lookup: snapshot([row(a), row(compiledPeer)]))
try check(distinct.tracks.map(\.id) == [a.id], "different compilation flags on two consistent same-name albums")
try reject("same-name album compilation changed from true to false", "membership") {
    _ = try selected.resolved(in: [sibling, selected], lookup: snapshot([row(a), row(peer)]))
}
for (label, invalid) in [("missing", nil), ("null", NSNull()), ("zero", 0), ("one", 1),
                         ("string", "false"), ("array", [])] as [(String, Any?)] {
    var malformed = row(a)
    malformed["compilation"] = invalid
    try reject("invalid compilation: " + label, "Invalid") {
        _ = try resolve([a], snapshot([malformed]))
    }
}
let one = try selected.resolved(in: [other, selected], lookup: snapshot([row(peer), row(a)]))
try check(one.collection.id == selected.id && one.tracks.map(\.id) == [a.id],
          "same album name, title and numbers cannot override album membership")
try reject("same-name album membership changed", "membership") {
    var moved = row(peer)
    moved["albumArtist"] = "Changed"
    _ = try selected.resolved(in: [other, selected], lookup: snapshot([moved, row(a)]))
}
try reject("one media ID in two same-name albums", "Ambiguous") {
    let ambiguous = album([a], id: other.id)
    _ = try selected.resolved(in: [selected, ambiguous], lookup: snapshot([row(a)]))
}
try reject("genuine duplicate numbers", "Duplicate number") {
    _ = try resolve([a, peer], snapshot([row(a), row(peer)]))
}
var missing = b
missing.originalTrack = 0
try reject("missing number after reconciliation", "Missing number") {
    _ = try resolve([a, missing], snapshot([row(a), row(missing)]))
}
try reject("new Music row without API membership", "membership") {
    _ = try resolve([a], snapshot([row(a), row(b)]))
}
try reject("still present under another album", "still exists") {
    _ = try resolve([a, b], snapshot([row(a)], checks: [["id": b.id, "count": 1]]))
}
try reject("all rows explicitly absent", "No tracks left") {
    _ = try resolve([a], snapshot([], checks: [absent(a)]))
}
try reject("missing global lookup", "Invalid") { _ = try resolve([a, b], snapshot([row(a)])) }
try reject("wrong ID in zero-match confirmation", "Invalid") {
    _ = try resolve([a, b], snapshot([row(a)], checks: [absent(peer)]))
}
try reject("duplicate zero-match confirmation", "Invalid") {
    _ = try resolve([a, b], snapshot([row(a)], checks: [absent(b), absent(b)]))
}
try reject("duplicate media ID in Music", "Invalid") { _ = try resolve([a], snapshot([row(a), row(a)])) }
try reject("duplicate media ID in API", "mismatch") { _ = try resolve([a, a], snapshot([row(a)])) }
try reject("failed query cannot be treated as zero", "Could not read") {
    _ = try resolve([a]) { _, _ in throw Failure(message: "I/O error") }
}

var trimmed = b
trimmed.startTime = 0.125
trimmed.stopTime = 1.125
let retained = try resolve([trimmed], snapshot([row(trimmed)]))
try check(retained.first?.startTime == 0.125 && retained.first?.trimEnd == 1.125, "keep API playback bounds")
var seconds = row(trimmed)
seconds["finish"] = 1.125009
try check(try resolve([trimmed], snapshot([seconds])).count == 1, "Music seconds rounded to API milliseconds")
seconds["finish"] = 1.126
try reject("one millisecond change to an explicit finish", "disagree") {
    _ = try resolve([trimmed], snapshot([seconds]))
}
seconds = row(a)
seconds["finish"] = a.totalTime + 1
try reject("a later finish is not an unset finish", "disagree") {
    _ = try resolve([a], snapshot([seconds]))
}
let cloud = Track(title: "Protected", id: "0000000000000C01", protected: true, song: true,
                  location: nil, totalTime: 1.25, originalTrack: 1)
var fullDuration = row(cloud)
fullDuration["finish"] = 0
let unchanged = try resolve([cloud], snapshot([fullDuration]))
try check(unchanged.first?.protected == true && unchanged.first?.location == nil,
          "preserve API protection, absent location and default finish")
let changes: Row = ["title": "Changed", "artist": "B", "album": "New", "albumArtist": "C", "mediaKind": "music video",
                    "disc": 3, "track": 7, "location": b.location!.path, "sampleRate": 48000,
                    "duration": 3.5, "start": 0.5, "finish": 0.75]
for key in changes.keys.sorted() {
    var changed = row(a)
    changed[key] = changes[key]
    try reject("same media ID with changed " + key, key == "album" ? "membership" : "disagree") {
        _ = try resolve([a], snapshot([changed]))
    }
}
for (status, reason) in [("denied", "denied"), ("timeout", "timed out"), ("failed", "Could not read"), ("changed", "changed")] {
    try reject("Music " + status, reason) {
        _ = try resolve([a]) { _, _ in try JSONSerialization.data(withJSONObject: ["status": status]) }
    }
}
try reject("invalid JSON", "Invalid") { _ = try resolve([a]) { _, _ in Data("{".utf8) } }
var malformed = row(a)
malformed.removeValue(forKey: "location")
try reject("missing location field", "Invalid") { _ = try resolve([a], snapshot([malformed])) }

let playlist = MusicCollection(kind: .playlist, id: "0000000000000B01", name: albumName, artist: "",
                               items: [], syntheticTracks: [a, b, a])
let sequence = try playlist.resolved(in: [selected, playlist]) { _, _ in
    throw Failure(message: "FAIL playlist must not request a Music snapshot")
}
try check(sequence.tracks.map(\.id) == [a.id, b.id, a.id], "playlist order and repetitions")
let fixture = try album([b, a]).resolved(in: [])
try check(fixture.tracks.map(\.id) == [a.id, b.id], "ordinary synthetic album requires no lookup")
