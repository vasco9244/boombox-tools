import Foundation
import Darwin

// Run only our own child. Synchronize on a live control point, never on a timer
// relative to launch. In the traversal test the earlier skipped/matched events
// must have been sent before the recording loop reaches its first VERIFIED.
let args = CommandLine.arguments
let prefix = args[1], point = args[2], number = Int32(args[3])!
let task = Process(), output = Pipe(), diagnostics = Pipe()
task.executableURL = URL(fileURLWithPath:args[4])
task.arguments = Array(args.dropFirst(5))
task.standardInput = FileHandle.nullDevice
task.standardOutput = output
task.standardError = diagnostics
let events = point == "details"
let watched = (events ? output : diagnostics).fileHandleForReading
let other = (events ? diagnostics : output).fileHandleForReading
try task.run()
let group = DispatchGroup()
group.enter()
DispatchQueue.global().async {
    defer { group.leave() }
    let bytes = other.readDataToEndOfFile()
    try! bytes.write(to:URL(fileURLWithPath:prefix + (events ? ".stderr":".jsonl")))
}
var data = Data(), line = Data(), count = 0, sent = false
while true {
    let bytes = watched.availableData
    if bytes.isEmpty { break }
    data.append(bytes)
    if sent { continue }
    for byte in bytes {
        if byte != 10 { line.append(byte); continue }
        let text = String(decoding:line,as:UTF8.self)
        line.removeAll(keepingCapacity:true)
        if events {
            if !text.contains("\"type\":\"item_finished\"") { continue }
            count += 1
            if count != 1000 { continue }
        } else if !text.contains(point) { continue }
        guard task.isRunning, kill(task.processIdentifier,number) == 0 else { exit(92) }
        sent = true
        break
    }
}
task.waitUntilExit()
group.wait()
try data.write(to:URL(fileURLWithPath:prefix + (events ? ".jsonl":".stderr")))
try String(task.terminationStatus).write(toFile:prefix+".rc",atomically:true,encoding:.utf8)
guard sent, task.terminationReason == .exit else { exit(93) }
