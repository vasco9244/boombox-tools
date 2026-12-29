import Darwin
import Foundation

// Test-only PTY. Never approve a production CLI.
let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 3, ProcessInfo.processInfo.environment["BOOMBOX_FIXTURE"] != nil else { exit(2) }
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
var received = Data(), sent = false
var buffer = [UInt8](repeating:0,count:16384)
while true {
    let n = Darwin.read(master,&buffer,buffer.count)
    if n < 0 && errno == EINTR { continue }
    if n <= 0 { break }
    let b = Data(buffer.prefix(n))
    FileHandle.standardOutput.write(b)
    received.append(b)
    let text = String(decoding:received,as:UTF8.self)
    if !sent && (text.contains("exact volume name") || text.contains("Type yes to continue")) {
        try masterHandle.write(contentsOf:Data((args[0]+"\n").utf8))
        sent = true
    }
}
client.waitUntilExit()
exit(client.terminationStatus)
