// Separate process so RUSAGE_CHILDREN only accounts for the two native-io calls.
// Darwin reports ru_maxrss in bytes. The input is a 96 MiB synthetic file.
import Foundation
import Darwin

func run(_ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    let result = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    var usage = rusage()
    guard process.terminationReason == .exit, process.terminationStatus == 0,
          getrusage(RUSAGE_CHILDREN, &usage) == 0 else { exit(1) }
    print("\(arguments[0]) maximum child RSS so far: \(usage.ru_maxrss) bytes")
    guard usage.ru_maxrss > 0 && usage.ru_maxrss < 64 * 1024 * 1024 else { exit(1) }
    return String(decoding: result, as: UTF8.self).trimmingCharacters(in: .newlines)
}

let token = try run(["copy-input", "large", "snapshot"])
guard !token.isEmpty else { exit(1) }
_ = try run(["check-input", "large", token])
