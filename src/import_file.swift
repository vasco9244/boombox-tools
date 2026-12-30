import Foundation

struct FileImporter {
    let ffmpeg: URL
    let ffprobe: URL
    let shasum: URL
    let bridge: MusicRequest
    let log: (String) -> Void
    var preview: ((String) -> Void)?
    var cancelled: () -> Bool = { false }

    static let extensions: Set<String> = ["m4a", "m4b", "m4p", "aac", "mp3", "wav", "aif", "aiff", "aifc", "flac", "ac3", "eac3", "ogg", "oga", "opus", "wma", "asf", "caf", "alac", "mka", "mkv", "mp4", "m4v", "mov", "webm", "avi", "mpeg", "mpg", "ts", "mts", "m2ts", "flv", "ape", "wv", "tta", "au", "amr"]

    func hash(_ file: URL) throws -> String {
        let data = try ImportProcesses.output(shasum, ["-a", "256"], inputFile: file)
        let digest = String(decoding: data, as: UTF8.self).split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        guard digest.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else { throw MusicImportError("Cannot verify SHA-256.") }
        return digest
    }

    struct Metadata {
        let tags: [String: String]
        let pictures: [Int]
    }
    func metadata(_ file: URL) throws -> Metadata {
        let json = try AudioMediaTools.output(ffprobe, ["-v", "error", "-show_streams", "-show_format", "-of", "json", file.path])
        let object = try MusicImport.object(JSONSerialization.jsonObject(with: json))
        guard let format = object["format"] as? [String: Any], let streams = object["streams"] as? [[String: Any]] else { throw MusicImportError("Cannot verify tags.") }
        var tags = [String: String](), pictures = [Int]()
        func merge(_ value: Any?) {
            for (key, value) in value as? [String: String] ?? [:] { tags[key.lowercased()] = value }
        }
        merge(format["tags"])
        for stream in streams {
            if stream["codec_type"] as? String == "audio" { merge(stream["tags"]) }
            if stream["codec_type"] as? String == "video", (stream["disposition"] as? [String: Any])?["attached_pic"] as? Int == 1, let index = stream["index"] as? Int { pictures.append(index) }
        }
        return Metadata(tags: tags, pictures: pictures)
    }

    func pictureHashes(_ file: URL, _ indices: [Int]) throws -> [String] {
        try indices.map { index in
            let data = try AudioMediaTools.output(ffprobe, ["-v", "error", "-select_streams", String(index), "-show_packets", "-show_data_hash", "sha256", "-show_entries", "packet=data_hash", "-of", "json", file.path])
            let object = try MusicImport.object(JSONSerialization.jsonObject(with: data))
            guard let packets = object["packets"] as? [[String: String]], !packets.isEmpty, packets.allSatisfy({ $0["data_hash"] != nil }) else { throw MusicImportError("Cannot verify artwork.") }
            return packets.compactMap { $0["data_hash"] }.joined(separator: ":")
        }
    }

    func prepare(source: URL, work: URL, plan: AudioPlan, marker: String) throws -> (URL, String, String) {
        let original = try metadata(source)
        let title = original.tags["title"].flatMap { $0.isEmpty ? nil : $0 } ?? source.deletingPathExtension().lastPathComponent
        let originalComment = original.tags["comment"] ?? ""
        #if BOOMBOX_UNIFIED
        let comment = originalComment
        #else
        let needsBreak = originalComment.utf8.last.map { $0 != 10 && $0 != 13 } ?? false
        let comment = originalComment + (needsBreak ? "\n" : "") + marker
        #endif
        let output = work.appendingPathComponent(source.deletingPathExtension().lastPathComponent).appendingPathExtension(registrationExtension(plan))
        let gain = plan.needsPeakScan ? try AudioConversion.peakGain(ffmpeg: ffmpeg, source: source) : 1
        if gain < 1 { log("INFO Preventing clipping with \(-20 * log10(gain)) dB attenuation.") }
        // Even already-compatible audio needs a tagged registration copy. No audio re-encoding.
        let audio = plan.operation == .copy ? ["-map", "0:\(plan.stream.index)", "-c:a", "copy"] : try plan.audioOptions(gain: gain)
        var args = ["-nostdin", "-v", "error", "-xerror", "-n", "-i", source.path] + audio
        for index in original.pictures { args += ["-map", "0:\(index)"] }
        if !original.pictures.isEmpty { args += ["-c:v", "copy", "-disposition:v", "attached_pic"] }
        args += ["-map_metadata", "0", "-map_chapters", "-1"]
        for (key, value) in original.tags.sorted(by: { $0.key < $1.key }) where !["title", "comment", "encoder", "major_brand", "minor_version", "compatible_brands"].contains(key) {
            args += ["-metadata", "\(key)=\(value)"]
        }
        args += ["-metadata", "title=\(title)", "-metadata", "comment=\(comment)"]
        if plan.outputExtension == "mp3" { args += ["-id3v2_version", "4", "-write_id3v1", "0"] }
        if ["aif", "aiff"].contains(plan.outputExtension) { args += ["-write_id3v2", "1"] }
        if output.pathExtension == "mp4" { args += ["-f", "ipod"] }
        args += [output.path]
        _ = try AudioMediaTools.output(ffmpeg, args)
        try AudioMediaTools.verifyAttributes(plan, output: AudioMediaTools.probe(ffprobe, output))
        try AudioVerifier.verify(ffmpeg: ffmpeg, source: source, result: output, gain: gain, quantized: plan.needsPeakScan)
        let actual = try metadata(output)
        #if BOOMBOX_UNIFIED
        let matches = (actual.tags["comment"] ?? "").utf8.elementsEqual(comment.utf8)
        #else
        let matches = actual.tags["comment"] == comment
        #endif
        guard matches, actual.tags["title"] == title else { throw MusicImportError("Import comment or title lost.") }
        let beforePictures = try pictureHashes(source, original.pictures)
        let afterPictures = try pictureHashes(output, actual.pictures)
        guard beforePictures == afterPictures else { throw MusicImportError("Artwork mismatch.") }
        for key in ["artist", "album", "album_artist", "date", "track", "disc", "genre", "composer", "lyrics"] {
            if let value = original.tags[key], actual.tags[key] != value { log("INFO Could not preserve every tag. \(key)") }
        }
        return (output, title, comment)
    }

