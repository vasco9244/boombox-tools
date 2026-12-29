import Foundation
import iTunesLibrary

typealias AlbumLookup = (String, [String]) throws -> Data

func readMusicAlbum(_ name: String, _ ids: [String]) throws -> Data {
    struct Request: Encodable { let album: String, ids: [String] }
    #if BOOMBOX_UNIFIED
    let script = try resource("album_snapshot.js")
    #else
    guard let script = Bundle.main.url(forResource: "album_snapshot", withExtension: "js") else {
        throw Failure(message: "Music album lookup script missing")
    }
    #endif
    let input = try JSONEncoder().encode(Request(album: name, ids: ids))
    return try ImportProcesses.output(URL(fileURLWithPath: "/usr/bin/osascript"),
        ["-l", "JavaScript", script.path], input: input, timeout: 120,
        cancelled: { cancellation.requested })
}

// Every field is required, including the explicit empty string for no local file.
// Never replace individual properties of a Track with values from a different snapshot.
private struct AlbumSnapshot: Decodable {
    struct Check: Decodable { let id: String, count: Int }
    struct Row: Decodable {
        let id, title, album, artist, albumArtist, location, mediaKind: String
        let compilation: Bool
        let disc, track, sampleRate: Int
        let duration, start, finish: Double

        func differences(from value: Track, in selected: MusicCollection) -> [String] {
            let item = value.mediaItem
            let apiAlbumArtist = item == nil ? selected.albumArtist : item?.album.albumArtist
            var fields = [String]()
            if album != selected.name || (item != nil && item?.album.title != album) { fields.append("album") }
            if albumArtist != (apiAlbumArtist ?? "") { fields.append("album artist") }
            if compilation != value.albumCompilation { fields.append("compilation flag") }
            if artist != (item?.artist?.name ?? "") { fields.append("artist") }
            if title != value.title { fields.append("title") }
            if !value.song || mediaKind != "song" { fields.append("media type") }
            if disc != value.originalDisc || track != value.originalTrack { fields.append("disc and track numbers") }
            if sampleRate != value.librarySampleRate { fields.append("sample rate") }
            if location != (value.location?.path ?? "") || value.location?.isFileURL == false { fields.append("file location") }
            // ITLibrary supplies milliseconds. Music reports seconds, and an
            // untrimmed finish may be the duration rather than zero.
            func equalTime(_ a: Double, _ b: Double) -> Bool {
                (a * 1000).rounded() == (b * 1000).rounded()
            }
            if !equalTime(duration, value.totalTime) { fields.append("duration") }
            if !equalTime(start, value.startTime) { fields.append("start time") }
            let end = finish == 0 ? duration : finish
            if !equalTime(end, value.stopTime == 0 ? value.totalTime : value.stopTime) { fields.append("stop time") }
            return fields
        }
    }
    let status: String
    let rows: [Row]?
    let checks: [Check]?
}

private func validAlbumIdentifier(_ id: String) -> Bool {
    id.utf8.count == 16 && id.allSatisfy(\.isHexDigit) && id == id.uppercased() && id != "0000000000000000"
}

func reconciledAlbum(_ selected: MusicCollection, tracks: [Track], catalog: [MusicCollection],
                     lookup: AlbumLookup) throws -> [Track] {
    try cancellation.check()
    let ids = tracks.map(\.id)
    let expected = Set(ids)
    guard validAlbumIdentifier(selected.id), ids.allSatisfy(validAlbumIdentifier),
          expected.count == ids.count else {
        throw Failure(message: "Album mismatch. Invalid or duplicate album or track ID in the API.")
    }

    // Music's scripting dictionary has no album persistent ID. Use the title
    // only to scope the query; membership always comes from the API ID map.
    var owners: [String: (album: String, artist: String, compilation: Bool)] = [:]
    for track in tracks { owners[track.id] = (selected.id, selected.albumArtist ?? "", track.albumCompilation) }
    for other in catalog where other.kind == .album && other.name == selected.name && other.id != selected.id {
        let members = other.syntheticTracks?.map { ($0.id, other.albumArtist ?? "", $0.albumCompilation) } ?? other.items.map {
            (String(format: "%016llX", $0.persistentID.uint64Value), $0.album.albumArtist ?? "", $0.album.isCompilation)
        }
        for (id, artist, compilation) in members {
            guard other.complete, validAlbumIdentifier(other.id), validAlbumIdentifier(id), owners[id] == nil else {
                throw Failure(message: "Ambiguous membership in albums with the same name.")
            }
            owners[id] = (other.id, artist, compilation)
        }
    }

    let data: Data
    do { data = try lookup(selected.name, ids) }
    catch {
        try cancellation.check()
        throw Failure(message: "Could not read Music album data. \(error.localizedDescription)")
    }
    try cancellation.check()
    let invalid = Failure(message: "Invalid album response from Music.")
    guard let snapshot = try? JSONDecoder().decode(AlbumSnapshot.self, from: data) else { throw invalid }
    switch snapshot.status {
    case "ok": break
    case "denied": throw Failure(message: "Music access denied. Check Automation permissions.")
    case "timeout": throw Failure(message: "Music album lookup timed out.")
    case "failed": throw Failure(message: "Could not read Music album data.")
    case "changed": throw Failure(message: "The Music track list changed during the query.")
    default: throw invalid
    }
    guard let rows = snapshot.rows, let checks = snapshot.checks else { throw invalid }
    var current = [String: AlbumSnapshot.Row]()
    for row in rows {
        guard validAlbumIdentifier(row.id), current[row.id] == nil, !row.mediaKind.isEmpty,
              row.disc >= 0, row.track >= 0, row.sampleRate >= 0,
              row.duration >= 0, row.start >= 0, row.finish >= 0,
              row.location.isEmpty || row.location.hasPrefix("/") else { throw invalid }
        guard row.album == selected.name, let owner = owners[row.id],
              owner.album == selected.id || (row.albumArtist == owner.artist && row.compilation == owner.compilation) else {
            throw Failure(message: "The API cannot confirm album membership. Wait for the library to refresh, then retry.")
        }
        current[row.id] = row
    }

    // A missing album row is not proof of removal. Require exactly one
    // successful whole-library check for each and only each missing ID.
    var missing = expected.subtracting(current.keys)
    for check in checks {
        guard check.count >= 0, missing.remove(check.id) != nil else { throw invalid }
        guard check.count == 0 else {
            throw Failure(message: "A track missing from this album still exists in Music.")
        }
    }
    guard missing.isEmpty else { throw invalid }
    let retained = try tracks.filter { track in
        guard let row = current[track.id] else { return false }
        let differences = row.differences(from: track, in: selected)
        guard differences.isEmpty else {
            throw Failure(message: "Music and the API disagree on  " + differences.joined(separator: ", ") + ".")
        }
        return true
    }
    guard !retained.isEmpty else { throw Failure(message: "No tracks left after album reconciliation.") }
    return retained
}
