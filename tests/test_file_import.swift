import Foundation

@main struct FileImportTests {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]), ffmpeg = URL(fileURLWithPath: CommandLine.arguments[2]), ffprobe = URL(fileURLWithPath: CommandLine.arguments[3]), shasum = URL(fileURLWithPath: CommandLine.arguments[4])
        let fm = FileManager.default, input = root.appendingPathComponent("input"), media = root.appendingPathComponent("media"), support = root.appendingPathComponent("support")
        try fm.createDirectory(at: input, withIntermediateDirectories: true); try fm.createDirectory(at: media, withIntermediateDirectories: true)
        func check(_ condition: Bool, _ label: String) throws { guard condition else { throw MusicImportError(label) }; print("PASS " + label) }
        func run(_ args: [String]) throws { _ = try AudioMediaTools.output(ffmpeg, ["-v", "error", "-nostdin", "-n"] + args) }
        let cover = root.appendingPathComponent("cover.png")
        try run(["-f", "lavfi", "-i", "color=red:s=48x32", "-frames:v", "1", "-threads", "1", cover.path])
        let flac = input.appendingPathComponent("01 音楽.flac"), aac = input.appendingPathComponent("02 AAC.m4a"), wav = input.appendingPathComponent("03 WAV.wav")
        try run(["-f", "lavfi", "-i", "sine=duration=0.2", "-i", cover.path, "-map", "0:a", "-map", "1:v", "-c:a", "flac", "-c:v", "copy", "-disposition:v", "attached_pic", "-metadata", "title=曲名", "-metadata", "artist=演奏者", "-metadata", "comment=元コメント\n", flac.path])
        try run(["-f", "lavfi", "-i", "sine=duration=0.2", "-c:a", "aac", aac.path])
        try run(["-f", "lavfi", "-i", "sine=duration=0.2", "-c:a", "pcm_s16le", wav.path])
        let bad = input.appendingPathComponent("00 bad.flac"); try Data("bad".utf8).write(to: bad)
        let nested = input.appendingPathComponent("sub"); try fm.createDirectory(at: nested, withIntermediateDirectories: true); try fm.copyItem(at: aac, to: nested.appendingPathComponent("nested.m4a"))
        try fm.createSymbolicLink(at: input.appendingPathComponent("link.m4a"), withDestinationURL: aac)
        var tracks = [String: [String: Any]](), adds = 0, logs = [String]()
        var playlistMarkers = [String]()
        let bridge: MusicRequest = { action, request in
            switch action {
            case "inspect": return ["mediaFolder": media.path, "tracks": tracks[request["marker"] as! String].map { [$0] } ?? []] as [String: Any]
            case "add":
                adds += 1
                let track: [String: Any] = ["id": String(adds), "location": request["path"]!, "title": request["title"]!, "comment": request["comment"]!]
                tracks[request["marker"] as! String] = track; return track
            case "status": return tracks.values.first { $0["id"] as? String == request["id"] as? String }!
            case "playlist":
                guard let marker = request["marker"] as? String, let id = request["id"] as? String,
                      tracks[marker]?["id"] as? String == id else { throw MusicImportError("missing file identity for playlist") }
                playlistMarkers.append(marker)
                return ["added": true]
            case "references": return tracks.values.filter { $0["location"] as? String == request["path"] as? String }
            default: throw MusicImportError("unexpected action")
            }
        }
        let importer = FileImporter(ffmpeg: ffmpeg, ffprobe: ffprobe, shasum: shasum, bridge: bridge, log: { logs.append($0) })
        let before = try [flac, aac, wav].map(importer.hash)
        let dry = try importer.importDirectory(input, support: support, playlist: "Test", dryRun: true)
        try check(dry == 1 && adds == 0 && !fm.fileExists(atPath: support.path), "dry run read only, error reported")
        let result = try importer.importDirectory(input, support: support, playlist: "Test", dryRun: false)
        if adds != 3 { print(logs.joined(separator: "\n")) }
        try check(result == 1 && adds == 3, "bad input does not stop subsequent files")
        let expectedMarkers = before.map { "boombox-tools:file:" + $0 }
        try check(playlistMarkers == expectedMarkers, "new library tracks reconcile playlist by input hash")
        try check(try [flac, aac, wav].map(importer.hash) == before, "original files unchanged")
        let f = tracks["boombox-tools:file:" + before[0]]!
        let ready = URL(fileURLWithPath: f["location"] as! String), metadata = try importer.metadata(ready)
        try check(metadata.tags["title"] == "曲名" && metadata.tags["artist"] == "演奏者", "Japanese tags")
        try check(metadata.tags["comment"] == "元コメント\nboombox-tools:file:" + before[0], "original comment and marker")
        try check(metadata.pictures.count == 1, "original artwork copied")
        try check(try fm.contentsOfDirectory(atPath: support.appendingPathComponent("import-file/sessions").path).isEmpty, "work removed")
        try fm.removeItem(at: bad)
        let second = try importer.importDirectory(input, support: support, playlist: "Test", dryRun: false)
        try check(second == 0 && adds == 3, "duplicate skip, no recursion or symlink follow")
        try check(playlistMarkers == expectedMarkers + expectedMarkers, "registered tracks also reconcile playlist by input hash")

        let aiff = input.appendingPathComponent("04 AIFF.aiff")
        try run(["-f", "lavfi", "-i", "sine=duration=0.2", "-i", cover.path,
                 "-map", "0:a", "-map", "1:v", "-c:a", "pcm_s24be", "-c:v", "copy", "-disposition:v", "attached_pic",
                 "-metadata", "artist=演奏者", "-metadata", "album=試験盤", "-metadata", "comment=元の注記", "-write_id3v2", "1", aiff.path])
        let aiffMarker = "boombox-tools:file:" + (try importer.hash(aiff))
        let withAIFF = try importer.importDirectory(input, support: support, playlist: "Test", dryRun: false)
        try check(withAIFF == 0 && adds == 4, "AIFF with ID3 artwork imports")
        guard let path = tracks[aiffMarker]?["location"] as? String else { throw MusicImportError("missing AIFF location") }
        let aiffTags = try importer.metadata(URL(fileURLWithPath: path))
        try check(aiffTags.tags["album"] == "試験盤" && aiffTags.tags["artist"] == "演奏者" && aiffTags.pictures.count == 1 &&
                  aiffTags.tags["comment"] == "元の注記\n" + aiffMarker, "AIFF ID3 fields and attached artwork survive tagging")

        let layouts = root.appendingPathComponent("layouts")
        try fm.createDirectory(at: layouts, withIntermediateDirectories: true)
        let surround = layouts.appendingPathComponent("surround.flac")
        let remux = layouts.appendingPathComponent("surround.m4a")
        let stereo = layouts.appendingPathComponent("stereo.flac")
        let surroundAAC = layouts.appendingPathComponent("aac.m4a")
        let tones = [220, 330, 440, 55, 550, 660].map { "0.03*sin(2*PI*\($0)*t)" }.joined(separator: "|")
        try run(["-f", "lavfi", "-i", "aevalsrc=\(tones):s=48000:d=0.256:c=5.1", "-i", cover.path,
                 "-map", "0:a", "-map", "1:v", "-c:a", "flac", "-sample_fmt", "s16",
                 "-c:v", "copy", "-disposition:v", "attached_pic", surround.path])
        try run(["-i", surround.path, "-map", "0:a", "-c:a", "alac", remux.path])
        try run(["-i", surround.path, "-map", "0:a", "-c:a", "flac", "-ac", "2", stereo.path])
        try run(["-i", surround.path, "-map", "0:a", "-c:a", "aac", surroundAAC.path])
        let cases = [(surround, "mp4", "alac", "5.1", "alac"), (remux, "mp4", "alac", "5.1", "remux"),
                     (stereo, "m4a", "alac", "stereo", "alac"), (surroundAAC, "m4a", "aac", "5.1", "remux")]
        let originalHashes = try cases.map { try importer.hash($0.0) }
        let initialAdds = adds
        logs.removeAll()
        try check(try importer.importDirectory(layouts, support: support, playlist: nil, dryRun: true) == 0 &&
                  adds == initialAdds, "registration format dry run is read only")
        let preview = logs
        let status = try importer.importDirectory(layouts, support: support, playlist: nil, dryRun: false)
        if status != 0 { print(logs.joined(separator: "\n")) }
        try check(status == 0 && adds == initialAdds + cases.count, "register all four audio layouts")
        for ((source, ext, codec, layout, operation), hash) in zip(cases, originalHashes) {
            let name = source.lastPathComponent, marker = "boombox-tools:file:" + hash
            guard let path = tracks[marker]?["location"] as? String else { throw MusicImportError("no registration for " + name) }
            let output = URL(fileURLWithPath: path)
            try check(output.pathExtension == ext, "Music add receives .\(ext) for \(name)")
            try check(preview.contains("IMPORT \(name): \(operation) -> \(ext)"),
                      "dry run agrees with registration for " + name)
            let mediaInfo = try AudioMediaTools.probe(ffprobe, output), stream = try mediaInfo.singleAudio()
            try check(!mediaInfo.hasVideo && stream.codec == codec && stream.layout == layout &&
                      stream.sampleRate == 48000, "retains audio format and channel layout for " + name)
            try AudioMediaTools.verifyExactPCM(ffmpeg, source: source, result: output)
            try check(try importer.hash(source) == hash, "original unchanged for " + name)
        }
        try check(try importer.importDirectory(layouts, support: support, playlist: nil, dryRun: false) == 0 &&
                  adds == initialAdds + cases.count, "registration suffix does not change duplicate identity")
    }
}
