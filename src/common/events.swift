import Foundation
import CryptoKit

typealias EventFields = [String: Any]

// Single writer on the command's control thread. No line buffering or human log parsing.
final class Events {
    static var active: Events?
    static func start(_ name: String, _ operation: String) {
        active = Events(name, operation)
    }
    private let command: String
    let operation: String
    let id = UUID().uuidString
    private var sequence = 0
    private let output: FileHandle
    private var ended = false
    private(set) var reportedError = false
    private var counts = [String:Int]()
    private var artifacts = [EventFields]()
    var effects = [EventFields]()
    var reason: String?
    var summary = EventFields()
    var current: Int?
    init(_ name: String, _ operation: String, output: FileHandle = .standardOutput) {
        self.output = output
        command = "boombox-" + name
        self.operation = operation
        send("started", ["operation":operation])
    }
    func send(_ type: String, _ data: EventFields) {
        guard !ended else { return }
        sequence += 1
        // Stable, presentation-neutral lookup keys. CLI explanations may be
        // longer than the corresponding heading in a receiving application.
        let key = ["code","stage","reason_code","reason","operation"].compactMap { data[$0] as? String }.first
        var payload = data
        payload["display_key"] = type + (key.map { "." + $0 } ?? "")
        let row: EventFields = ["schema_version":"2.0","command":command,"run_id":id,
                                "seq":sequence,"type":type,"data":payload]
        guard var line = try? JSONSerialization.data(withJSONObject:row, options:[.withoutEscapingSlashes,.sortedKeys]) else {
            // Do not emit a plausible result for an invalid stream.
            fputs("ERROR Cannot write event data.\n", stderr)
            ended = true
            return
        }
        line.append(10)
        output.write(line)
    }
    func progress(_ stage: String, _ completed: Int = 0, _ total: Int? = nil, _ unit: String = "items") {
        send("progress", ["stage":stage,"completed":completed,"total":total as Any,"unit":unit])
    }
    func itemID(_ ordinal: Int) -> String { "\(id):\(ordinal)" }
    func item(_ ordinal: Int, _ state: String, _ code: String, _ fields: EventFields = [:]) {
        var row = fields
        row["ordinal"] = ordinal
        row["item_id"] = itemID(ordinal)
        row["state"] = state
        row["reason_code"] = code
        counts[state,default:0] += 1
        send("item_finished",row)
    }
    func issue(_ code: String, _ message: String, _ ordinal: Int? = nil,
               warning: Bool = false, retryable: Bool = false, details: EventFields = [:]) {
        var row: EventFields = ["code":code,"message":message,"retryable":retryable,"details":details]
        if let n = ordinal ?? current {
            row["item_id"] = itemID(n)
            var arguments = details
            arguments["ordinal"] = n
            row["details"] = arguments
        }
        send(warning ? "warning":"error",row)
        if !warning {
            reportedError = true
            if reason == nil { reason = code }
        }
    }
    func saved(_ n: Int, _ path: String, source: String? = nil, verified: Bool = true,
               kind: String = "audio", occurrence: String? = nil, digest: String? = nil) {
        var row: EventFields = ["item_id":itemID(n),"path":path,"kind":kind,"verified":verified]
        row["source"] = source
        row["occurrence"] = occurrence
        row["sha256"] = digest
        artifacts.append(row)
        send("artifact",row)
    }
    func finish(_ code: Int32, _ defaultReason: String = "completed") {
        let stopped = code == 130 || code == 143
        let status = stopped ? "cancelled" : code == 0 ? "success" : artifacts.isEmpty ? "failed":"partial"
        let why = code == 130 ? "sigint" : code == 143 ? "sigterm" : reason ?? defaultReason
        send("result", ["status":status,"reason":why,"exit_code":Int(code),"counts":counts,
                        "artifacts":artifacts,"effects":effects,"summary":summary])
        ended = true
    }
    static func hash(_ file: String) throws -> String {
        let fd = open(file,O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        var before = stat(), after = stat()
        guard fstat(fd,&before) == 0, before.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        var digest = SHA256()
        var buffer = [UInt8](repeating:0,count:262144)
        try buffer.withUnsafeMutableBytes { bytes in
            while true {
                let n = read(fd,bytes.baseAddress,bytes.count)
                guard n >= 0 else { throw POSIXError(.EIO) }
                if n == 0 { break }
                digest.update(bufferPointer:UnsafeRawBufferPointer(rebasing:bytes.prefix(n)))
            }
        }
        guard lstat(file,&after) == 0, before.st_dev == after.st_dev, before.st_ino == after.st_ino,
              before.st_size == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw POSIXError(.ESTALE) }
        return digest.finalize().map { String(format:"%02x",$0) }.joined()
    }
}
