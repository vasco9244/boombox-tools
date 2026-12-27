import Foundation
import Darwin

// The importer CLI runs work synchronously on its main thread. Only the
// signal handler's locked state is shared with the cancellation callback.
enum ImportProcesses {
    static var interrupted: () -> Bool = { false }

    static func output(_ executable: URL, _ arguments: [String], directory: URL? = nil,
                       input: Data? = nil, inputFile: URL? = nil, timeout: TimeInterval = 3600,
                       cancelled: @escaping () -> Bool = { false }) throws -> Data {
        let child = try ImportStream(executable, arguments, directory: directory, input: input, inputFile: inputFile, timeout: timeout, cancelled: cancelled)
        var result = Data()
        while let part = try child.read(65536) {
            guard result.count + part.count <= 128 * 1024 * 1024 else { throw ImportProcessError("Command output too large.") }
            result.append(part)
        }
        try child.finish()
        return result
    }
}
struct ImportProcessError: LocalizedError {
    let message: String
    let timedOut: Bool
    init(_ message: String, timedOut: Bool = false) { self.message = message; self.timedOut = timedOut }
    var errorDescription: String? { message }
}

final class ImportStream {
    private let name: String
    private let deadline: TimeInterval
    private let cancelled: () -> Bool
    private var pid: pid_t = 0
    private var outputFD: Int32 = -1
    private var inputFD: Int32 = -1
    private var input: Data?
    private var offset = 0

    init(_ exe: URL, _ args: [String], directory: URL? = nil, input: Data? = nil, inputFile: URL? = nil,
         timeout: TimeInterval = 3600, cancelled: @escaping () -> Bool = { false }) throws {
        name = exe.lastPathComponent
        deadline = ProcessInfo.processInfo.systemUptime + timeout
        self.cancelled = cancelled
        self.input = input
        func checked(_ code: Int32) throws {
            if code != 0 { throw ImportProcessError("\(exe.lastPathComponent): \(String(cString: strerror(code)))") }
        }
        var out = [Int32](repeating: -1, count: 2), incoming = out
        guard pipe(&out) == 0 else { throw ImportProcessError("Cannot create output pipe.") }
        defer { for fd in out + incoming where fd >= 0 { close(fd) } }
        if input != nil { guard pipe(&incoming) == 0 else { throw ImportProcessError("Cannot create input pipe.") } }
        var actions: posix_spawn_file_actions_t?, attr: posix_spawnattr_t?
        try checked(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try checked(posix_spawnattr_init(&attr))
        defer { posix_spawnattr_destroy(&attr) }
        try checked(posix_spawn_file_actions_adddup2(&actions, out[1], STDOUT_FILENO))
        try checked(posix_spawn_file_actions_addinherit_np(&actions, STDERR_FILENO))
        if input != nil {
            try checked(posix_spawn_file_actions_adddup2(&actions, incoming[0], STDIN_FILENO))
        } else {
            try checked(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, inputFile?.path ?? "/dev/null", O_RDONLY, 0))
        }
        if let directory {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) { try checked(posix_spawn_file_actions_addchdir(&actions, directory.path)) }
            else { try checked(posix_spawn_file_actions_addchdir_np(&actions, directory.path)) }
            #else
            try checked(posix_spawn_file_actions_addchdir_np(&actions, directory.path))
            #endif
        }
        try checked(posix_spawnattr_setpgroup(&attr, 0))
        var mask = sigset_t()
        sigemptyset(&mask)
        try checked(posix_spawnattr_setsigmask(&attr, &mask))
        var signals = sigset_t()
        sigemptyset(&signals)
        for number in [SIGINT, SIGTERM, SIGPIPE] { sigaddset(&signals, number) }
        try checked(posix_spawnattr_setsigdefault(&attr, &signals))
        try checked(posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)))
        func strings(_ values: [String]) -> [UnsafeMutablePointer<CChar>?] { values.map { strdup($0) } + [nil] }
        var argv = strings([exe.path] + args)
        var env = strings(ProcessInfo.processInfo.environment.map { $0.key + "=" + $0.value })
        defer { (argv + env).forEach { free($0) } }
        guard !argv.dropLast().contains(nil), !env.dropLast().contains(nil) else { throw ImportProcessError("Out of memory.") }
        for fd in [out[0], incoming[1]] where fd >= 0 {
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw ImportProcessError("Cannot configure pipe.") }
        }
        if input != nil { guard fcntl(incoming[1], F_SETNOSIGPIPE, 1) == 0 else { throw ImportProcessError("Cannot configure input pipe.") } }
        var child: pid_t = 0
        try checked(posix_spawn(&child, exe.path, &actions, &attr, &argv, &env))
        pid = child
        outputFD = out[0]; out[0] = -1
        inputFD = incoming[1]; incoming[1] = -1
    }

    private func check() throws {
        if cancelled() || ImportProcesses.interrupted() { throw ImportProcessError("\(name) interrupted.") }
        if ProcessInfo.processInfo.systemUptime >= deadline { throw ImportProcessError("\(name) timed out.",timedOut:true) }
    }

    private func feed() throws {
        guard inputFD >= 0, let data = input else { return }
        if offset < data.count {
            let count = data.withUnsafeBytes { Darwin.write(inputFD, $0.baseAddress!.advanced(by: offset), min(65536, data.count - offset)) }
            if count > 0 { offset += count }
            else if errno != EAGAIN && errno != EINTR { throw ImportProcessError("\(name) cannot read input. \(String(cString: strerror(errno)))") }
        }
        if offset == data.count { close(inputFD); inputFD = -1; input = nil }
    }

    func read(_ size: Int) throws -> Data? {
        var bytes = [UInt8](repeating: 0, count: size)
        while true {
            try check()
            try feed()
            let count = Darwin.read(outputFD, &bytes, size)
            if count > 0 { return Data(bytes.prefix(count)) }
            if count == 0 { return nil }
            guard errno == EINTR || errno == EAGAIN else { throw ImportProcessError("Cannot read output from \(name)") }
            var fds = [pollfd(fd: outputFD, events: Int16(POLLIN), revents: 0), pollfd(fd: inputFD, events: Int16(POLLOUT), revents: 0)]
            if poll(&fds, 2, 50) < 0 && errno != EINTR { throw ImportProcessError("Pipe monitoring failed for \(name)") }
        }
    }

    func finish() throws {
        var status: Int32 = 0
        while pid > 0 {
            try check()
            try feed()
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid {
                pid = 0
                guard status == 0 && inputFD < 0 else { throw ImportProcessError("\(name) failed (wait status \(status))") }
                return
            }
            if result < 0 && errno != EINTR { throw ImportProcessError("Cannot confirm exit of \(name)") }
            usleep(10000)
        }
    }

    deinit {
        if outputFD >= 0 { close(outputFD) }
        if inputFD >= 0 { close(inputFD) }
        if pid > 0 {
            // The leader has not been reaped, so its process group ID cannot be recycled.
            kill(-pid, SIGTERM)
            usleep(100000)
            kill(-pid, SIGKILL)
            var status: Int32 = 0
            let limit = ProcessInfo.processInfo.systemUptime + 2
            while ProcessInfo.processInfo.systemUptime < limit {
                let result = waitpid(pid, &status, WNOHANG)
                if result == pid || (result < 0 && errno != EINTR) { break }
                usleep(10000)
            }
        }
    }
}
