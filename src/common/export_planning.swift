import Foundation

struct Plan {
    let number: String
    let track: Track
    let source: URL?
    let filename: String
    let reason: String
    let protection: MediaProtection
    let recordingProtection: MediaProtection
    var needsReview = false
    var reasonCode = "audio.exportable"
}
// File import registers 5.1 ALAC with an MP4 suffix so Music will accept it.
// Restrict this exception to a single audio stream plus optional cover art.
func isSurroundALAC(_ url: URL) throws -> Bool {
    let fields = "format_tags=major_brand:stream=codec_type,codec_name,codec_tag_string,channels,channel_layout:stream_disposition=attached_pic"
    let data = try ImportProcesses.output(try executable("ffprobe"), [
        "-v", "quiet", "-protocol_whitelist", "file", "-format_whitelist", "mov",
        "-show_entries", fields, "-of", "json", "-i", url.path
    ], timeout: 15, cancelled: { cancellation.requested })
    guard let info = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let format = info["format"] as? [String: Any],
          let tags = format["tags"] as? [String: String], let brand = tags["major_brand"],
          brand == "M4A " || brand == "mp41" || brand == "mp42" || brand.hasPrefix("iso"),
          let streams = info["streams"] as? [[String: Any]] else { return false }
    let audio = streams.filter { $0["codec_type"] as? String == "audio" }
    guard audio.count == 1, let track = audio.first, track["codec_name"] as? String == "alac",
          track["codec_tag_string"] as? String == "alac", track["channels"] as? Int == 6,
          track["channel_layout"] as? String == "5.1" else { return false }
    return streams.allSatisfy { stream in
        if stream["codec_type"] as? String == "audio" { return true }
        return stream["codec_type"] as? String == "video"
            && (stream["disposition"] as? [String: Int])?["attached_pic"] == 1
            && ["mjpeg", "png", "bmp"].contains(stream["codec_name"] as? String ?? "")
    }
}

func makePlans(_ tracks: [Track], resolver: MediaProtectionResolver = MediaProtectionResolver()) throws -> [Plan] {
    let width = max(3, String(tracks.count).count)
    // 元の配列をフィルタ・ソートせずに番号を割り当てる。
    return try tracks.enumerated().map { index, track in
        Events.active?.progress("inspect",index,tracks.count,"tracks")
        let number = String(format: "%0*d", width, index + 1)
        var protection = try resolver.resolve(libraryProtected: track.protected, location: track.song ? track.location : nil)
        let recordingProtection = protection
        func skip(_ code: String, _ reason: String, review: Bool = false) -> Plan {
            Plan(number: number, track: track, source: nil,
                 filename: "", reason: reason, protection: protection,
                 recordingProtection: recordingProtection, needsReview: review, reasonCode: code)
        }
        if protection == .protected { return skip("audio.protected", "DRM protected") }
        if !track.song { return skip("audio.not_music", "Not a music track") }
        guard let location = track.location, location.isFileURL else {
            return skip("audio.not_local", "No local file")
        }
        let source = location.resolvingSymlinksInPath()
        let ext = source.pathExtension.lowercased()
        if protection == .protectedExtension { return skip("audio.protected_extension", "Protected m4p extension") }
        if protection == .unknown { return skip("audio.unknown_protection", MediaProtection.unknownReason, review: true) }
        let extensions: Set<String> = ["m4a", "mp3", "aac", "wav", "aif", "aiff", "aifc", "caf", "flac", "alac"]
        if !extensions.contains(ext) && ext != "mp4" { return skip("audio.unsupported", "Unsupported format \(ext)") }
        guard let attributes = try? fm.attributesOfItem(atPath: source.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              fm.isReadableFile(atPath: source.path) else {
            return skip("audio.missing", "Missing or unreadable source file", review: true)
        }
        var outputExtension = ext
        if ext == "mp4" {
            protection = try readAssetProtection(source)
            if protection == .protected { return skip("audio.protected", "DRM protected") }
            guard protection == .unflagged else { return skip("audio.unknown_protection", "Cannot determine MP4 protection", review: true) }
            do {
                guard try isSurroundALAC(source) else { return skip("audio.unsupported", "Unsupported MP4 (requires audio-only 5.1 ALAC)") }
            } catch {
                try cancellation.check()
                return skip("audio.probe_failed", "Cannot verify MP4 audio. \(error.localizedDescription)", review: true)
            }
            outputExtension = "m4a"
        }
        return Plan(number: number, track: track, source: source,
                    filename: "\(number) \(safeTitle(track.title)).\(outputExtension)", reason: "", protection: protection,
                    recordingProtection: recordingProtection)
    }
}
func executable(_ name: String) throws -> URL {
    for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
        let url = URL(fileURLWithPath: String(directory)).appendingPathComponent(name)
        if fm.isExecutableFile(atPath: url.path) { return url }
    }
    throw Failure(message: "Missing \(name). Install FFmpeg with Homebrew.")
}
func validateBounds(_ track: Track) throws {
    guard track.startTime.isFinite, track.stopTime.isFinite, track.totalTime.isFinite,
          track.startTime >= 0, track.stopTime >= 0, track.totalTime >= 0,
          track.totalTime == 0 || track.startTime < track.totalTime,
          track.stopTime == 0 || track.stopTime > track.startTime else {
        throw Failure(message: "Invalid start or end time for \(track.title)")
    }
}
