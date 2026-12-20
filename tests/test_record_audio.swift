// Independent oracle for the short, interleaved stereo fixtures. No product code.
import Foundation

func samples(_ path: String) throws -> [Double] {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    precondition(data.count % 16 == 0 && !data.isEmpty)
    return data.withUnsafeBytes { bytes in
        stride(from: 0, to: bytes.count, by: 8).map { bytes.loadUnaligned(fromByteOffset: $0, as: Double.self) }
    }
}

let source = try samples("in.pcm"), result = try samples("out.pcm")
let label = CommandLine.arguments[1]
let frames = Int(CommandLine.arguments[2])!
let peak = source.map { abs($0) }.max()!
let scale = 8388608.0
let gain = CommandLine.arguments[3] == "reduce" ? pow(10.0, -0.1 / 20) / peak : 1
guard source.count == frames * 2, result.count == source.count else {
    fatalError("Frame count: \(label)")
}
var maximum = 0.0
for (sample, output) in zip(source, result) {
    let error = abs(sample * gain - output) * scale
    guard error <= 1, output >= -1, output <= 1 - 1 / scale else {
        fatalError("\(label): \(sample) x \(gain) -> \(output), error \(error) LSB")
    }
    maximum = max(maximum, error)
}
let saturated = result.filter { $0 == -1 || $0 == 1 - 1 / scale }.count
if gain < 1 { precondition(saturated == 0) }
print("PASS \(label): frames=\(frames) peak=\(peak) gain=\(gain) maxErrorLSB=\(maximum) saturated=\(saturated)")
