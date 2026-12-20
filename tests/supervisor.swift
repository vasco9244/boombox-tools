import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Only the signal handler writes this scalar; no allocation or locks in the handler.
private var interrupted: sig_atomic_t = 0
private func stop(_ sig: Int32) { interrupted = sig }
private func fail(_ label: String, _ code: Int32 = errno) -> Int32 {
    FileHandle.standardError.write(Data(("ERROR \(label): \(String(cString: strerror(code)))\n").utf8))
    return interrupted == 0 ? 1 : 128 + interrupted
}
private func note(_ message: String) { FileHandle.standardError.write(Data((message + "\n").utf8)) }
private func pauseBriefly() { usleep(50_000) }

private func lockBuild(_ path: String, _ command: [String], waitTimeout: Double = 300) -> Int32 {
    let fd = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK, 0o600)
    guard fd >= 0 else { return fail("ビルドロック") }
    defer { close(fd) } // Do not unlock or unlink: the child inherits the descriptor.
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return fail("ビルドロック", EINVAL) }
    var announced = false
    let started = ProcessInfo.processInfo.systemUptime
    while flock(fd, LOCK_EX | LOCK_NB) != 0 {
        if interrupted != 0 { return 128 + interrupted }
        let error = errno
        guard error == EWOULDBLOCK || error == EAGAIN || error == EINTR else { return fail("ビルドロック", error) }
        if ProcessInfo.processInfo.systemUptime - started >= waitTimeout {
            note("ERROR ビルドロックの待機がタイムアウトしました: " + path)
            return 124
        }
        if !announced { note("INFO 他のプロセスのビルド完了を待っています。"); announced = true }
        pauseBriefly()
    }
    if interrupted != 0 { return 128 + interrupted }
    return runCommand(command, timeout: 900, purpose: "ビルド", stopGrace: 5)
}

private func runCommand(_ command: [String], timeout: Double, purpose: String = "子コマンド", stopGrace: Double = 15) -> Int32 {
    // posix_spawn inherits open descriptors and creates a separate child group.
    #if canImport(Darwin)
    var attr: posix_spawnattr_t? = nil
    #else
    var attr = posix_spawnattr_t()
    #endif
    var rc = posix_spawnattr_init(&attr)
    guard rc == 0 else { return fail("ビルド起動", rc) }
    defer { posix_spawnattr_destroy(&attr) }
    var defaults = sigset_t()
    sigemptyset(&defaults); sigaddset(&defaults, SIGINT); sigaddset(&defaults, SIGTERM)
    rc = posix_spawnattr_setsigdefault(&attr, &defaults)
    guard rc == 0 else { return fail("ビルド起動", rc) }
    var mask = sigset_t()
    sigemptyset(&mask)
    rc = posix_spawnattr_setsigmask(&attr, &mask)
    guard rc == 0 else { return fail("ビルド起動", rc) }
    rc = posix_spawnattr_setpgroup(&attr, 0)
    guard rc == 0 else { return fail("ビルド起動", rc) }
    rc = posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    guard rc == 0 else { return fail("ビルド起動", rc) }
    var argv = command.map { strdup($0) }
    defer { for value in argv { free(value) } }
    guard argv.allSatisfy({ $0 != nil }) else { return fail("ビルド起動", ENOMEM) }
    argv.append(nil)
    var pid: pid_t = 0
    // Use Foundation's portable environment API rather than SDK-private symbols.
    var environment = ProcessInfo.processInfo.environment.map { strdup($0.key + "=" + $0.value) }
    defer { for value in environment { free(value) } }
    guard environment.allSatisfy({ $0 != nil }) else { return fail("ビルド起動", ENOMEM) }
    environment.append(nil)
    rc = posix_spawn(&pid, command[0], nil, &attr, &argv, &environment)
    guard rc == 0 else { return fail("ビルド起動", rc) }
    let started = ProcessInfo.processInfo.systemUptime
    var status: Int32 = 0, forwarded: Int32 = 0
    var stopTime: Double = 0, timedOut = false
    var reaped = false, waitError: Int32 = 0
    var killedAt: Double?
    while true {
        let now = ProcessInfo.processInfo.systemUptime
        if !reaped && waitError == 0 {
            let got = waitpid(pid, &status, WNOHANG)
            if got == pid { reaped = true }
            else if got < 0 && errno != EINTR { waitError = errno }
        }
        // A shell can exit before its children (including nested lock supervisors).
        // Keep the group alive during the grace period so they can clean up theirs.
        let groupExists = kill(-pid, 0) == 0 || errno == EPERM
        if forwarded == 0 {
            if interrupted != 0 { forwarded = interrupted }
            else if waitError != 0 { forwarded = SIGTERM }
            else if !reaped && now - started >= timeout {
                timedOut = true; forwarded = SIGTERM
                note("ERROR " + purpose + "のタイムアウト: " + command.joined(separator: " "))
            }
            else if reaped && groupExists { forwarded = SIGTERM }
            if forwarded != 0 { stopTime = now; _ = kill(-pid, forwarded) }
        }
        if (reaped || waitError != 0) && !groupExists { break }
        if forwarded != 0 && killedAt == nil && now - stopTime >= stopGrace {
            _ = kill(-pid, SIGKILL)
            killedAt = now
        }
        // SIGKILL cannot wake an uninterruptible kernel wait. Never wait forever.
        if let killedAt = killedAt, now - killedAt >= 2 {
            if !reaped && waitError == 0 { waitError = ETIMEDOUT }
            break
        }
        pauseBriefly()
    }
    if interrupted != 0 { return 128 + interrupted }
    if timedOut { return 124 }
    if waitError != 0 { return fail("子コマンドの終了確認", waitError) }
    // POSIX wait status layout on Darwin and Linux (WIF* macros unavailable in Swift).
    let sig = status & 0x7f
    return sig == 0 ? (status >> 8) & 0xff : 128 + sig
}

signal(SIGINT, stop)
signal(SIGTERM, stop)
let args = Array(CommandLine.arguments.dropFirst())
if args.count >= 3 && args[0] == "lock" && args[2].hasPrefix("/") { exit(lockBuild(args[1], Array(args.dropFirst(2)))) }
if args.count >= 5 && args[0] == "lock" && args[1] == "--timeout", let seconds = Double(args[2]), seconds.isFinite, seconds > 0, args[4].hasPrefix("/") {
    exit(lockBuild(args[3], Array(args.dropFirst(4)), waitTimeout: seconds))
}
if args.count >= 3 && args[0] == "run", let seconds = Double(args[1]), seconds.isFinite, seconds > 0, args[2].hasPrefix("/") {
    exit(runCommand(Array(args.dropFirst(2)), timeout: seconds))
}
note("ERROR supervisor: invalid arguments"); exit(2)
