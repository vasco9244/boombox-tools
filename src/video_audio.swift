import Foundation

// yt-dlp only fetches the original audio and thumbnail. Swift + FFmpeg perform all postprocessing.
struct VideoAudio {
    let ffmpeg: URL
    let ffprobe: URL
    let log: (String) -> Void

    func prepare(source: URL, thumbnail: VideoArtwork?, work: URL, tags: [String: String], best: Bool, expectedCodec: String? = nil) throws -> URL {
        let media = try AudioMediaTools.probe(ffprobe, source), stream = try media.singleAudio()
        guard !media.hasVideo else { throw AudioConversionError("Download contains more than audio.") }
        if let expectedCodec {
            let codec = expectedCodec.lowercased().components(separatedBy: ".")[0]
            let family = ["mp4a": "aac", "ec-3": "eac3", "ac-3": "ac3", "mp4a.69": "mp3", "mp4a.6b": "mp3"][expectedCodec.lowercased()] ?? (codec == "mp4a" ? "aac" : codec)
            guard stream.codec == family else { throw AudioConversionError("Downloaded codec differs from selection.") }
        }
        var plan = try AudioMediaTools.plan(media, extension: source.pathExtension)
        if !best && stream.codec != "aac" { throw AudioConversionError("Downloaded audio differs from selected AAC.") }
        // Preserve the existing video importer's 24-bit ALAC policy.
        if !["aac", "alac", "mp3"].contains(stream.codec) {
            let scan = try AudioConversion.needsPeakScan(format: stream.sampleFormat, bits: stream.bits)
            plan = AudioPlan(operation: .alac, outputExtension: "m4a", codec: "alac", stream: stream, outputBits: 24, needsPeakScan: scan)
        }
        let gain = plan.needsPeakScan ? try AudioConversion.peakGain(ffmpeg: ffmpeg, source: source) : 1
        if gain < 1 { log("INFO Preventing clipping with \(-20 * log10(gain)) dB attenuation.") }
        let output = work.appendingPathComponent("ready").appendingPathExtension(plan.outputExtension)
        var args = ["-nostdin", "-v", "error", "-xerror", "-n", "-i", source.path]
        if let thumbnail = thumbnail {
            let picture = work.appendingPathComponent("square-cover.jpg")
            _ = try AudioMediaTools.output(ffmpeg, [
                "-nostdin", "-v", "error", "-xerror", "-n", "-i", thumbnail.file.path,
                "-frames:v", "1", "-vf", thumbnail.squareFilter,
                "-c:v", "mjpeg", "-q:v", "2", "-update", "1", picture.path
            ])
            args += ["-i", picture.path]
        }
        args += plan.operation == .copy ? ["-map", "0:\(stream.index)", "-c:a", "copy"] : try plan.audioOptions(gain: gain)
        if thumbnail != nil { args += ["-map", "1:v:0", "-c:v", "copy", "-disposition:v", "attached_pic"] }
        args += ["-map_metadata", "-1", "-map_chapters", "-1"]
        for (key, value) in tags.sorted(by: { $0.key < $1.key }) where !value.isEmpty { args += ["-metadata", "\(key)=\(value)"] }
        if plan.outputExtension == "mp3" { args += ["-id3v2_version", "4", "-write_id3v1", "0"] }
        func writeAndVerify(_ options: [String]) throws {
            _ = try AudioMediaTools.output(ffmpeg, args + options + [output.path])
            try AudioMediaTools.verifyAttributes(plan, output: AudioMediaTools.probe(ffprobe, output))
            try AudioVerifier.verify(ffmpeg: ffmpeg, source: source, result: output, gain: gain, quantized: plan.needsPeakScan)
        }
        do {
            try writeAndVerify([])
        } catch is AudioVerifier.SampleCountMismatch where stream.codec == "aac" && plan.operation == .remux {
            // A fragmented MP4 can decode its entire last AAC frame even when
            // the packet duration is shorter. A regular M4A can trim that frame.
            log("INFO Correcting AAC tail duration and verifying again.")
            try FileManager.default.removeItem(at: output)
            let duration = #"setts=duration=if(lt(NEXT_PTS\,PTS)\,max(DURATION\,PTS-PREV_INPTS)\,DURATION)"#
            try writeAndVerify(["-bsf:a", duration, "-movie_timescale", String(stream.sampleRate)])
        }
        let helper = FileImporter(ffmpeg: ffmpeg, ffprobe: ffprobe, shasum: URL(fileURLWithPath: "/usr/bin/shasum"), bridge: { _, _ in throw MusicImportError("unexpected Music access") }, log: log)
        let actual = try helper.metadata(output)
        for (key, value) in tags where !value.isEmpty {
            guard actual.tags[key] == value else { throw MusicImportError("Cannot verify video tags.  " + key) }
        }
        guard actual.pictures.count == (thumbnail == nil ? 0 : 1) else { throw MusicImportError("Cannot verify artwork.") }
        return output
    }
}
