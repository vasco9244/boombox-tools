import Foundation

struct AudioStream {
    let index: Int
    let codec: String
    let sampleFormat: String
    let bits: Int
    let sampleRate: Int
    let channels: Int
    let layout: String?
    let encrypted: Bool
}

struct AudioMedia {
    let formats: Set<String>
    let audio: [AudioStream]
    let hasVideo: Bool // Attached pictures are not moving video.

    func singleAudio() throws -> AudioStream {
        guard audio.count == 1, let stream = audio.first else {
            throw AudioConversionError("Expected one audio stream.")
        }
        guard !stream.encrypted, stream.sampleRate > 0, stream.channels > 0, !stream.codec.isEmpty else {
            throw AudioConversionError("Cannot verify the audio format.")
        }
        return stream
    }
}

enum AudioOperation: String { case copy, remux, alac }

struct AudioPlan {
    let operation: AudioOperation
    let outputExtension: String
    let codec: String
    let stream: AudioStream
    let outputBits: Int? // ALAC encoding only.
    let needsPeakScan: Bool

    // Audio options only. The caller must map artwork and metadata separately.
    func audioOptions(gain: Double = 1) throws -> [String] {
        let map = ["-map", "0:\(stream.index)"]
        switch operation {
        case .copy:
            throw AudioConversionError("Do not run FFmpeg on an unchanged file.")
        case .remux:
            guard gain == 1 else { throw AudioConversionError("Cannot apply gain during remux.") }
            return map + ["-c:a", "copy"]
        case .alac:
            if outputBits == 16 {
                guard gain == 1 else { throw AudioConversionError("Cannot apply gain to integer audio.") }
                return map + ["-c:a", "alac", "-sample_fmt", "s16p", "-bits_per_raw_sample", "16"]
            }
            return map + ["-c:a", "alac"] + (try AudioConversion.alacOptions(gain: gain))
        }
    }
}

enum AudioMediaTools {
    static func output(_ executable: URL, _ arguments: [String]) throws -> Data {
        try ImportProcesses.output(executable, arguments)
    }

    static func probe(_ executable: URL, _ source: URL) throws -> AudioMedia {
        let data = try output(executable, ["-v", "error", "-show_streams", "-show_format", "-of", "json", source.path])
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streams = object["streams"] as? [[String: Any]],
              let format = object["format"] as? [String: Any],
              let name = format["format_name"] as? String else {
            throw AudioConversionError("Incomplete media analysis.")
        }
        func integer(_ value: Any?) -> Int {
            if let n = value as? Int { return n }
            if let s = value as? String, let n = Int(s) { return n }
            return 0
        }
        let audio = try streams.filter { $0["codec_type"] as? String == "audio" }.map { s -> AudioStream in
            guard let index = s["index"] as? Int, index >= 0 else { throw AudioConversionError("Unknown audio stream index.") }
            let raw = integer(s["bits_per_raw_sample"])
            let tag = (s["codec_tag_string"] as? String ?? "").lowercased()
            let layout = s["channel_layout"] as? String
            return AudioStream(index: index, codec: s["codec_name"] as? String ?? "", sampleFormat: s["sample_fmt"] as? String ?? "",
                bits: raw > 0 ? raw : integer(s["bits_per_sample"]), sampleRate: integer(s["sample_rate"]), channels: integer(s["channels"]),
                layout: layout == "unknown" || layout == "" ? nil : layout, encrypted: ["enca", "drms"].contains(tag))
        }
        let video = streams.contains { s in
            s["codec_type"] as? String == "video" && integer((s["disposition"] as? [String: Any])?["attached_pic"]) != 1
        }
        return AudioMedia(formats: Set(name.split(separator: ",").map(String.init)), audio: audio, hasVideo: video)
    }

