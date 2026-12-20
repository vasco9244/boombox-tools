import Foundation

@main struct VideoDownloadTests {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let ffmpeg = URL(fileURLWithPath: CommandLine.arguments[2])
        let fm = FileManager.default
        func check(_ ok: Bool, _ label: String) throws { guard ok else { throw MusicImportError("FAIL " + label) }; print("PASS " + label) }
        func reject(_ label: String, _ body: () throws -> Void) throws {
            do { try body() } catch { print("PASS " + label); return }
            throw MusicImportError("FAIL " + label)
        }
        var mode = "valid", calls = 0, args = [String](), logs = [String]()
        let fixture: [String: Any] = ["id": "fixture", "formats": [["format_id": "140"]]]
        let outside = root.appendingPathComponent("outside.m4a")
        try Data([1]).write(to: outside)
        let config = root.appendingPathComponent("test config")
        try "--enable-file-urls\n".write(to: config, atomically: true, encoding: .utf8)
        let browser = "chrome:Profile 1"
        // 16×16 solid black lossless WebP. The installed FFmpeg can decode WebP
        // even when it has no WebP encoder.
        let webp = Data([82, 73, 70, 70, 26, 0, 0, 0, 87, 69, 66, 80, 86, 80, 56, 76,
                         14, 0, 0, 0, 47, 15, 192, 3, 0, 7, 16, 17, 253, 15, 68, 68, 255, 3])
        let tool = VideoDownload(configFile: config, cookiesFromBrowser: browser, executable: URL(fileURLWithPath: "/mock/yt-dlp"), ffmpeg: ffmpeg, run: { _, arguments, directory, input in
            calls += 1; args = arguments
            for (key, value) in [("--config-locations", config.path), ("--cookies-from-browser", browser)] {
                guard let index = arguments.firstIndex(of: key), arguments.dropFirst(index + 1).first == value else {
                    throw MusicImportError("missing yt-dlp option " + key)
                }
            }
            if directory == nil {
                if mode == "playlist" { return Data("{\"entries\":[]}".utf8) }
                return try JSONSerialization.data(withJSONObject: fixture)
            }
            let work = directory!
            let payload = work.appendingPathComponent("request.json")
            try check(!fm.fileExists(atPath: payload.path) && arguments.contains("-") && input != nil, "metadata via stdin")
            let loaded = try JSONSerialization.jsonObject(with: input!) as? [String: Any]
            try check(loaded?["id"] as? String == "fixture", "metadata payload")
            let audio = work.appendingPathComponent("audio.m4a")
            if mode == "symlink" { try fm.createSymbolicLink(at: audio, withDestinationURL: outside) }
            else { try Data([1, 2]).write(to: audio) }
            if mode == "signed" {
                try fm.copyItem(at: root.appendingPathComponent("button.png"), to: work.appendingPathComponent("cover.png"))
            } else if mode != "no-cover" { try webp.write(to: work.appendingPathComponent("cover.webp")) }
            if mode == "two-covers" { try Data([4]).write(to: work.appendingPathComponent("cover.jpg")) }
            if mode == "multiple" { return Data("\"audio.m4a\"\n\"audio.webm\"\n".utf8) }
            let path = mode == "outside" ? outside.path : mode == "absolute" ? audio.path : "audio.m4a"
            return try JSONSerialization.data(withJSONObject: path, options: [.fragmentsAllowed])
        }, log: { logs.append($0) })
        let info = try tool.extract("https://example.invalid/video")
        try check(info["id"] as? String == "fixture" && args.suffix(2) == ["--", "https://example.invalid/video"], "extract exact URL")
        mode = "playlist"; try reject("playlist rejected") { _ = try tool.extract("https://example.invalid/list") }
        let selected = ["format_id": "140"]
        func download(_ name: String) throws -> VideoDownloadResult { try tool.download(info: info, selected: selected, work: root.appendingPathComponent(name, isDirectory: true)) }
        mode = "valid"; let result = try download("valid")
        try check(result.audio.lastPathComponent == "audio.m4a" && result.thumbnail?.file.lastPathComponent == "cover.webp", "relative output and original thumbnail")
        try check(args.contains("bestaudio[format_id=\"140\"]") && args.contains("--no-plugin-dirs") && !args.contains("--extract-audio") && !args.contains("--embed-thumbnail"), "exact format and no postprocessors")
        try check(!fm.fileExists(atPath: root.appendingPathComponent("valid/request.json").path), "request metadata removed")
        mode = "absolute"; _ = try download("absolute"); print("PASS absolute output")
        mode = "no-cover"; let noCover = try download("no-cover"); try check(noCover.thumbnail == nil && !logs.isEmpty, "missing thumbnail reported")
        for invalid in ["outside", "symlink", "multiple", "two-covers"] {
            mode = invalid; try reject(invalid) { _ = try download(invalid) }
            try check(!fm.fileExists(atPath: root.appendingPathComponent(invalid + "/request.json").path), "request removed on failure")
        }
        // Exercise installed yt-dlp's stdin JSON, selector, output template and printed path.
        // File URLs are enabled only for this synthetic fixture; the production CLI uses HTTP(S).
        let sample = root.appendingPathComponent("sample.m4a")
        _ = try ImportProcesses.output(URL(fileURLWithPath: "/usr/bin/env"), ["ffmpeg", "-v", "error", "-nostdin", "-n", "-f", "lavfi", "-i", "sine=duration=0.2", "-c:a", "aac", sample.path])
        let format = ["format_id": "140", "ext": "m4a", "vcodec": "none", "acodec": "mp4a.40.2", "url": sample.absoluteString]
        let infoJSON: [String: Any] = ["id": "fixture", "title": "QA", "extractor": "generic", "extractor_key": "Generic", "webpage_url": "https://example.invalid/fixture", "formats": [format]]
        let real = VideoDownload(configFile: config, executable: URL(fileURLWithPath: "/usr/bin/env"), ffmpeg: ffmpeg, run: { exe, args, cwd, payload in
            try ImportProcesses.output(exe, ["yt-dlp"] + args, directory: cwd, input: payload, timeout: 15)
        }, log: { logs.append($0) })
        let downloaded = try real.download(info: infoJSON, selected: format, work: root.appendingPathComponent("local-yt-dlp"))
        try check(try Data(contentsOf: sample) == Data(contentsOf: downloaded.audio) && downloaded.codec == "mp4a.40.2", "installed yt-dlp downloads fixed format via stdin")

