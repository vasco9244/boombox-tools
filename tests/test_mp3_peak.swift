// Independent check of short, stereo Float32 fixtures. No product measurement code.
import Foundation

func check(_ ok: Bool, _ message: String) {
    if !ok {
        FileHandle.standardError.write(Data("FAIL \(message)\n".utf8))
        exit(1)
    }
}

struct Levels {
    var over = [0, 0]
    var peak = 0.0
    var power = [0.0, 0.0]

    init(_ name: String, frames: Int) throws {
        let pcm = try Data(contentsOf: URL(fileURLWithPath: name))
        check(pcm.count == frames * 8, "\(name): expected \(frames) stereo frames, got \(pcm.count) bytes")
        pcm.withUnsafeBytes { bytes in
            for i in 0..<(2 * frames) {
                let x = Double(bytes.loadUnaligned(fromByteOffset: i * 4, as: Float.self))
                check(x.isFinite, "non-finite sample")
                if abs(x) > 1 { over[i % 2] += 1 }
                peak = max(peak, abs(x))
                power[i % 2] += x * x
            }
        }
        check(power.allSatisfy { $0 > 0 }, "\(name): silent channel")
        print("\(name) frames=\(frames) peak=\(20 * log10(peak)) dBFS over(L,R)=\(over)")
    }
}

let label = CommandLine.arguments[1]
let frames = Int(CommandLine.arguments[2])!
let source = try Levels("\(label).source", frames: Int(CommandLine.arguments[3])!)
let before = try Levels("\(label).v0", frames: frames)
let after = try Levels("\(label).result", frames: frames)
check(source.peak <= 1, "\(label): invalid source")
check(after.peak <= 1, "\(label): unsafe decoded MP3")
let name = CommandLine.arguments[4]
let log = try String(contentsOfFile: "first.log", encoding: .utf8)
let reports = log.split(separator: "\n").filter { $0.hasPrefix("INFO ./\(name) ") }
check(reports.first?.contains("over \(before.over.reduce(0, +))/\(frames * 2) ") == true, "\(name): initial count")
check(reports.last?.contains("over 0/\(frames * 2) ") == true, "\(name): final count")
switch label {
case "white":
    check(before.over.allSatisfy { $0 > 0 }, "expected V0 overshoot on both channels")
case "right":
    check(before.over[0] == 0 && before.over[1] > 0, "expected V0 overshoot on right only")
    // Compare mean-square ratios at the same sample rate. Allow small lossy coding differences.
    let gain = (0...1).map { 10 * log10(after.power[$0] / before.power[$0]) }
    print("RMS change (L,R) \(gain) dB")
    check(gain.max()! < 0 && abs(gain[0] - gain[1]) < 0.2, "inconsistent stereo attenuation")
case "safe":
    check(before.peak <= 1 && reports.count == 1, "expected a single safe V0 encode")
default:
    exit(1)
}
