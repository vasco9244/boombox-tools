import Foundation

@main struct AudioConversionTests {
    static func main() throws {
        let ffmpeg = URL(fileURLWithPath: CommandLine.arguments[1])
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        func check(_ value: Bool, _ label: String) throws {
            guard value else { throw AudioConversionError(label) }
            print("PASS \(label)")
        }
        func reject(_ label: String, _ body: () throws -> Void) throws {
            do { try body() } catch is AudioConversionError { print("PASS \(label)"); return }
            throw AudioConversionError("拒否されなかった: \(label)")
        }
        func run(_ args: [String]) throws {
            let p = Process(); p.executableURL = ffmpeg; p.arguments = ["-nostdin", "-v", "error"] + args
            try p.run(); p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw AudioConversionError("FFmpeg failed") }
        }
        func fixture(_ name: String, _ expression: String) throws -> URL {
            let path = root.appendingPathComponent(name + ".wav")
            try run(["-f", "lavfi", "-i", "aevalsrc=\(expression):d=0.1", "-c:a", "pcm_f32le", path.path])
            return path
        }
        let integer = try AudioConversion.needsPeakScan(format: "s32", bits: 24)
        try check(!integer, "24bit integer")
        try reject("32bit integer") { _ = try AudioConversion.needsPeakScan(format: "s32", bits: 32) }
        try reject("unknown precision") { _ = try AudioConversion.needsPeakScan(format: "s32", bits: 0) }
        let safe = try fixture("safe", "-1")
        try check(try AudioConversion.peakGain(ffmpeg: ffmpeg, source: safe) == 1, "negative full scale")
        let positive = try fixture("positive", "1")
        let gain = try AudioConversion.peakGain(ffmpeg: ffmpeg, source: positive)
        try check(abs(gain - pow(10.0, -0.1 / 20)) < 1e-12, "positive full scale")
        let stereo = try fixture("stereo", "0.4|-1.25")
        let stereoGain = try AudioConversion.peakGain(ffmpeg: ffmpeg, source: stereo)
        try check(abs(stereoGain - pow(10.0, -0.1 / 20) / 1.25) < 1e-12, "shared stereo gain")
        let out = root.appendingPathComponent("converted.m4a")
        try run(["-i", stereo.path, "-c:a", "alac"] + AudioConversion.alacOptions(gain: stereoGain) + [out.path])
        try check(try AudioConversion.peakGain(ffmpeg: ffmpeg, source: out) == 1, "ALAC output within range")
        let nan = try fixture("nan", "nan")
        try reject("nonfinite") { _ = try AudioConversion.peakGain(ffmpeg: ffmpeg, source: nan) }
        let bad = root.appendingPathComponent("bad.wav"); try Data("bad".utf8).write(to: bad)
        try reject("decode error") { _ = try AudioConversion.peakGain(ffmpeg: ffmpeg, source: bad) }
    }
}
