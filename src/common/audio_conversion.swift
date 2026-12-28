import Foundation

struct AudioConversionError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

enum AudioConversion {
    static func needsPeakScan(format: String, bits: Int) throws -> Bool {
        if format.hasPrefix("flt") || format.hasPrefix("dbl") { return true }
        guard bits >= 0 && bits <= 24 else { throw AudioConversionError("Cannot verify that the source is at most 24 bit.") }
        if format == "u8" || format == "u8p" || format == "s16" || format == "s16p" { return false }
        guard (format == "s32" || format == "s32p" || format == "s64" || format == "s64p"), bits > 0 else {
            throw AudioConversionError("Cannot verify that the source is at most 24 bit.")
        }
        return false
    }

    static func peakGain(ffmpeg: URL, source: URL, timeout: TimeInterval = 3600,
                         measured: (Double) -> Void = { _ in }) throws -> Double {
        let stream = try ImportStream(ffmpeg, ["-nostdin", "-v", "error", "-xerror", "-i", source.path, "-map", "0:a:0", "-f", "f64le", "-c:a", "pcm_f64le", "-"], timeout: timeout)
        var low = 0.0, high = 0.0
        var seen = false, invalid = false
        var carry = Data()
        while let chunk = try stream.read(65536), !chunk.isEmpty {
            carry.append(chunk)
            let size = carry.count - carry.count % 8
            carry.withUnsafeBytes { bytes in
                for offset in stride(from: 0, to: size, by: 8) {
                    let raw = bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
                    let value = Double(bitPattern: UInt64(littleEndian: raw))
                    seen = true
                    if value.isFinite { low = min(low, value); high = max(high, value) }
                    else { invalid = true }
                }
            }
            carry = Data(carry.suffix(carry.count - size))
        }
        do { try stream.finish() }
        catch { throw AudioConversionError("Audio verification before ALAC conversion failed.  " + error.localizedDescription) }
        guard carry.isEmpty else { throw AudioConversionError("Audio verification before ALAC conversion failed.") }
        guard seen, !invalid else { throw AudioConversionError("Empty audio or non-finite samples.") }
        let peak = max(-low, high)
        measured(peak)
        if low >= -1 && high <= 1 - pow(2.0, -23) { return 1 }
        return pow(10.0, -0.1 / 20) / peak
    }

    static func alacOptions(gain: Double) throws -> [String] {
        guard gain.isFinite, gain > 0, gain <= 1 else { throw AudioConversionError("Invalid gain.") }
        var options = ["-sample_fmt", "s32p", "-bits_per_raw_sample", "24"]
        if gain < 1 { options += ["-af", "volume=\(gain):precision=double"] }
        return options
    }
}
