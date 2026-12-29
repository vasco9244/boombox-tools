import Foundation
import iTunesLibrary
import Darwin

// Synchronous, one instance per phase. Durations may nest (for example the
// Music read includes the playlist checks). Never record track data here.
final class OrphanMetrics {
    struct Sample: Codable {
        var calls = 0
        var milliseconds = 0.0
    }
    private(set) var samples = [String: Sample]()
    static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

    func add(_ name: String, _ milliseconds: Double, calls: Int = 1) {
        samples[name, default: Sample()].calls += calls
        samples[name, default: Sample()].milliseconds += milliseconds
    }

    func measure<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        let start = Self.now
        defer { add(name, Self.now - start) }
        return try body()
    }

    var lines: [String] {
        samples.keys.sorted().map { key in
            let sample = samples[key]!
            return "PERF \(key) calls=\(sample.calls) ms=" + String(format: "%.3f", sample.milliseconds)
        }
    }
}

struct OrphanReference: Hashable, Codable {
    let id, title, album: String
    let disc, track: Int
    let path: String?
    let cloud, music: Bool
    let playlistID, playlistName, playlistKind: String?
}

struct OrphanSnapshot: Equatable {
    let references: [OrphanReference]
    let libraryID, mediaRoot: String
    // Keep empty playlists too, so that a later partial inventory is detectable.
    let musicLists: [String]

    init(references: [OrphanReference], libraryID: String = "", mediaRoot: String = "", musicLists: [String] = []) {
        self.references = references
        self.libraryID = libraryID
        self.mediaRoot = mediaRoot
        self.musicLists = musicLists
    }
}