    static func plan(_ media: AudioMedia, extension ext: String) throws -> AudioPlan {
        let s = try media.singleAudio(), ext = ext.lowercased()
        func make(_ op: AudioOperation, _ suffix: String, _ codec: String, bits: Int? = nil, scan: Bool = false) -> AudioPlan {
            AudioPlan(operation: op, outputExtension: suffix, codec: codec, stream: s, outputBits: bits, needsPeakScan: scan)
        }
        // All AAC/ALAC inputs are normalized into M4A, even if already M4A.
        if ["aac", "alac"].contains(s.codec) { return make(.remux, "m4a", s.codec) }
        if s.codec == "mp3" {
            return make(!media.hasVideo && media.formats.contains("mp3") && ext == "mp3" ? .copy : .remux, "mp3", s.codec)
        }
        if !media.hasVideo {
            if media.formats.contains("wav"), ext == "wav", ["pcm_s16le", "pcm_s24le"].contains(s.codec) { return make(.copy, "wav", s.codec) }
            if media.formats.contains("aiff"), ["aif", "aiff"].contains(ext), ["pcm_s16be", "pcm_s24be"].contains(s.codec) { return make(.copy, ext, s.codec) }
        }
        let scan = try AudioConversion.needsPeakScan(format: s.sampleFormat, bits: s.bits)
        let smallInteger = !scan && ((s.bits > 0 && s.bits <= 16) || ["u8", "u8p", "s16", "s16p"].contains(s.sampleFormat))
        return make(.alac, "m4a", "alac", bits: smallInteger ? 16 : 24, scan: scan)
    }

    static func verifyAttributes(_ plan: AudioPlan, output: AudioMedia) throws {
        let s = try output.singleAudio(), original = plan.stream
        guard !output.hasVideo, s.codec == plan.codec, s.sampleRate == original.sampleRate, s.channels == original.channels else {
            throw AudioConversionError("Output audio properties differ.")
        }
        if let layout = original.layout, s.layout != layout { throw AudioConversionError("Channel layouts differ.") }
        if original.channels > 2 && original.layout == nil { throw AudioConversionError("Cannot verify multichannel layout.") }
        if let bits = plan.outputBits, s.bits != bits { throw AudioConversionError("ALAC bit depth differs.") }
        if plan.outputExtension == "m4a", !output.formats.contains("m4a") { throw AudioConversionError("Expected an M4A container.") }
        if plan.outputExtension == "mp3", !output.formats.contains("mp3") { throw AudioConversionError("Expected an MP3 container.") }
    }

    // A PCM byte sequence alone cannot detect a changed playback rate or channel layout.
    static func verifyStoredCopy(ffmpeg: URL, ffprobe: URL, source: URL, result: URL) throws {
        let a = try probe(ffprobe, source).singleAudio()
        let b = try probe(ffprobe, result).singleAudio()
        guard a.codec == b.codec, a.sampleRate == b.sampleRate, a.channels == b.channels,
              a.layout == b.layout, a.bits == b.bits, a.sampleFormat == b.sampleFormat else {
            throw AudioConversionError("Audio properties of the import copy differ.")
        }
        try verifyExactPCM(ffmpeg, source: source, result: result)
    }

    // Decode all samples, including any priming/padding that the container declares.
    // Hashing f64le avoids hiding differences behind integer clipping or quantization.
    static func pcmHash(_ ffmpeg: URL, _ source: URL) throws -> Data {
        try output(ffmpeg, ["-nostdin", "-v", "error", "-xerror", "-i", source.path, "-map", "0:a:0", "-c:a", "pcm_f64le", "-f", "hash", "-hash", "sha256", "-"])
    }

    // For unmodified samples (copy, remux, and integer-to-ALAC), require exact decoded PCM equality.
    static func verifyExactPCM(_ ffmpeg: URL, source: URL, result: URL) throws {
        let before = try pcmHash(ffmpeg, source), after = try pcmHash(ffmpeg, result)
        guard !before.isEmpty, before == after else { throw AudioConversionError("Decoded audio differs.") }
    }
}
