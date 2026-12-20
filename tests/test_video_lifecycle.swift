import Foundation

@main struct VideoLifecycleTests {
    static func main() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let media = root.appendingPathComponent("media", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        try fm.createDirectory(at: media, withIntermediateDirectories: false)
        let id = "aB_12-xyZ90", marker = "boombox-tools:youtube:aB_12-xyZ90"
        func check(_ ok: Bool, _ label: String) throws {
            guard ok else { throw MusicImportError("FAIL " + label) }; print("PASS " + label)
        }
        func reject(_ label: String, _ body: () throws -> Void) throws {
            do { try body() } catch { print("PASS " + label); return }
            throw MusicImportError("FAIL " + label)
        }
        var options = try VideoOptions.parse(["--playlist", "Test", "https://youtu.be/" + id])
        var expectedMarkers = [marker]
        var mode = "normal", count = 0, adds = 0, extracts = 0, playlists = 0
        var track: [String: Any]?, messages = [String](), selectedBest = false, cancelled = false
        let fixture: [String: Any] = ["id": id, "extractor_key": "Generic", "title": "Video", "uploader": "Uploader", "formats": [
            ["format_id": "aac", "vcodec": "none", "acodec": "aac", "abr": 128],
            ["format_id": "opus", "vcodec": "none", "acodec": "opus", "abr": 160]]]
        let importer = VideoImporter(extract: { _ in
            extracts += 1
            if mode == "extract-failure" { throw MusicImportError("network") }
            return fixture
        }, download: { _, selected, work in
            count += 1
            selectedBest = selected["format_id"] as? String == "opus"
            try fm.createDirectory(at: work, withIntermediateDirectories: false)
            let audio = work.appendingPathComponent("audio.m4a")
            try Data("audio".utf8).write(to: audio)
            if mode == "download-failure" { throw MusicImportError("download") }
            if mode == "cancel" { cancelled = true }
            return VideoDownloadResult(audio: audio, thumbnail: nil)
        }, prepare: { result, _, tags, _ in
            try check(tags["comment"] == expectedMarkers.first, "canonical marker written before registration")
            return result.audio
        }, verify: { a, b in
            guard fm.contentsEqual(atPath: a.path, andPath: b.path) else { throw MusicImportError("mismatch") }
        },
           bridge: { action, request in
            switch action {
            case "inspect":
                try check(request["marker"] as? String == expectedMarkers[0], "only canonical identity queried")
                if mode == "inspect-failure" { throw MusicImportError("Music unavailable") }
                let tracks = track.flatMap { ($0["comment"] as? String == request["marker"] as? String) ? [$0] : nil } ?? []
                return ["mediaFolder": media.path, "tracks": tracks] as [String: Any]
            case "add":
                adds += 1
                if mode == "reject" { throw MusicImportError("rejected") }
                let path = URL(fileURLWithPath: request["path"] as! String)
                let destination = mode == "direct" || mode == "lost" || mode == "unknown" ? path : media.appendingPathComponent(UUID().uuidString + ".m4a")
                if destination != path { try fm.copyItem(at: path, to: destination) }
                track = ["id": "ID-\(adds)", "title": "Video", "location": destination.path, "comment": request["marker"]!]
                if mode == "lost" || mode == "unknown" { throw MusicImportError("lost response") }
                return track!
            case "playlist":
                try check(request["videoMarkers"] as? [String] == expectedMarkers && request["marker"] == nil,
                          "playlist receives the exact video identities")
                playlists += 1
                if mode == "playlist-failure" { throw MusicImportError("playlist") }
                return ["added": true]
            case "status": return track!
            case "references":
                if mode == "unknown" { throw MusicImportError("unknown reference") }
                return track?["location"] as? String == request["path"] as? String ? [track!] : [[String: Any]]()
            default: throw MusicImportError("unexpected action")
            }
        }, log: { messages.append($0) }, output: { messages.append($0) }, cancelled: { cancelled })
        func invoke() throws { try importer.run(options, support: support) }
        func clean() -> Bool {
            let path = support.appendingPathComponent("import-ytdlp/sessions")
            return !fm.fileExists(atPath: path.path) || (try? fm.contentsOfDirectory(atPath: path.path).isEmpty) == true
        }
        options.dryRun = true; try invoke()
        try check(count == 0 && adds == 0 && playlists == 0 && !fm.fileExists(atPath: support.path), "dry run has no writes")
        options.dryRun = false; try invoke()
        try check(count == 1 && adds == 1 && clean(), "new import and cleanup")
        let previousExtracts = extracts
        try invoke()
        try check(count == 1 && adds == 1 && extracts == previousExtracts && playlists == 2, "duplicate skips network and adds playlist")
        track = nil; options.best = true; try invoke()
        try check(count == 2 && selectedBest && clean(), "deleted track reimport and best")
        let originalURL = options.url
        options.url = "https://media.example.test/sample"
        expectedMarkers = ["boombox-tools:generic:" + id]
        track?["comment"] = expectedMarkers[0]
        let beforeRepair = playlists
        options.dryRun = true; try invoke()
        try check(playlists == beforeRepair && count == 2, "site video dry run preserves playlist")
        options.dryRun = false; try invoke()
        try check(playlists == beforeRepair + 1 && count == 2 && adds == 2, "site video reconciles without redownload")
        track = nil; try invoke()
        try check(count == 3 && playlists == beforeRepair + 2, "reimport for a generic website passes its canonical identity")
        options.url = originalURL
        expectedMarkers = [marker]
        for failure in ["extract-failure", "inspect-failure", "download-failure", "reject", "cancel"] {
            track = nil; mode = failure
            try reject(failure) { try invoke() }
            try check(clean(), "cleanup " + failure)
            cancelled = false
        }
        mode = "playlist-failure"; track = nil
        try reject("playlist failure") { try invoke() }
        let before = count
        mode = "normal"; try invoke()
        try check(count == before && clean(), "playlist recovery without download")
        for failure in ["lost", "unknown"] {
            mode = failure; track = nil
            try reject(failure) { try invoke() }
            try check(fm.fileExists(atPath: track!["location"] as! String) && clean(), "registered copy protected")
        }
        track = nil; mode = "direct"; try invoke()
        try check(fm.fileExists(atPath: track!["location"] as! String) && clean(), "direct Music reference preserved")
        try MusicImport.withLock(support) { try reject("shared importer lock") { try invoke() } }
        try check(try VideoOptions.parse(["--cookies-from-browser", "chrome:Profile 1", options.url]).cookiesFromBrowser == "chrome:Profile 1", "browser profile argument")
        for args in [[], ["--cookies-from-browser"], ["--cookies-from-browser", "", options.url], ["--playlist", "", options.url], ["--best", "--best", options.url], [options.url, options.url], ["file:///tmp/audio"]] {
            try reject("invalid arguments") { _ = try VideoOptions.parse(args) }
        }
        try reject("obsolete video resume option") { _ = try VideoOptions.parse(["--resume", options.url]) }
        let bytes = try ImportProcesses.output(URL(fileURLWithPath: "/bin/bash"), ["-c", "head -c 1048576 /dev/zero"], timeout: 5)
        try check(bytes.count == 1048576, "large stdout drained")
        let bulk = Data(repeating: 65, count: 1024 * 1024)
        try check(try ImportProcesses.output(URL(fileURLWithPath: "/bin/cat"), [], input: bulk, timeout: 5) == bulk, "large stdin/stdout roundtrip")
        try reject("early stdin close") { _ = try ImportProcesses.output(URL(fileURLWithPath: "/usr/bin/true"), [], input: bulk, timeout: 2) }
        try reject("descendant holding stdout") { _ = try ImportProcesses.output(URL(fileURLWithPath: "/bin/sh"), ["-c", "sleep 20 & exit 0"], timeout: 0.2) }
        let started = ProcessInfo.processInfo.systemUptime
        try reject("mid-process cancellation") {
            _ = try ImportProcesses.output(URL(fileURLWithPath: "/bin/sleep"), ["30"], timeout: 5,
                cancelled: { ProcessInfo.processInfo.systemUptime - started > 0.1 })
        }
        try check(ProcessInfo.processInfo.systemUptime - started < 2, "cancellation finishes before timeout")
        try reject("timeout") { _ = try ImportProcesses.output(URL(fileURLWithPath: "/bin/sleep"), ["30"], timeout: 0.2) }
    }
}
