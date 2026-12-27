struct Track {
    let title: String
    let id: String
    let protected: Bool
    let song: Bool
    let location: URL?
    var startTime: Double = 0
    var stopTime: Double = 0
    var totalTime: Double = 0
    var trimEnd: Double? { stopTime > 0 && (totalTime <= 0 || stopTime < totalTime) ? stopTime : nil }
    var needsTrim: Bool { startTime > 0 || trimEnd != nil }
    var trimDescription: String {
        guard needsTrim else { return "" }
        let end = trimEnd.map { String(format: "%.3f", $0) } ?? "end"
        return "Range \(String(format: "%.3f", startTime)) s to \(end) / stream copy with approximate boundaries"
    }
    var originalDisc = 0
    var originalTrack = 0
    var librarySampleRate: Int = 0
    var albumCompilation = false
    var mediaItem: ITLibMediaItem? = nil
}

// Shared by listing, export and recording: no UI sorting or implicit priority.
enum CollectionKind: String { case album, playlist
    var label: String { self == .album ? "album" : "playlist" }
}
struct MusicCollection {
    let kind: CollectionKind
    let id: String
    let name: String
    let artist: String
    let items: [ITLibMediaItem]
    var complete: Bool = true
    var albumArtist: String? = nil
    var syntheticTracks: [Track]? = nil
    var count: Int { syntheticTracks?.count ?? items.count }
    var description: String { "\(kind.label) “\(clean(name))”\(artist.isEmpty ? "" : " — " + clean(artist)) / tracks \(count) [\(kind.rawValue)-id: \(id)]" }

    static func album(id: String, items: [ITLibMediaItem]) -> MusicCollection {
        let artists = Set(items.map { $0.album.albumArtist ?? $0.artist?.name ?? "unknown" }).sorted()
        let albumArtists = Set(items.compactMap { $0.album.albumArtist }.filter { !$0.isEmpty }).sorted()
        return MusicCollection(kind: .album, id: id, name: items.first?.album.title ?? "",
            artist: artists.joined(separator: ", "), items: items, complete: id != "0000000000000000",
            albumArtist: albumArtists.isEmpty ? nil : albumArtists.joined(separator: ", "))
    }