        func picture(_ name: String, _ size: String, _ color: String, filters: String = "") throws -> URL {
            let file = root.appendingPathComponent(name + ".png")
            _ = try ImportProcesses.output(URL(fileURLWithPath: "/usr/bin/env"), [
                "ffmpeg", "-v", "error", "-nostdin", "-n", "-f", "lavfi", "-i", "color=c=\(color):s=\(size)" + filters,
                "-frames:v", "1", "-update", "1", file.path,
            ])
            return file
        }
        let square = try picture("square", "600x600", "red")
        let banner = try picture("banner", "2000x240", "blue")
        let portrait = try picture("portrait", "720x1080", "green")
        func checkArtwork(_ name: String, _ candidates: [[String: Any]], expected: URL, warning: Bool = false) throws {
            logs.removeAll()
            var request = infoJSON
            request["thumbnails"] = candidates
            let result = try real.download(info: request, selected: format, work: root.appendingPathComponent(name))
            guard let cover = result.thumbnail else { throw MusicImportError("FAIL no artwork: " + name) }
            try check(try Data(contentsOf: cover.file) == Data(contentsOf: expected), name)
            try check(logs.filter { $0.hasPrefix("WARN") }.count == (warning ? 1 : 0), name + " warning policy")
        }
        let knownSquare: [String: Any] = ["url": square.absoluteString, "width": 600, "height": 600, "preference": 1]
        let unknownBanner: [String: Any] = ["url": banner.absoluteString, "preference": 3]
        let unknownPortrait: [String: Any] = ["url": portrait.absoluteString, "preference": 0]
        // The largest canvas (800²) only yields 400² after removing its bars.
        let padded = root.appendingPathComponent("padded.png")
        _ = try ImportProcesses.output(ffmpeg, ["-v", "error", "-nostdin", "-n", "-f", "lavfi",
            "-i", "color=orange:s=800x400,pad=800:800:0:200", "-frames:v", "1", padded.path])
        let nominallyLargest: [String: Any] = ["url": padded.absoluteString, "width": 800, "height": 800, "preference": 5]
        try checkArtwork("active-square-beats-larger-padded-canvas", [knownSquare, nominallyLargest], expected: square)
        try checkArtwork("active-square-unknown-sizes", [knownSquare, ["url": padded.absoluteString]], expected: square)
        var duplicate = infoJSON
        duplicate["thumbnails"] = [knownSquare, nominallyLargest, knownSquare]
        let duplicateResult = try real.download(info: duplicate, selected: format, work: root.appendingPathComponent("duplicates"))
        let files = try fm.contentsOfDirectory(atPath: duplicateResult.audio.deletingLastPathComponent().path)
        try check(files.filter { $0.hasPrefix("cover.") }.count == 2 && duplicateResult.thumbnail?.side == 600,
                  "one download per distinct thumbnail URL")
        try checkArtwork("known-short-edge-with-unavailable-largest", [
            knownSquare,
            ["url": banner.absoluteString, "width": 2000, "height": 240, "preference": 2],
            ["url": root.appendingPathComponent("missing.png").absoluteString, "width": 1600, "height": 1600, "preference": 3],
        ], expected: square)
        try checkArtwork("largest-unknown-beats-known", [unknownPortrait, knownSquare, unknownBanner], expected: portrait)
        let corrupt = root.appendingPathComponent("broken.png")
        try Data("not an image".utf8).write(to: corrupt)
        try checkArtwork("largest-known-beats-unknown-and-invalid", [
            knownSquare, unknownBanner, ["url": corrupt.absoluteString, "preference": 4],
        ], expected: square)
        try checkArtwork("all-unknown-measured", [unknownPortrait, unknownBanner], expected: portrait)
        let tie = try picture("same-short-edge", "600x640", "yellow")
        try checkArtwork("equal-short-edge-keeps-yt-dlp-preference", [
            knownSquare, ["url": tie.absoluteString, "width": 600, "height": 640, "preference": 2],
        ], expected: tie)
        try checkArtwork("unknown-equal-short-edge-keeps-yt-dlp-preference", [
            ["url": tie.absoluteString, "preference": 0], knownSquare,
        ], expected: square)

