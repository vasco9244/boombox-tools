import Darwin
import Foundation

// Test-only PTY. Never approve a production CLI.
let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 3, ProcessInfo.processInfo.environment["BOOMBOX_FIXTURE"] != nil else { exit(2) }
let probe = Process()
probe.executableURL = URL(fileURLWithPath:args[1])
probe.arguments = ["--capabilities"]
let pipe = Pipe()
probe.standardOutput = pipe
try probe.run()
let reply = pipe.fileHandleForReading.readDataToEndOfFile()
probe.waitUntilExit()
guard probe.terminationStatus == 0,
      let metadata = try JSONSerialization.jsonObject(with:reply) as? [String:Any],
      metadata["fixtures"] as? Bool == true else { exit(2) }
var master:Int32 = -1, slave:Int32 = -1
guard openpty(&master,&slave,nil,nil,nil) == 0 else { exit(2) }
_ = fcntl(master,F_SETFD,FD_CLOEXEC)
let endpoint = FileHandle(fileDescriptor:slave,closeOnDealloc:true)
let client = Process()
client.executableURL = URL(fileURLWithPath:args[1])
client.arguments = Array(args.dropFirst(2))
client.standardInput = endpoint; client.standardOutput = endpoint; client.standardError = endpoint
try client.run()
try endpoint.close()
alarm(90)
let masterHandle = FileHandle(fileDescriptor:master,closeOnDealloc:true)
var received = Data(), sent = false, repliedToRecording = false
var buffer = [UInt8](repeating:0,count:16384)
while true {
    let n = Darwin.read(master,&buffer,buffer.count)
    if n < 0 && errno == EINTR { continue }
    if n <= 0 { break }
    let b = Data(buffer.prefix(n))
    FileHandle.standardOutput.write(b)
    received.append(b)
    let text = String(decoding:received,as:UTF8.self)
    if text.contains("Enter output folder, use for the candidate, or cancel:") {
        try masterHandle.write(contentsOf:Data("use\n".utf8))
        received.removeAll()
        continue
    }
    if !sent && (text.contains("Type add to keep") || text.contains("exact volume name") || text.contains("Type yes to continue")) {
        if args[0] == "RECORD-ONLY" {
            if !repliedToRecording && text.contains("Type yes to continue") {
                try masterHandle.write(contentsOf:Data("yes\n".utf8))
                repliedToRecording = true
                received.removeAll()
            } else if repliedToRecording && text.contains("exact volume name") {
                try masterHandle.write(contentsOf:Data([4]))
                sent = true
            } else { exit(2) }
            continue
        }
        // Allow the disk image test to check the staged bytes and swap
        // its own image while this process is waiting for confirmation.
        if let gate = ProcessInfo.processInfo.environment["BB_TEST_GATE"] {
            guard text.contains("exact volume name") else { exit(2) }
            try Data().write(to:URL(fileURLWithPath:gate+".ready"),options:.withoutOverwriting)
            while !FileManager.default.fileExists(atPath:gate+".continue") { usleep(20000) }
        }
        if let path = ProcessInfo.processInfo.environment["BB_TEST_NEW_REFERENCE"] {
            // Simulate a Music reference appearing while the operator is reading the plan.
            let db = URL(fileURLWithPath:ProcessInfo.processInfo.environment["BOOMBOX_FIXTURE"]!).appendingPathComponent("registered.json")
            var rows = try JSONSerialization.jsonObject(with:Data(contentsOf:db)) as! [[String:Any]]
            rows.append(["location":path,"id":"unselected"])
            try JSONSerialization.data(withJSONObject:rows).write(to:db,options:.atomic)
        }
        let input = args[0] == "EOF-TEST" ? Data([4]) : Data((args[0]+"\n").utf8)
        try masterHandle.write(contentsOf:input)
        sent = true
    }
}
client.waitUntilExit()
exit(client.terminationStatus)
