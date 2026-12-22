import Foundation
import Darwin

// Launch exactly one packaged entry. The probe waits for our acknowledgement,
// not for a timeout or the end of the command. Read stderr on another queue.
let args = CommandLine.arguments
let process = Process(), stream = Pipe(), log = Pipe()
let target = args[1]
process.executableURL = URL(fileURLWithPath:args[2])
process.arguments = Array(args.dropFirst(3))
process.standardInput = FileHandle.nullDevice
process.standardOutput = stream
process.standardError = log
let group = DispatchGroup()
group.enter()
DispatchQueue.global().async {
    defer { group.leave() }
    let bytes = log.fileHandleForReading.readDataToEndOfFile()
    try! bytes.write(to:URL(fileURLWithPath:target+".stderr"))
}
try process.run()
var all = Data(), partial = Data()
var started = false, sent = false
while true {
    let chunk = stream.fileHandleForReading.availableData
    if chunk.isEmpty { break }
    all.append(chunk)
    for byte in chunk {
        if byte != 10 { partial.append(byte); continue }
        let row = try JSONSerialization.jsonObject(with:partial) as! [String:Any]
        partial.removeAll(keepingCapacity:true)
        if row["type"] as? String == "started" { started = true }
        if started, !sent, let fields = row["data"] as? [String:Any],
           fields["stage"] as? String == "inspect", let gate = ProcessInfo.processInfo.environment["TEST_GATE"] {
            if ProcessInfo.processInfo.environment["TEST_SIGNAL"] == nil {
                for _ in 0..<1000 where !FileManager.default.fileExists(atPath:gate+".started") { usleep(10000) }
                guard FileManager.default.fileExists(atPath:gate+".started") else { exit(91) }
            }
            if let value = ProcessInfo.processInfo.environment["TEST_SIGNAL"], let number = Int32(value) {
                kill(process.processIdentifier,number)
            }
            try Data("received".utf8).write(to:URL(fileURLWithPath:gate),options:.withoutOverwriting)
            sent = true
        }
    }
}
process.waitUntilExit()
group.wait()
guard partial.isEmpty, started, process.terminationReason == .exit else { exit(90) }
try all.write(to:URL(fileURLWithPath:target+".jsonl"))
try String(process.terminationStatus).write(toFile:target+".rc",atomically:true,encoding:.utf8)