enum OrphanReferences {
    private struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = "Reference check on hold.  " + message }
    }
    private static let invalid = Problem("Invalid or incomplete Music response.")
    private static let changed = Problem("Library or playlist references changed during lookup.")

    // ITLibMediaEntity supplies an NSNumber. Never round-trip via a JS
    // Number, Double or a signed decimal description of a high-bit ID.
    static func apiID(_ number: NSNumber) throws -> String {
        guard number.uint64Value != 0 else { throw Problem("Missing iTunesLibrary ID.") }
        return String(format: "%016llX", number.uint64Value)
    }

    private static func library() throws -> ITLibrary {
        do { return try ITLibrary(apiVersion: "1.0") }
        catch { throw Problem("Cannot open iTunesLibrary. Check Media Library access in System Settings.") }
    }

    static func root(api: URL?, configured: String?) throws -> String {
        func folder(_ url: URL) throws -> String {
            var directory: ObjCBool = false
            guard url.isFileURL, url.path.hasPrefix("/"), url.path != "/", !url.path.utf8.contains(0),
                  FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else {
                throw Problem("Cannot verify Music media folder. Check connection and permissions.")
            }
            return url.resolvingSymlinksInPath().standardizedFileURL.path
        }
        let apiRoot = try api.map(folder)
        let musicRoot = try configured.map { value -> String in
            guard let url = URL(string: value) else { throw Problem("Invalid Music media folder settings.") }
            return try folder(url)
        }
        if let a = apiRoot, let b = musicRoot, a != b {
            var left = stat(), right = stat()
            guard stat(a, &left) == 0, stat(b, &right) == 0,
                  left.st_dev == right.st_dev, left.st_ino == right.st_ino else {
                throw Problem("iTunesLibrary and Music media folders differ.")
            }
        }
        guard let root = apiRoot ?? musicRoot else { throw Problem("Cannot read media folder settings.") }
        return root
    }

    private static func mediaRoot(_ library: ITLibrary) throws -> String {
        let preference = UserDefaults(suiteName: "com.apple.Music")?.string(forKey: "media-folder-url")
        return try root(api: library.mediaFolderLocation, configured: preference)
    }

    private struct APICatalog {
        let references: [OrphanReference]
        let playlists: [String]
        let root: String

        // allMediaItems is not an ordered playlist. A refreshed snapshot may
        // enumerate the same rows in a different order. Keep multiplicity.
        func agrees(with other: APICatalog) -> Bool {
            guard root == other.root, Set(playlists) == Set(other.playlists),
                  references.count == other.references.count else { return false }
            var counts = [OrphanReference: Int]()
            for item in references { counts[item, default: 0] += 1 }
            for item in other.references {
                guard let count = counts[item], count > 0 else { return false }
                counts[item] = count - 1
            }
            return true
        }
    }

    private static func apiCatalog(_ library: ITLibrary) throws -> APICatalog {
        var references = [OrphanReference](), playlists = [String]()
        func append(_ items: [ITLibMediaItem], list: ITLibPlaylist? = nil) throws {
            let listID = try list.map { try apiID($0.persistentID) }
            let kind = list.map { playlist -> String in
                let name: String
                switch playlist.kind {
                case .regular: name = "regular"
                case .smart: name = "smart"
                case .genius: name = "genius"
                case .folder: name = "folder"
                case .geniusMix: name = "geniusMix"
                @unknown default: name = "kind-\(playlist.kind.rawValue)"
                }
                return name + "/" + String(playlist.distinguishedKind.rawValue)
            }
            if let listID { playlists.append(listID) }
            for item in items {
                let path = item.location.flatMap { $0.isFileURL ? $0.path : nil }
                guard path.map({ $0.hasPrefix("/") && !$0.utf8.contains(0) }) ?? true else {
                    throw Problem("Invalid iTunesLibrary reference.")
                }
                references.append(OrphanReference(id: try apiID(item.persistentID), title: item.title,
                    album: item.album.title ?? "", disc: Int(item.album.discNumber), track: Int(item.trackNumber),
                    path: path, cloud: item.isCloud, music: false, playlistID: listID,
                    playlistName: list?.name, playlistKind: kind))
            }
        }
        try append(library.allMediaItems)
        for list in library.allPlaylists {
            guard list.isAllItemsPlaylist else { throw Problem("Incomplete iTunesLibrary playlists.") }
            try append(list.items, list: list)
        }
        guard !playlists.isEmpty, Set(playlists).count == playlists.count else {
            throw Problem("Invalid or empty iTunesLibrary playlist list.")
        }
        return APICatalog(references: references, playlists: playlists, root: try mediaRoot(library))
    }

    private struct Response: Decodable {
        struct Group: Decodable {
            struct Row: Decodable {
                let id, path: String
                let title, album: String?
                let disc, track: Int?
                let cloud: Bool?
            }
            let id: String
            let name, kind: String?
            let count: Int
            let rows: [Row]
        }
        let status: String
        let step: String?
        let code, count: Int?
        let libraryID: String?
        let groups: [Group]?
        let timing: [String: OrphanMetrics.Sample]?
    }

    // Called once after the batch. Music membership and order are significant.
    // ITLibrary enumeration order is unspecified. A stale API-only entry may
    // disappear or lose its location as a consequence of our own move.
    static func validateBatch(_ before: OrphanSnapshot, _ after: OrphanSnapshot, moved: Set<String>,
                              onlyAPI: Set<String>) throws {
        let live = before.references.lazy.filter(\.music)
        guard before.musicLists == after.musicLists,
              live.elementsEqual(after.references.lazy.filter(\.music), by: {
                  $0.id == $1.id && $0.playlistID == $1.playlistID &&
                  ($0.path ?? "").utf8.elementsEqual(($1.path ?? "").utf8)
              }) else { throw Problem("Music IDs, membership, order or locations changed during batch processing.") }

        struct Link: Hashable {
            let id: String, list: String?, path: String?
            var withoutPath: Self { Self(id: id, list: list, path: nil) }
        }
        var counts: [Link: Int] = [:]
        for row in before.references where !row.music { counts[Link(id: row.id, list: row.playlistID, path: row.path), default: 0] += 1 }
        for row in after.references where !row.music { counts[Link(id: row.id, list: row.playlistID, path: row.path), default: 0] -= 1 }
        let problem = Problem("iTunesLibrary references changed during batch processing.")
        for (link, count) in counts where count > 0 {
            guard onlyAPI.contains(link.id), let path = link.path, moved.contains(path) else { throw problem }
            let missing = link.withoutPath
            if let deficit = counts[missing], deficit < 0 {
                counts[missing] = min(0, deficit + count)
            }
        }
        guard !counts.values.contains(where: { $0 < 0 }) else { throw problem }
    }

    private static func readMusic(checkOnly: Bool, metrics: OrphanMetrics) throws -> Data {
        #if BOOMBOX_UNIFIED
        let script = try resource("orphan_snapshot.js")
        #else
        guard let script = Bundle.main.url(forResource: "orphan_snapshot", withExtension: "js") else {
            throw Problem("Missing Music reference script.")
        }
        #endif
        do {
            return try metrics.measure("music") {
                try ImportProcesses.output(URL(fileURLWithPath: "/usr/bin/osascript"),
                    ["-l", "JavaScript", script.path, checkOnly ? "check" : "full"], timeout: 300)
            }
        } catch { throw Problem("Music reference lookup failed. \(error.localizedDescription)") }
    }

    private static func decoded(_ data: Data, metrics: OrphanMetrics?) throws -> (String, [Response.Group]) {
        func validID(_ id: String) -> Bool {
            id.utf8.count == 16 && id.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) }
                && id != "0000000000000000"
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw invalid }
        for key in ["playlistPass", "locations", "fileColumn"] {
            if let value = response.timing?[key] { metrics?.add(key, value.milliseconds, calls: value.calls) }
        }
        switch response.status {
        case "ok": break
        case "denied": throw Problem("Music access denied. Check Automation permissions.")
        case "timeout": throw Problem("Music lookup timed out.")
        case "changed": throw changed
        case "failed", "invalid":
            let message = response.status == "invalid" ? "Incomplete Music response." : "Music reference lookup failed."
            throw Problem(message + (response.step.map { " [\($0)]" } ?? "") + (response.code.map { " (\($0))" } ?? ""))
        default: throw invalid
        }
        guard let libraryID = response.libraryID, validID(libraryID),
              let groups = response.groups, groups.count == response.count,
              Set(groups.map(\.id)).count == groups.count,
              let library = groups.first(where: { $0.id == libraryID }), !library.rows.isEmpty,
              Set(library.rows.map(\.id)).count == library.rows.count else { throw invalid }
        for group in groups {
            guard validID(group.id), group.rows.count == group.count else { throw invalid }
            for row in group.rows {
                guard validID(row.id), row.path.isEmpty || (row.path.hasPrefix("/") && !row.path.utf8.contains(0)) else {
                    throw invalid
                }
            }
        }
        return (libraryID, groups)
    }

    static func joined(api: [OrphanReference], mediaRoot: String, reply: Data, metrics: OrphanMetrics? = nil) throws -> OrphanSnapshot {
        let (libraryID, groups) = try decoded(reply, metrics: metrics)
        let all = api.filter { $0.playlistID == nil }
        let ids = Set(all.map(\.id))
        guard !ids.isEmpty, ids.count == all.count, all.contains(where: { $0.path != nil }) else {
            throw Problem("Incomplete iTunesLibrary tracks or locations.")
        }
        var shared = false, hasPath = false
        var references = api
        for group in groups {
            let library = group.id == libraryID
            guard let name = group.name, let kind = group.kind, !kind.isEmpty else { throw invalid }
            for row in group.rows {
                guard let title = row.title, let album = row.album, let disc = row.disc, disc >= 0,
                      let track = row.track, track >= 0, let cloud = row.cloud else { throw invalid }
                if library && ids.contains(row.id) { shared = true }
                if library && !row.path.isEmpty { hasPath = true }
                references.append(OrphanReference(id: row.id, title: title, album: album,
                    disc: disc, track: track, path: row.path.isEmpty ? nil : row.path, cloud: cloud,
                    music: true, playlistID: library ? nil : group.id, playlistName: library ? nil : name,
                    playlistKind: library ? nil : kind))
            }
        }
        guard shared else { throw Problem("No common track IDs in Music and iTunesLibrary.") }
        guard hasPath else { throw Problem("No verified library locations in Music.") }
        return OrphanSnapshot(references: references, libraryID: libraryID, mediaRoot: mediaRoot, musicLists: groups.map(\.id))
    }

    static func load(metrics: OrphanMetrics = OrphanMetrics(), progress: (String) -> Void = { _ in }) throws -> OrphanSnapshot {
        progress("INFO Reading iTunesLibrary references.")
        let (library, before) = try metrics.measure("api") {
            let source = try library()
            return (source, try apiCatalog(source))
        }
        progress("INFO Checking Music library and playlist references.")
        let data = try readMusic(checkOnly: false, metrics: metrics)
        let result = try joined(api: before.references, mediaRoot: before.root, reply: data, metrics: metrics)
        try metrics.measure("api") {
            guard library.reloadData(), try before.agrees(with: apiCatalog(library)) else { throw changed }
        }
        return result
    }

    // Refresh only active references between moves. An API-only stale row
    // may lose its path as a direct consequence of a preceding move.
    static func recheck(_ snapshot: OrphanSnapshot, metrics: OrphanMetrics = OrphanMetrics()) throws {
        let root = try metrics.measure("apiRoot") { try mediaRoot(library()) }
        try validateCurrent(snapshot, mediaRoot: root, reply: readMusic(checkOnly: true, metrics: metrics), metrics: metrics)
    }

    static func validateCurrent(_ snapshot: OrphanSnapshot, mediaRoot: String, reply: Data, metrics: OrphanMetrics? = nil) throws {
        let (libraryID, groups) = try decoded(reply, metrics: metrics)
        guard libraryID == snapshot.libraryID, mediaRoot == snapshot.mediaRoot,
              groups.map(\.id) == snapshot.musicLists else { throw changed }
        var expected = snapshot.references.lazy.filter(\.music).makeIterator()
        for group in groups {
            for row in group.rows {
                guard let prior = expected.next(), prior.id == row.id, (prior.path ?? "").utf8.elementsEqual(row.path.utf8),
                      (prior.playlistID ?? libraryID) == group.id else { throw changed }
            }
        }
        guard expected.next() == nil else { throw changed }
    }
}