    func resolved(in catalog: [MusicCollection], lookup: AlbumLookup? = nil) throws
            -> (collection: MusicCollection, tracks: [Track]) {
        guard complete else { throw Failure(message: "Incomplete API results for \(name)") }
        var tracks = syntheticTracks ?? items.map { item in
            Track(title: item.title, id: String(format: "%016llX", item.persistentID.uint64Value),
                  protected: item.isDRMProtected, song: item.mediaKind == .kindSong, location: item.location,
                  startTime: Double(item.startTime) / 1000, stopTime: Double(item.stopTime) / 1000,
                  totalTime: Double(item.totalTime) / 1000, originalDisc: Int(item.album.discNumber),
                  originalTrack: Int(item.trackNumber), librarySampleRate: item.sampleRate,
                  albumCompilation: item.album.isCompilation, mediaItem: item)
        }
        if kind == .playlist { return (self, tracks) }
        var selected = self
        if syntheticTracks == nil || lookup != nil {
            tracks = try reconciledAlbum(self, tracks: tracks, catalog: catalog, lookup: lookup ?? readMusicAlbum)
            if tracks.count != count {
                report("INFO Excluded tracks confirmed absent from the entire Music library. Count \(count - tracks.count).")
                if syntheticTracks != nil { selected.syntheticTracks = tracks }
                else { selected = .album(id: id, items: tracks.compactMap(\.mediaItem)) }
            }
        }
        let order = try albumOrder(tracks.map { ($0.originalDisc, $0.originalTrack, $0.title) })
        return (selected, order.map { tracks[$0] })
    }
}
func albumOrder(_ tracks: [(Int, Int, String)]) throws -> [Int] {
    var seen = Set<String>(), errors: [String] = []
    let discNumbersOmitted = tracks.allSatisfy { $0.0 == 0 }
    for (disc, track, title) in tracks {
        if (!discNumbersOmitted && disc <= 0) || track <= 0 {
            errors.append("Missing number for \(clean(title)) (Disc=\(disc), Track=\(track))")
            continue
        }
        let key = "\(disc):\(track)"
        if !seen.insert(key).inserted { errors.append("Duplicate number for \(clean(title)) (Disc=\(disc), Track=\(track))") }
    }
    guard errors.isEmpty else { throw Failure(message: "Cannot determine album order.  " + errors.joined(separator: " / ")) }
    return tracks.indices.sorted { a, b in
        tracks[a].0 == tracks[b].0 ? tracks[a].1 < tracks[b].1 : tracks[a].0 < tracks[b].0
    }
}
func musicCollections(_ library: ITLibrary) -> [MusicCollection] {
    var collections = library.allPlaylists.filter { $0.kind != .folder && !$0.isPrimary }.map {
        MusicCollection(kind: .playlist, id: String(format: "%016llX", $0.persistentID.uint64Value),
                        name: $0.name, artist: "", items: $0.items, complete: $0.isAllItemsPlaylist)
    }
    let groups = Dictionary(grouping: library.allMediaItems.filter { $0.mediaKind == .kindSong && !($0.album.title ?? "").isEmpty }) {
        $0.album.persistentID.uint64Value
    }
    for (id, items) in groups {
        collections.append(.album(id: String(format: "%016llX", id), items: items))
    }
    return collections.sorted {
        if $0.name != $1.name { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if $0.kind != $1.kind { return $0.kind.rawValue < $1.kind.rawValue }
        if $0.artist != $1.artist { return $0.artist < $1.artist }
        return $0.id < $1.id
    }
}
func collectionChoice(_ labels: [String], interactive: Bool = isatty(STDIN_FILENO) != 0,
                      read: () -> String? = { readLine() }, write: (String) -> Void = { report($0) }) throws -> Int {
    guard !labels.isEmpty else { throw Failure(message: "No matching album or playlist.") }
    if labels.count == 1 { return 0 }
    for (index, label) in labels.enumerated() { write("INFO \(index + 1): \(label)") }
    guard interactive else { throw Failure(message: "Multiple matches without a terminal. Specify --album-id or --playlist-id.") }
    write("INFO Choose a number:")
    guard let value = read(), let number = Int(value), number > 0, number <= labels.count else {
        throw Failure(message: "Invalid selection.", exitCode: 2)
    }
    return number - 1
}
func filteredCollections(_ all: [MusicCollection], kind: CollectionKind?, id: String?, name: String?) -> [MusicCollection] {
    all.filter { (kind == nil || $0.kind == kind) && (id == nil || $0.id == id) && (name == nil || $0.name == name) }
}
func chooseCollection(_ all: [MusicCollection], kind: CollectionKind?, id: String?, name: String?, interactive: Bool = isatty(STDIN_FILENO) != 0) throws -> MusicCollection {
    let matches = filteredCollections(all, kind: kind, id: id, name: name)
    return matches[try collectionChoice(matches.map { $0.description }, interactive: interactive)]
}
// The three selection commands accept exactly one selector, with either a name or an ID.
func parseCollectionSelector(_ flag: String, _ args: inout [String],
                             kind: inout CollectionKind?, id: inout String?) throws {
    guard kind == nil, id == nil else {
        throw Failure(message: "Specify only one album or playlist selector.", exitCode: 2)
    }
    kind = flag.hasPrefix("--album") ? .album : .playlist
    if flag.hasSuffix("-id") {
        guard let value = args.first, !value.isEmpty, !value.hasPrefix("-") else {
            throw Failure(message: "Specify one persistent ID.", exitCode: 2)
        }
        id = args.removeFirst().uppercased()
    }
}

func collectionName(_ args: [String], id: String?, literal: Bool = false) throws -> String? {
    guard args.count <= (id == nil ? 1 : 0), args.first != "",
          literal || args.first?.hasPrefix("-") != true else {
        throw Failure(message: "Expected one collection name or ID. Check --help for options.", exitCode: 2)
    }
    return args.first
}
func testCollectionSelection() throws {
    guard try albumOrder([(2,1,"C"),(1,2,"B"),(1,1,"A")]) == [2,1,0] else { throw Failure(message: "アルバム順序テスト失敗") }
    guard try albumOrder([(0,3,"C"),(0,1,"A")]) == [1,0] else { throw Failure(message: "ディスク番号未設定のアルバム順序テスト失敗") }
    for tracks in [[(0,1,"A"),(1,2,"B")],[(0,1,"A"),(0,1,"B")],[(0,0,"missing")],[(1,0,"missing")],[(1,1,"A"),(1,1,"B")]] {
        var rejected = false
        do { _ = try albumOrder(tracks) } catch { rejected = true }
        guard rejected else { throw Failure(message: "Missing or duplicate number accepted") }
    }
    guard try collectionChoice(["one"], interactive: false) == 0,
          try collectionChoice(["playlist","album"], interactive: true, read: { "2" }, write: { _ in }) == 1 else {
        throw Failure(message: "Candidate choice failed")
    }
    var rejected = false
    do { _ = try collectionChoice(["playlist","album"], interactive: false, write: { _ in }) } catch { rejected = true }
    guard rejected else { throw Failure(message: "Non-interactive ambiguity accepted") }
    for invalid in ["0", String(Int.min), "3"] {
        do {
            _ = try collectionChoice(["playlist", "album"], interactive: true, read: { invalid }, write: { _ in })
        } catch let error as Failure where error.exitCode == 2 { continue }
        throw Failure(message: "Invalid candidate index accepted")
    }
    let fixtures = [MusicCollection(kind: .album, id: "A", name: "same", artist: "one", items: []),
                    MusicCollection(kind: .album, id: "B", name: "same", artist: "two", items: []),
                    MusicCollection(kind: .playlist, id: "P", name: "same", artist: "", items: [])]
    guard filteredCollections(fixtures, kind: nil, id: nil, name: "same").count == 3,
          filteredCollections(fixtures, kind: .album, id: nil, name: "same").count == 2,
          filteredCollections(fixtures, kind: .album, id: "B", name: nil).count == 1 else {
        throw Failure(message: "Duplicate name or ID filter mismatch")
    }
    print("PASS album order, numbering, duplicate names and interactive selection")
}

// Only the library boundary is replaced for synthetic CLI acceptance tests.
// Fixtures supply either a completed ALAC or the capture CAF. Never open Music.
func takeFixtureDirectory(_ args: inout [String]) throws -> URL? {
    guard args.first == "--self-test-catalog" else { return nil }
    args.removeFirst()
    guard !args.isEmpty else { throw Failure(message: "Specify a fixture directory.", exitCode: 2) }
    return URL(fileURLWithPath: args.removeFirst(), isDirectory: true).standardizedFileURL
}

func loadCollections(fixture: URL?) throws -> [MusicCollection] {
    guard let fixture else {
        do { return musicCollections(try ITLibrary(apiVersion: "1.0")) }
        catch {
            throw Failure(message: "Cannot read the Music library. \(error.localizedDescription). Check Music settings and library access in System Settings.")
        }
    }
    struct Entry: Decodable {
        let id, title: String
        let seconds: Double
        var disc, track: Int?
        var librarySampleRate: Int?
        var file: String?
        var protected, musical: Bool?
        var start, stop: Double?
    }
    struct Collection: Decodable {
        let kind: String
        let id, name: String
        var artist: String?
        let tracks: [Entry]
    }
    let bytes = try Data(contentsOf: fixture.appendingPathComponent("catalog.json"))
    return try JSONDecoder().decode([Collection].self, from: bytes).map { value in
        guard let kind = CollectionKind(rawValue: value.kind) else { throw Failure(message: "Unknown fixture kind.") }
        let tracks = try value.tracks.map { item -> Track in
            if let file = item.file, (file as NSString).lastPathComponent != file || [".", "..", ""].contains(file) {
                throw Failure(message: "Invalid fixture filename.")
            }
            return Track(title: item.title, id: item.id, protected: item.protected ?? false,
                         song: item.musical ?? true, location: item.file.map { fixture.appendingPathComponent($0) },
                         startTime: item.start ?? 0, stopTime: item.stop ?? 0, totalTime: item.seconds,
                         originalDisc: item.disc ?? 0, originalTrack: item.track ?? 0,
                         librarySampleRate: item.librarySampleRate ?? 0)
        }
        return MusicCollection(kind: kind, id: value.id, name: value.name, artist: value.artist ?? "",
                               items: [], albumArtist: kind == .album ? value.artist : nil, syntheticTracks: tracks)
    }
}
