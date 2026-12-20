import Foundation

@main struct AudioMediaTests {
    static func main() throws {
        let ffmpeg = URL(fileURLWithPath: CommandLine.arguments[1])
        let ffprobe = URL(fileURLWithPath: CommandLine.arguments[2])
        let root = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
        func check(_ condition: Bool, _ name: String) throws {
            guard condition else { throw AudioConversionError(name) }
            print("PASS \(name)")
        }
        func reject(_ name: String, _ body: () throws -> Void) throws {
            do { try body() } catch is AudioConversionError { print("PASS \(name)"); return }
            throw AudioConversionError("拒否されなかった: \(name)")
        }
        func run(_ args: [String]) throws {
            _ = try AudioMediaTools.output(ffmpeg, ["-nostdin", "-v", "error", "-n"] + args)
        }
        func fixture(_ name: String, _ options: [String]) throws -> URL {
            let url = root.appendingPathComponent(name)
            try run(["-f", "lavfi", "-i", "sine=frequency=997:sample_rate=48000:duration=0.2"] + options + [url.path])
            return url
        }
        func plan(_ url: URL) throws -> AudioPlan {
            try AudioMediaTools.plan(AudioMediaTools.probe(ffprobe, url), extension: url.pathExtension)
        }
        func convert(_ source: URL, _ plan: AudioPlan, _ name: String) throws -> URL {
            let dest = root.appendingPathComponent(name)
            let gain = plan.needsPeakScan ? try AudioConversion.peakGain(ffmpeg: ffmpeg, source: source) : 1
            try run(["-i", source.path] + plan.audioOptions(gain: gain) + [dest.path])
            try AudioMediaTools.verifyAttributes(plan, output: AudioMediaTools.probe(ffprobe, dest))
            if !plan.needsPeakScan { try AudioMediaTools.verifyExactPCM(ffmpeg, source: source, result: dest) }
            return dest
        }
        let aac = try fixture("audio.m4a", ["-c:a", "aac"]), aacPlan = try plan(aac)
        try check(aacPlan.operation == .remux && aacPlan.codec == "aac", "M4A AAC always remux")
        _ = try convert(aac, aacPlan, "remux.m4a")
        print("PASS M4A AAC remux PCM equality")
        let alac = try fixture("alac.m4a", ["-c:a", "alac"]), alacPlan = try plan(alac)
        try check(alacPlan.operation == .remux, "M4A ALAC always remux")
        _ = try convert(alac, alacPlan, "alac-remux.m4a")
        print("PASS M4A ALAC remux PCM equality")
        let mp3 = try fixture("audio.mp3", ["-c:a", "libmp3lame"])
        try check(try plan(mp3).operation == .copy, "MP3 copy")
        let wav = try fixture("audio.wav", ["-c:a", "pcm_s24le"])
        try check(try plan(wav).operation == .copy, "24-bit WAV copy")
        let aiff = try fixture("audio.aiff", ["-c:a", "pcm_s16be"])
        try check(try plan(aiff).operation == .copy, "AIFF copy")
        let flac = try fixture("audio.flac", ["-c:a", "flac", "-sample_fmt", "s16"]), flacPlan = try plan(flac)
        try check(flacPlan.operation == .alac && flacPlan.outputBits == 16, "16-bit FLAC plan")
        _ = try convert(flac, flacPlan, "flac-alac.m4a")
        print("PASS FLAC PCM equality")
        let high = try fixture("high.flac", ["-c:a", "flac", "-sample_fmt", "s32", "-bits_per_raw_sample", "24"]), highPlan = try plan(high)
        try check(highPlan.outputBits == 24, "24-bit FLAC plan")
        _ = try convert(high, highPlan, "high-alac.m4a")
        print("PASS 24-bit FLAC PCM equality")
        let ac3 = try fixture("audio.ac3", ["-c:a", "ac3"]), ac3Plan = try plan(ac3)
        try check(ac3Plan.operation == .alac && ac3Plan.needsPeakScan, "AC3 plan")
        _ = try convert(ac3, ac3Plan, "ac3-alac.m4a")
        print("PASS AC3 output attributes")
        let opus = try fixture("audio.ogg", ["-c:a", "libopus"]), opusPlan = try plan(opus)
        try check(opusPlan.operation == .alac && opusPlan.needsPeakScan, "Opus plan")
        let video = root.appendingPathComponent("video.mp4")
        try run(["-f", "lavfi", "-i", "color=s=32x32:d=0.2", "-f", "lavfi", "-i", "sine=duration=0.2", "-c:v", "mpeg4", "-c:a", "aac", video.path])
        let videoPlan = try plan(video)
        try check(videoPlan.operation == .remux && videoPlan.stream.index == 1, "MP4 audio mapping")
        _ = try convert(video, videoPlan, "video-audio.m4a")
        print("PASS MP4 audio PCM equality")
        let multi = root.appendingPathComponent("multi.mkv")
        try run(["-i", wav.path, "-i", wav.path, "-map", "0:a", "-map", "1:a", "-c:a", "copy", multi.path])
        try reject("multiple audio streams") { _ = try plan(multi) }
        let tooDeep = try fixture("32bit.wav", ["-c:a", "pcm_s32le"])
        try reject("32-bit integer precision") { _ = try plan(tooDeep) }
        let rerated = root.appendingPathComponent("wrong-rate.wav")
        try run(["-i", wav.path, "-af", "asetrate=32000", "-c:a", "pcm_s24le", rerated.path])
        try AudioMediaTools.verifyExactPCM(ffmpeg, source: wav, result: rerated)
        try reject("same samples but changed playback rate") {
            try AudioMediaTools.verifyStoredCopy(ffmpeg: ffmpeg, ffprobe: ffprobe, source: wav, result: rerated)
        }
        try reject("changed PCM") { try AudioMediaTools.verifyExactPCM(ffmpeg, source: wav, result: aac) }
        try reject("wrong codec") { try AudioMediaTools.verifyAttributes(aacPlan, output: AudioMediaTools.probe(ffprobe, mp3)) }
    }
}