        // Same background, independent shapes. A larger canvas with an overlay
        // must not stop the search for a smaller, clean original.
        func artwork(_ name: String, disc: Bool, triangle: Bool, pad: Bool = false, dim: Bool = false) throws -> URL {
            let circle = "lt(hypot(X-W/2,Y-H/2),72)"
            let arrow = "gte(X,W/2-20)*lte(52*abs(Y-H/2),31*(W/2+32-X))"
            let rgb = ["r", "g", "b"].map { channel -> String in
                let pixel = "\(channel)(X,Y)"
                let alpha = dim ? 0.74 : 0.45
                let base = disc ? "if(\(circle),\(alpha)*\(pixel),\(pixel))" : pixel
                let value = triangle ? "if(\(arrow),255,\(base))" : base
                return "\(channel)='\(value)'"
            }.joined(separator: ":")
            return try picture(name, pad ? "960x400" : "960x720", dim ? "0x121625" : "0x4a98ce",
                               filters: ",format=rgb24,geq=" + rgb + (pad ? ",pad=960:840:0:220:black" : ""))
        }
        let original = try picture("original", "960x540", "0x4a98ce")
        let button = try artwork("button", disc: true, triangle: true)
        let shadow = try artwork("dim-button", disc: true, triangle: true, dim: true)
        let compressed = root.appendingPathComponent("button.jpg")
        _ = try ImportProcesses.output(ffmpeg, ["-v", "error", "-nostdin", "-n", "-i", button.path,
            "-frames:v", "1", "-q:v", "8", "-update", "1", compressed.path])
        let disc = try artwork("disc", disc: true, triangle: false)
        let arrow = try artwork("arrow", disc: false, triangle: true)
        let paddedButton = try artwork("padded-button", disc: true, triangle: true, pad: true)
        let clean: [String: Any] = ["url": original.absoluteString, "width": 960, "height": 540, "id": "ogp"]
        let marked: [String: Any] = ["url": button.absoluteString, "width": 960, "height": 720, "id": "largeUrl"]
        try checkArtwork("clean-beats-large-button", [clean, marked], expected: original)
        try checkArtwork("clean-beats-dim-button", [clean, ["url": shadow.absoluteString]], expected: original)
        try checkArtwork("clean-beats-compressed-button", [["url": compressed.absoluteString], clean], expected: original)
        try checkArtwork("largest-active-clean", [unknownBanner, clean, nominallyLargest, marked], expected: original)
        try checkArtwork("disc-alone", [clean, ["url": disc.absoluteString]], expected: disc)
        try checkArtwork("triangle-alone", [clean, ["url": arrow.absoluteString]], expected: arrow)
        try checkArtwork("all-marked", [marked, ["url": paddedButton.absoluteString]], expected: button, warning: true)

        // Run the warning path with a signed URL only through the offline mock.
        mode = "signed"
        logs.removeAll()
        var signed = fixture
        signed["thumbnails"] = [["url": "https://example.invalid/test.png?sig=fixture-signature"]]
        let fallback = try tool.download(info: signed, selected: selected, work: root.appendingPathComponent("signed"))
        try check(fallback.thumbnail?.side == 720 && logs.filter { $0.hasPrefix("WARN") }.count == 1 &&
                  !logs.contains { $0.contains("example.invalid") || $0.contains("fixture-signature") || $0.contains(root.path) },
                  "single marked fallback warns without disclosing URL, signature or path")
        mode = "valid"
        let count = calls
        try reject("unsafe format ID") { _ = try tool.download(info: info, selected: ["format_id": "bad\"id"], work: root.appendingPathComponent("bad-id")) }
        try check(calls == count && !fm.fileExists(atPath: root.appendingPathComponent("bad-id").path), "unsafe format has no side effects")
        try reject("existing workspace") { _ = try download("valid") }
        try check(try Data(contentsOf: outside) == Data([1]), "outside file unchanged")
    }
}
