import Foundation

@main struct ImportFoundationTests {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let ffmpeg = URL(fileURLWithPath: CommandLine.arguments[2])
        let fm = FileManager.default
        func check(_ condition: Bool, _ name: String) throws {
            guard condition else { throw MusicImportError("FAIL " + name) }
            print("PASS " + name)
        }
        func reject(_ name: String, _ body: () throws -> Void) throws {
            do { try body() } catch { print("PASS " + name); return }
            throw MusicImportError("FAIL " + name)
        }
        func run(_ args: [String]) throws {
            let p = Process(); p.executableURL = ffmpeg; p.arguments = ["-nostdin", "-v", "error", "-n"] + args
            try p.run(); p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw MusicImportError("FFmpeg failed") }
        }
        let source = root.appendingPathComponent("source.wav")
        let converted = root.appendingPathComponent("converted.m4a")
        let shorter = root.appendingPathComponent("shorter.wav")
        let gain = pow(10.0, -0.1 / 20.0) / 1.25
        try run(["-f", "lavfi", "-i", "aevalsrc=0.4*sin(2*PI*997*t)|-1.25:s=48000:d=0.4", "-c:a", "pcm_f32le", source.path])
        try run(["-i", source.path, "-af", "volume=\(gain):precision=double", "-c:a", "alac", "-sample_fmt", "s32p", "-bits_per_raw_sample", "24", converted.path])
        try AudioVerifier.verify(ffmpeg: ffmpeg, source: source, result: converted, gain: gain, quantized: true)
        print("PASS float ALAC waveform")
        try AudioVerifier.verify(ffmpeg: ffmpeg, source: source, result: source)
        print("PASS exact waveform")
        try reject("wrong gain") { try AudioVerifier.verify(ffmpeg: ffmpeg, source: source, result: converted, quantized: true) }
        try run(["-i", source.path, "-t", "0.1", "-c:a", "pcm_f32le", shorter.path])
        try reject("sample count") { try AudioVerifier.verify(ffmpeg: ffmpeg, source: source, result: shorter) }
        let media = root.appendingPathComponent("media", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        try fm.createDirectory(at: media, withIntermediateDirectories: true)
        try MusicImport.withLock(support) {
            try reject("shared lock") { try MusicImport.withLock(support) {} }
        }
        let managed = MusicImport.support(in: root)
        try check(managed.path == root.path + "/Library/Application Support/boombox-tools", "dedicated support path")
        try fm.createDirectory(at: managed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: managed, withDestinationURL: media)
        try reject("managed symlink refused before lock creation") { try MusicImport.withLock(managed) {} }
        try check(try fm.contentsOfDirectory(atPath: media.path).isEmpty, "link target untouched")
        try fm.removeItem(at: managed)
        try MusicImport.withLock(managed) {
            let parent = managed.appendingPathComponent("import-file")
            try fm.createSymbolicLink(at: parent, withDestinationURL: media)
            try reject("session parent link refused") { _ = try MusicImport.sessions(in: managed, for: "import-file") }
            try check(try fm.contentsOfDirectory(atPath: media.path).isEmpty, "no session created in target")
        }
        var track: [String: Any] = [:]
        var mode = "copy", calls = [String]()
        var logs = [String]()
        let bridge: MusicRequest = { action, request in
            calls.append(action)
            switch action {
            case "add":
                let path = URL(fileURLWithPath: request["path"] as! String)
                if mode == "reject" { throw MusicImportError("rejected") }
                let destination = mode == "copy" ? media.appendingPathComponent("library.m4a") : mode == "move" ? media.appendingPathComponent("moved.m4a") : path
                if mode == "move" { try fm.moveItem(at: path, to: destination) }
                else if destination != path { try fm.copyItem(at: path, to: destination) }
                track = ["id": "ABC", "location": destination.path, "title": "Music"]
                if mode == "lost" || mode == "unknown" { throw MusicImportError("lost response") }
                return track
            case "status": return track
            case "playlist": return ["added": true]
            case "references":
                if mode == "unknown" { throw MusicImportError("unknown reference") }
                return track["location"] as? String == request["path"] as? String ? [track] : [[String: Any]]()
            default: throw MusicImportError("unexpected action")
            }
        }
        func register() throws -> URL {
            try MusicImport.withLock(support) {
                try MusicImport.register(ready: converted, media: media, group: "File Imports", marker: "marker", playlist: "Test", bridge: bridge,
                    verify: { a, b in
                        guard try Data(contentsOf: a) == Data(contentsOf: b) else { throw MusicImportError("copy mismatch") }
                    }, log: { logs.append($0) })
            }
        }
        let saved = try register()
        try check(saved.lastPathComponent == "library.m4a" && !fm.fileExists(atPath: media.appendingPathComponent("File Imports").path), "copy and cleanup")
        try check(calls == ["add", "playlist", "status", "references"], "registration sequence")
        calls = []; mode = "move"; track = [:]
        let moved = try register()
        try check(moved.lastPathComponent == "moved.m4a" && calls == ["add", "playlist", "status"], "moved copy needs no reference query")
        calls = []; mode = "direct"; track = [:]
        let direct = try register()
        try check(fm.fileExists(atPath: direct.path) && calls == ["add", "playlist", "status"], "confirmed reference needs no reference query")
        mode = "lost"; track = [:]
        try reject("lost response") { _ = try register() }
        try check(fm.fileExists(atPath: track["location"] as! String), "referenced copy survives")
        mode = "unknown"; track = [:]
        try reject("unknown reference") { _ = try register() }
        try check(fm.fileExists(atPath: track["location"] as! String) && !logs.isEmpty, "unknown copy survives")
        mode = "reject"; track = [:]
        let group = media.appendingPathComponent("File Imports")
        let before = try fm.contentsOfDirectory(atPath: group.path).sorted()
        try reject("registration rejected") { _ = try register() }
        let after = try fm.contentsOfDirectory(atPath: group.path).sorted()
        try check(before == after, "rejected copy cleaned")
        let other = root.appendingPathComponent("other")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let link = media.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: other)
        try reject("outside symlink") {
            _ = try MusicImport.register(ready: converted, media: media, group: "link", marker: "marker", playlist: nil, bridge: bridge, verify: { _, _ in }, log: { _ in })
        }
        try check(try fm.contentsOfDirectory(atPath: other.path).isEmpty, "outside untouched")
        mode = "direct"; track = [:]
        let corruptBridge: MusicRequest = { action, request in
            let response = try bridge(action, request)
            if action == "add" { try Data("wrong audio".utf8).write(to: URL(fileURLWithPath: track["location"] as! String)) }
            return response
        }
        try reject("registered waveform mismatch") {
            _ = try MusicImport.register(ready: converted, media: media, group: "File Imports", marker: "marker", playlist: nil, bridge: corruptBridge,
                verify: { a, b in
                    guard try Data(contentsOf: a) == Data(contentsOf: b) else { throw MusicImportError("copy mismatch") }
                }, log: { logs.append($0) })
        }
        try check(try Data(contentsOf: URL(fileURLWithPath: track["location"] as! String)) == Data("wrong audio".utf8), "registered mismatched copy protected")
        var replacement: URL?
        try reject("staging replacement") {
            _ = try MusicImport.register(ready: converted, media: media, group: "File Imports", marker: "marker", playlist: nil, bridge: bridge,
                verify: { _, b in
                    replacement = b
                    // Keep the original inode alive so this checks identity, not inode reuse.
                    try fm.moveItem(at: b, to: b.appendingPathExtension("original"))
                    try Data("unrelated".utf8).write(to: b)
                    throw MusicImportError("verify failed")
                }, log: { logs.append($0) })
        }
        try check(try Data(contentsOf: replacement!) == Data("unrelated".utf8), "replacement file never removed")
        // The source is private, but the registration copy is already in
        // Music's media directory while the response is pending.
        var edited: URL?
        let edit = Data("changed in place".utf8)
        try reject("registration failure after in-place change") {
            _ = try MusicImport.register(ready: converted, media: media, group: "File Imports", marker: "marker", playlist: nil,
                bridge: { action, request in
                    if action == "references" { return [[String: Any]]() }
                    guard action == "add", let path = request["path"] as? String else { throw MusicImportError("unexpected action") }
                    let file = URL(fileURLWithPath: path)
                    let handle = try FileHandle(forWritingTo: file)
                    try handle.write(contentsOf: edit)
                    try handle.close()
                    edited = file
                    throw MusicImportError("lost response")
                }, verify: { _, _ in }, log: { logs.append($0) })
        }
        guard let edited else { throw MusicImportError("in-place change not exercised") }
        try check(try Data(contentsOf: edited).starts(with: edit) && logs.last?.contains(edited.path) == true,
                  "retain and report in-place edit even without a Music reference")
        let fifoSupport = root.appendingPathComponent("fifo-lock")
        try fm.createDirectory(at: fifoSupport, withIntermediateDirectories: false)
        guard mkfifo(fifoSupport.appendingPathComponent("import.lock").path, 0o600) == 0 else { throw MusicImportError("mkfifo") }
        try reject("import FIFO lock rejected") { try MusicImport.withLock(fifoSupport) {} }
        let linkSupport = root.appendingPathComponent("link-lock")
        try fm.createDirectory(at: linkSupport, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: linkSupport.appendingPathComponent("import.lock"), withDestinationURL: converted)
        try reject("import symlink lock rejected") { try MusicImport.withLock(linkSupport) {} }
        try check(!MusicImport.contains(media, root.appendingPathComponent("media-other/file")), "media path boundary")
    }
}
