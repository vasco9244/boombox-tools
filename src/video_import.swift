import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct VideoOptions {
    var cookiesFromBrowser: String?
    var url = "", playlist: String?, title: String?, artist: String?, album: String?
    var best = false, dryRun = false
    static func parse(_ args: [String]) throws -> VideoOptions {
        var result = VideoOptions(), seen = Set<String>(), index = 0
        var literal = false
        while index < args.count {
            let arg = args[index]; index += 1
            if arg == "--" && !literal { literal = true; continue }
            if !literal && arg.hasPrefix("-") {
                guard seen.insert(arg).inserted else { throw MusicImportError("Duplicate argument  " + arg) }
                switch arg {
                case "--best": result.best = true
                case "--dry-run": result.dryRun = true
                case "--playlist", "--title", "--artist", "--album", "--cookies-from-browser":
                    guard index < args.count, !args[index].hasPrefix("--") else { throw MusicImportError("Specify a value for  " + arg) }
                    let value = args[index]; index += 1
                    switch arg {
                    case "--cookies-from-browser":
                        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !value.hasPrefix("-") else {
                            throw MusicImportError("Specify a browser.")
                        }
                        result.cookiesFromBrowser = value
                    case "--playlist":
                        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw MusicImportError("Empty playlist name.") }
                        result.playlist = value
                    case "--title": result.title = value
                    case "--artist": result.artist = value
                    default: result.album = value
                    }
                default: throw MusicImportError("Unknown argument  " + arg)
                }
            } else {
                guard result.url.isEmpty else { throw MusicImportError("Specify one URL.") }
                result.url = arg
            }
        }
        guard let u = URLComponents(string: result.url), let scheme = u.scheme?.lowercased(),
              ["http","https"].contains(scheme), u.host?.isEmpty == false, u.user == nil, u.password == nil,
              !result.url.contains(where: { $0.isWhitespace }) else { throw MusicImportError("Specify one HTTP(S) video URL.") }
        return result
    }
}

struct VideoImporter {
    let extract: (String) throws -> [String: Any]
    let download: ([String: Any], [String: Any], URL) throws -> VideoDownloadResult
    let prepare: (VideoDownloadResult, URL, [String: String], Bool) throws -> URL
    let verify: (URL, URL) throws -> Void
    let bridge: MusicRequest
    let log: (String) -> Void
    let output: (String) -> Void
    let cancelled: () -> Bool

