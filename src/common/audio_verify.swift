import Foundation

// Compare decoded samples in bounded memory. Exact comparison is used for
// stream copy and integer ALAC; floating-point ALAC permits one 24-bit LSB.
enum AudioVerifier {
    struct SampleCountMismatch: LocalizedError {
        var errorDescription: String? { "Sample counts differ." }
    }
    private final class Reader {
        let stream: ImportStream
        init(_ ffmpeg: URL, _ source: URL, timeout: TimeInterval) throws {
            stream = try ImportStream(ffmpeg, ["-nostdin", "-v", "error", "-xerror", "-i", source.path, "-map", "0:a:0", "-c:a", "pcm_f64le", "-f", "f64le", "-"], timeout: timeout)
        }
        func read() throws -> Data {
            var data = Data()
            while data.count < 65536 {
                guard let chunk = try stream.read(65536 - data.count), !chunk.isEmpty else { break }
                data.append(chunk)
            }
            guard data.count % 8 == 0 else { throw AudioConversionError("Incomplete PCM data.") }
            return data
        }
        func finish() throws { try stream.finish() }
    }
    static func verify(ffmpeg: URL, source: URL, result: URL, gain: Double = 1, quantized: Bool = false,
                       timeout: TimeInterval = 3600, requireSignal: Bool = false) throws {
        guard gain.isFinite, gain > 0, gain <= 1, quantized || gain == 1 else { throw AudioConversionError("Invalid verification gain.") }
        let a = try Reader(ffmpeg, source, timeout: timeout), b = try Reader(ffmpeg, result, timeout: timeout)
        var seen = false, hasSignal = false
        var problem: Error?
        let tolerance: Double = quantized ? 1.0 / 8388608.0 : 0
        while true {
            let x = try a.read(), y = try b.read()
            if x.count != y.count { problem = SampleCountMismatch(); continue }
            if x.isEmpty { break }
            seen = true
            let matches = x.withUnsafeBytes { xb in y.withUnsafeBytes { yb in
                for i in stride(from: 0, to: x.count, by: 8) {
                    let v = Double(bitPattern: UInt64(littleEndian: xb.loadUnaligned(fromByteOffset: i, as: UInt64.self)))
                    let w = Double(bitPattern: UInt64(littleEndian: yb.loadUnaligned(fromByteOffset: i, as: UInt64.self)))
                    if !v.isFinite || !w.isFinite || abs(v * gain - w) > tolerance { return false }
                    if w != 0 { hasSignal = true }
                }
                return true
            } }
            if !matches && problem == nil { problem = AudioConversionError("Audio waveforms differ.") }
        }
        try a.finish(); try b.finish()
        if let problem = problem { throw problem }
        guard seen else { throw AudioConversionError("Empty audio.") }
        // Sub-LSB captures can quantize entirely to zero and still pass the error bound.
        if requireSignal && !hasSignal { throw AudioConversionError("Recording is silent after 24-bit conversion.") }
    }
}
