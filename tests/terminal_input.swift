// Give only the child's stdin a terminal. The Bash harness checks the image
// identity before sending one line on stdin, and captures stdout/stderr itself.
import Darwin
import Foundation

var master: Int32 = -1
var slave: Int32 = -1
guard CommandLine.arguments.count >= 2, openpty(&master, &slave, nil, nil, nil) == 0 else { exit(2) }
_ = fcntl(master, F_SETFD, FD_CLOEXEC)
let terminal = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
let command = Process()
command.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
command.arguments = Array(CommandLine.arguments.dropFirst(2))
command.standardInput = terminal
try command.run()
try terminal.close()
let input = FileHandle(fileDescriptor: master, closeOnDealloc: true)
DispatchQueue.global().async {
    if let reply = readLine() { try? input.write(contentsOf: Data((reply + "\n").utf8)) }
}
command.waitUntilExit()
exit(command.terminationReason == .exit ? command.terminationStatus : 128 + command.terminationStatus)