    func run(_ options: VideoOptions, support: URL, item: (String,String)->Void = { _,_ in }) throws {
        let fm = FileManager.default
        func checkCancellation() throws { if cancelled() { throw MusicImportError("Interrupted.") } }
        func perform() throws {
            try checkCancellation()
            let (identity, resolved) = try VideoPolicy.identity(options.url, extract: extract)
            #if BOOMBOX_UNIFIED
            var request: [String: Any] = ["kind":"url","inputKey":identity.marker]
            #else
            var request: [String: Any] = ["marker": identity.marker]
            #endif
            if let playlist = options.playlist { request["playlist"] = playlist }
            let snapshot = try MusicImport.object(bridge("inspect", request))
            guard let path = snapshot["mediaFolder"] as? String, !path.isEmpty,
                  let matches = snapshot["tracks"] as? [[String: Any]] else { throw MusicImportError("Cannot determine Music state.") }
            let media = MusicImport.canonical(URL(fileURLWithPath: path))
            guard try media.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw MusicImportError("Missing Music media directory.") }
            let tracks = matches
            guard tracks.count <= 1 else { throw MusicImportError("Multiple Music entries for the same video.") }
            // A reimport can change the Music persistent ID. Both registration
            // paths must identify playlist entries using the same URL identities.
            let videoBridge: MusicRequest = { action, fields in
                var params = fields
                if action == "playlist" { params["videoMarkers"] = [identity.marker] }
                return try bridge(action, params)
            }
            if let track = tracks.first {
                _ = try MusicImport.verifyTrack(track, media: media)
                guard let id = track["id"] as? String, !id.isEmpty else { throw MusicImportError("Missing track ID.") }
                item("existing","registered")
                let message = "SKIP Already imported  " + (track["title"] as? String ?? "")
                if options.dryRun { output(message); return }
                try checkCancellation()
                if let name = options.playlist { _ = try videoBridge("playlist", ["id": id, "name": name]) }
                log(message); return
            }
            let info = try resolved ?? extract(identity.canonicalURL)
            guard info["entries"] == nil, !["playlist", "multi_video"].contains(info["_type"] as? String ?? ""),
                  info["is_live"] as? Bool != true, identity.expectedVideoID == nil || info["id"] as? String == identity.expectedVideoID else {
                throw MusicImportError("Mismatched video ID, live stream or multiple videos.")
            }
            let selected = try VideoPolicy.format(info, best: options.best)
            #if BOOMBOX_UNIFIED
            var tags = VideoPolicy.tags(info, marker: "", title: options.title, artist: options.artist, album: options.album)
            tags.removeValue(forKey:"comment")
            #else
            let tags = VideoPolicy.tags(info, marker: identity.marker, title: options.title, artist: options.artist, album: options.album)
            #endif
            let codec = (selected["acodec"] as? String ?? "").lowercased()
            let destination = codec == "mp3" ? "MP3" : (codec == "aac" || codec.hasPrefix("mp4a") || codec == "alac" ? "M4A (no re-encoding)" : "ALAC .m4a")
            if tags["date"]?.isEmpty != false { log("INFO Upload date unknown. Omitting date.") }
            else if tags["date"]?.count == 10 { log("INFO Upload time unknown. Saving date only.") }
            if tags["artist"]?.isEmpty != false { log("INFO Uploader unknown. Leaving artist blank.") }
            if options.dryRun {
                item("planned",destination)
                var planned: [String: Any] = tags
                planned["selected_codec"] = codec; planned["output"] = destination
                planned["media_folder"] = media.path; planned["playlist"] = options.playlist.map { $0 as Any } ?? NSNull()
                planned["prevent_clipping"] = options.best
                output("IMPORT " + String(decoding: try JSONSerialization.data(withJSONObject: planned, options: [.sortedKeys]), as: UTF8.self)); return
            }
            try checkCancellation()
            let planned = support.appendingPathComponent("import-ytdlp/sessions", isDirectory: true)
            guard MusicImport.contains(support, planned), !MusicImport.contains(planned, media), !MusicImport.contains(media, planned), MusicImport.canonical(planned) != media else { throw MusicImportError("Invalid workspace.") }
            let sessions = try MusicImport.sessions(in: support, for: "import-ytdlp")
            let session = sessions.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: session, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer {
                do { try fm.removeItem(at: session) } catch { log("INFO Cannot remove workspace  " + session.path) }
                try? fm.removeItemIfEmptyDirectory(sessions)
            }
            log("START " + (tags["title"] ?? "") + " / " + destination)
            let acquired = try download(info, selected, session.appendingPathComponent("work", isDirectory: true))
            try checkCancellation()
            let ready = try prepare(acquired, session, tags, options.best)
            guard MusicImport.contains(session, ready) else { throw MusicImportError("Conversion result outside workspace.") }
            try checkCancellation()
            let final = try MusicImport.register(ready: ready, media: media, group: "YouTube Imports", marker: identity.marker,
                                                  playlist: options.playlist, bridge: videoBridge, verify: verify, log: log)
            item("imported",destination)
            log("SAVED " + final.path)
            try checkCancellation()
        }
        if options.dryRun { try perform() }
        else {
            try MusicImport.withLock(support) {
                try MusicImport.withLock(support.appendingPathComponent("import-ytdlp"), perform)
            }
            log("SUMMARY Processing complete.")
        }
    }
}

private extension FileManager {
    func removeItemIfEmptyDirectory(_ directory: URL) throws {
        // Never recursively remove the shared sessions directory.
        if try contentsOfDirectory(atPath: directory.path).isEmpty {
            #if canImport(Darwin)
            _ = Darwin.rmdir(directory.path)
            #else
            _ = Glibc.rmdir(directory.path)
            #endif
        }
    }
}