    private func registrationExtension(_ plan: AudioPlan) -> String {
        // On Music 6ch ALAC with the M4A extension is refused. The same bytes
        // import as a song with .mp4. Keep the M4A muxer and all audio checks.
        plan.codec == "alac" && plan.stream.channels == 6 && plan.stream.layout == "5.1" ? "mp4" : plan.outputExtension
    }

    func importDirectory(_ directory: URL, support: URL, playlist: String?, dryRun: Bool,
                         inputs: [URL]? = nil, item: (URL,String,String)->Void = { _,_,_ in }) throws -> Int {
        let fm = FileManager.default
        let files = try inputs ?? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
            .filter { Self.extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        func perform() throws -> Int {
            var failed = 0, saved = 0, skipped = 0
            for source in files {
                if cancelled() { log("ABORT Interrupted."); return 130 }
                do {
                    let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                    let digest = try hash(source)
                    #if BOOMBOX_UNIFIED
                    let marker = ""
                    #else
                    let marker = "boombox-tools:file:" + digest
                    #endif
                    let input = try AudioMediaTools.probe(ffprobe, source)
                    if input.audio.isEmpty { item(source,"skipped","no_audio"); skipped += 1; (dryRun ? (preview ?? log) : log)("SKIP No audio in \(source.lastPathComponent)"); continue }
                    let plan = try AudioMediaTools.plan(input, extension: source.pathExtension)
                    #if BOOMBOX_UNIFIED
                    var request: [String: Any] = ["kind":"file","inputKey":digest]
                    #else
                    var request: [String: Any] = ["marker": marker]
                    #endif
                    if let playlist = playlist { request["playlist"] = playlist }
                    let snapshot = try MusicImport.object(bridge("inspect", request))
                    guard let path = snapshot["mediaFolder"] as? String, let tracks = snapshot["tracks"] as? [[String: Any]] else { throw MusicImportError("Cannot determine Music state.") }
                    let media = MusicImport.canonical(URL(fileURLWithPath: path))
                    guard (try media.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else { throw MusicImportError("Missing Music media directory.") }
                    guard tracks.count <= 1 else { throw MusicImportError("Multiple registrations for one file.") }
                    if let track = tracks.first {
                        _ = try MusicImport.verifyTrack(track, media: media)
                        if !dryRun, let playlist = playlist {
                            guard let id = track["id"] as? String, !id.isEmpty else { throw MusicImportError("Missing registered track ID.") }
                            _ = try bridge("playlist", ["id": id, "name": playlist, "marker": marker])
                        }
                        item(source,"existing","registered"); skipped += 1; (dryRun ? (preview ?? log) : log)("SKIP Already imported \(source.lastPathComponent)"); continue
                    }
                    if dryRun { item(source,"planned",plan.operation.rawValue); (preview ?? log)("IMPORT \(source.lastPathComponent): \(plan.operation.rawValue) -> \(registrationExtension(plan))"); continue }
                    log("START \(source.lastPathComponent) / \(plan.operation.rawValue)")
                    let sessions = try MusicImport.sessions(in: support, for: "import-file")
                    guard MusicImport.contains(support, sessions) else { throw MusicImportError("Workspace outside managed area.") }
                    let work = sessions.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    defer { try? fm.removeItem(at: work) }
                    let (ready, title, comment) = try prepare(source: source, work: work, plan: plan, marker: marker)
                    if cancelled() { log("ABORT Interrupted."); return 130 }
                    guard try hash(source) == digest else { throw MusicImportError("Source changed during processing.") }
                    let fileBridge: MusicRequest = { action, request in
                        var params = request
                        if action == "add" { params["title"] = title; params["comment"] = comment }
                        if action == "playlist" { params["marker"] = marker }
                        return try bridge(action, params)
                    }
                    let final = try MusicImport.register(ready: ready, media: media, group: "File Imports", marker: marker, playlist: playlist, bridge: fileBridge,
                        verify: { a, b in try AudioMediaTools.verifyStoredCopy(ffmpeg: ffmpeg, ffprobe: ffprobe, source: a, result: b) }, log: log)
                    item(source,"imported",plan.operation.rawValue); saved += 1; log("SAVED \(final.path)")
                } catch { item(source,"failed",error.localizedDescription); failed += 1; log("ERROR \(source.lastPathComponent): \(error.localizedDescription)") }
            }
            if cancelled() { log("ABORT Interrupted."); return 130 }
            log("SUMMARY Imported \(saved) / skipped \(skipped) / errors \(failed)")
            return failed == 0 ? 0 : 1
        }
        return dryRun ? try perform() : try MusicImport.withLock(support) {
            try MusicImport.withLock(support.appendingPathComponent("import-ytdlp"), perform)
        }
    }
}
