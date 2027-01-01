import Foundation
import Darwin
typealias Row = [String:Any]
extension Dictionary where Key == String, Value == Any {
    func str(_ key:String) -> String { self[key] as? String ?? "" }
    func num(_ key:String) -> Int { self[key] as? Int ?? 0 }
    func rows(_ key:String = "items") -> [Row] { self[key] as? [Row] ?? [] }
    func obj(_ key:String) -> Row { self[key] as? Row ?? [:] }
}
// Process can decompose Unicode arguments. Carry a lossless copy for the
// CLI to compare against its open directory before it echoes the request.
func outputEnvironment(_ args:[String], _ base:[String:String]) -> [String:String] {
    var env = base
    let key = "BOOMBOX_OUTPUT_REQUEST_B64"
    env[key] = nil
    if args.first == "write", let i = args.firstIndex(of:"--output"), i+1 < args.count {
        env[key] = Data(args[i+1].utf8).base64EncodedString()
    } else if args.starts(with:["config","output"]), args.count > 2 {
        env[key] = Data(args[2].utf8).base64EncodedString()
    }
    return env
}

// Check the reply against the request. Only the CLI can bind a preview
// to a live directory and revalidate it through the write.
func matchesWriteTarget(_ plan:Row, requested:String, profile:String) -> Bool {
    guard requested.hasPrefix("/"), !requested.utf8.contains(0),
          !requested.split(separator:"/").contains(".."),
          plan.str("mode") == "folder", plan["volume"] == nil, plan["erase"] == nil,
          plan.str("profile").utf8.elementsEqual(profile.utf8) else { return false }
    return plan.str("requested_destination").utf8.elementsEqual(requested.utf8) &&
        plan.str("destination").utf8.elementsEqual(URL(fileURLWithPath:requested,isDirectory:true).standardizedFileURL.path.utf8) &&
        Int32(plan.str("destination_device")) != nil &&
        (UInt64(plan.str("destination_inode")) ?? 0) > 0
}

private func canonicalPath(_ path:String) -> String {
    var current = URL(fileURLWithPath:path,isDirectory:true).standardizedFileURL
    var tail = [String]()
    while current.path != "/" && !FileManager.default.fileExists(atPath:current.path) {
        tail.append(current.lastPathComponent)
        current.deleteLastPathComponent()
    }
    var resolved = current.resolvingSymlinksInPath()
    for component in tail.reversed() { resolved.appendPathComponent(component) }
    return resolved.path
}

func sameDirectory(_ a:String, _ b:String) -> Bool {
    if a.utf8.elementsEqual(b.utf8) { return true }
    guard !a.isEmpty, !b.isEmpty, !a.utf8.contains(0), !b.utf8.contains(0) else { return false }
    var sa = stat(), sb = stat()
    let ra = a.withCString { lstat($0,&sa) }
    let rb = b.withCString { lstat($0,&sb) }
    if ra == 0 && rb == 0 {
        return sa.st_mode & S_IFMT == S_IFDIR && sb.st_mode & S_IFMT == S_IFDIR &&
            sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino
    }
    if ra == 0 || rb == 0 { return false }
    return canonicalPath(a).utf8.elementsEqual(canonicalPath(b).utf8)
}

func showsWriteResult(command:String, last:Row, arguments:[String], folder:String) -> Bool {
    guard command == "write", !last.isEmpty else { return false }
    let resultTarget = last.str("requested_destination").isEmpty ? last.str("destination") : last.str("requested_destination")
    let argTarget = arguments.firstIndex(of:"--output").flatMap { i in arguments.indices.contains(i+1) ? arguments[i+1] : nil } ?? ""
    let effectiveTarget = resultTarget.isEmpty ? argTarget : resultTarget
    return !effectiveTarget.isEmpty && sameDirectory(effectiveTarget,folder)
}

// One immutable request per presentation. A separate sheet flag can capture
// the previous name before SwiftUI updates its content closure.
struct ProfileRequest: Identifiable {
    let id = UUID()
    let name:String
    let values:Row
    init() { name = ""; values = [:] }
    init?(name:String, profiles:Row) {
        guard !name.isEmpty, let existing = profiles[name] as? Row, !existing.isEmpty else { return nil }
        self.name = name
        values = existing
    }
}
let edition = "1.9.1-dev"
#if EVALUATION_FIXTURES
let synthetic = true
#else
let synthetic = false
#endif

// Homebrew moves the app out of Caskroom. Its destination need not be
// anywhere near the prefix. Never execute a path based on a hint alone.
private func toolSearchPath(_ bundle:URL) -> String {
    let system = "/usr/bin:/bin:/usr/sbin:/sbin"
    let key = "local.boombox.evaluation.prefix"
    var bytes = [UInt8](repeating:0,count:Int(PATH_MAX))
    let count = bytes.withUnsafeMutableBytes {
        getxattr(bundle.path,key,$0.baseAddress,$0.count,0,XATTR_NOFOLLOW)
    }
    if count < 0 && errno == ENOATTR {
        // Uninstalled builds have no Cask metadata.
        #if EVALUATION_FIXTURES
        if let path = ProcessInfo.processInfo.environment["PATH"] { return path }
        #endif
        return "/opt/homebrew/bin:" + system
    }
    guard count > 0, let path = String(bytes:bytes.prefix(count),encoding:.utf8),
          path.hasPrefix("/"), !path.contains(":"), !path.utf8.contains(0),
          !path.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else { return system }
    // Preserve Homebrew's spelling, including /private/tmp, for diagnostics.
    let prefix = URL(fileURLWithPath:path)
    let bin = prefix.appendingPathComponent("bin")
    let app = bundle.resolvingSymlinksInPath()
    let fm = FileManager.default
    func points(_ link:URL, to target:URL) -> Bool {
        (try? fm.destinationOfSymbolicLink(atPath:link.path)) != nil &&
            link.resolvingSymlinksInPath().path == target.path && fm.fileExists(atPath:target.path)
    }
    let room = prefix.appendingPathComponent("Caskroom/boombox-tools-evaluation")
    guard !bin.path.contains(":"),
          points(bin.appendingPathComponent("boombox"),to:app.appendingPathComponent("Contents/MacOS/boombox")),
          let entries = try? fm.contentsOfDirectory(at:room,includingPropertiesForKeys:nil,options:.skipsHiddenFiles),
          entries.contains(where:{ points($0.appendingPathComponent("Boombox Tools.app"),to:app) })
    else { return system }
    return bin.path + ":" + system
}

// This token spans child invocations, never application launches.
private let guiSession = UUID().uuidString
func childEnvironment(bundle:URL = Bundle.main.bundleURL) -> [String:String] {
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = toolSearchPath(bundle)
    env["BOOMBOX_GUI_SESSION"] = guiSession
    #if EVALUATION_FIXTURES
    if let root = env["BOOMBOX_FIXTURE"], root.hasPrefix("/") {
        let area = URL(fileURLWithPath:root).deletingLastPathComponent()
        env["XDG_CONFIG_HOME"] = area.appendingPathComponent("config").path
        env["XDG_CACHE_HOME"] = area.appendingPathComponent("cache").path
    }
    #endif
    return env
}

struct StreamCheck {
    let command:String
    var count = 0, id = ""
    var result:Row?
    var gates = Set<String>()
    private(set) var preparedID = ""
    mutating func consume(_ data:Data) throws -> Row {
        guard result == nil, let event = try JSONSerialization.jsonObject(with:data) as? Row,
              event.str("version") == edition, event.str("commit") == revision,
              event.str("protocol_version") == "1.9", event.str("command") == command,
              event.num("sequence") == count+1, UUID(uuidString:event.str("run_id")) != nil,
              count == 0 || event.str("run_id") == id else { throw Invalid.stream }
        id = event.str("run_id")
        let kind = event.str("type")
        if command == "--capabilities" {
            guard kind == "result",event["fixtures"] as? Bool == synthetic,
                  event.num("approval_events") == 1, event["folder_actions"] as? [String] == ["add","empty","cancel"],
                  event["recording"] as? Bool == true, (event["formats"] as? [String])?.contains("events") == true,
                  Set(event["operations"] as? [String] ?? []) == ["config","import","prepare","write","tracks","orphans"] else { throw Invalid.stream }
        } else if (kind == "start") != (count == 0) { throw Invalid.stream }
        switch kind {
        case "ready":
            let key = event.str("prepared_id")
            guard command == "write", preparedID.isEmpty, !gates.contains("choice"),
                  key.count == 64, key.allSatisfy(\.isHexDigit), event.str("phase") == "ready",
                  event.num("selected") > 0, event.num("selected") == event.rows().count,
                  event.num("file_bytes") > 0 else { throw Invalid.stream }
            preparedID = key
        case "approval":
            let gate = event.str("kind"), plan = event.obj("plan")
            guard UUID(uuidString:event.str("request_id")) != nil, !plan.rows().isEmpty,
                  gates.insert(event.str("request_id")).inserted else { throw Invalid.stream }
            if gate == "record" {
                guard ["prepare","write"].contains(command),preparedID.isEmpty, !gates.contains("choice"), gates.insert("record").inserted else { throw Invalid.stream }
            } else {
                guard command == "write",gate == "choice",plan.str("mode") == "folder",
                      plan.rows().count == plan.num("selected"),!plan.str("plan_id").isEmpty,
                      plan["choice_required"] as? Bool == true, !preparedID.isEmpty, plan.str("prepared_id") == preparedID,
                      gates.insert("choice").inserted else { throw Invalid.stream }
            }
        case "result":
            if command == "write", event.str("status") == "ok",
               event.str("phase") == "ready" || !preparedID.isEmpty {
                guard !preparedID.isEmpty, event.str("prepared_id") == preparedID else { throw Invalid.stream }
            }
            result = event
        case "progress":
            guard let n = event["completed"] as? Double, n >= 0, event["total"] is NSNull || (event["total"] as? Double ?? -1) >= n else { throw Invalid.stream }
        case "start","warning","recorded": break
        default: throw Invalid.stream
        }
        count += 1
        return event
    }
    enum Invalid:Error { case stream }
    func verified(_ status:Int32) -> Row? {
        guard let data = result else { return nil }
        switch (data.str("status"),status) {
        case ("ok",0),("cancelled",130),("failed",1...2),("partial",1...2): return data
        default: return nil
        }
    }
}

final class Companion {
    let child = Process(), stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
    private let lock = NSLock()
    private var cancelled = false
    private var pending:Row?
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true; pending = nil
        try? stdin.fileHandleForWriting.close()
        if child.isRunning { child.terminate() }
    }
    func answer(_ event:Row,_ value:String) {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, let request = pending,request.str("request_id") == event.str("request_id"),
              request.str("run_id") == event.str("run_id"),request.str("kind") == event.str("kind") else { return }
        pending = nil
        let reply = ["request_id":event.str("request_id"),"run_id":event.str("run_id"),"kind":event.str("kind"),"answer":value]
        do { try stdin.fileHandleForWriting.write(contentsOf:JSONSerialization.data(withJSONObject:reply) + Data([10])) }
        catch { try? stdin.fileHandleForWriting.close() }
    }
    func run(_ args:[String], onEvent:@escaping(Row)->Void, done:@escaping(Row?,String,Int32)->Void) {
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            do {
                let bin = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/boombox")
                guard bin.resolvingSymlinksInPath().path == bin.standardizedFileURL.path else { throw StreamCheck.Invalid.stream }
                child.executableURL = bin
                child.arguments = args
                child.environment = outputEnvironment(args,childEnvironment())
                child.standardInput = stdin; child.standardOutput = stdout; child.standardError = stderr
                try child.run()
                lock.lock()
                if cancelled && child.isRunning { child.terminate() }
                lock.unlock()
                let group = DispatchGroup()
                group.enter()
                let diagnostics = Diagnostic()
                DispatchQueue.global().async { [self] in
                    defer { group.leave() }
                    while true {
                        let bytes = stderr.fileHandleForReading.availableData
                        if bytes.isEmpty { break }
                        diagnostics.tail.append(bytes)
                        diagnostics.tail = diagnostics.tail.suffix(16384)
                    }
                }
                var check = StreamCheck(command:args[0]), buffer = Data(), bad = false
                while true {
                    let next = stdout.fileHandleForReading.availableData
                    if next.isEmpty { break }
                    if bad { continue }
                    buffer.append(next)
                    do {
                        while let i = buffer.firstIndex(of:10) {
                            let line = buffer.prefix(upTo:i)
                            let event = try check.consume(line)
                            buffer.removeSubrange(...i)
                            if event.str("type") == "approval" {
                                lock.lock()
                                let overlap = pending != nil
                                if !overlap && !cancelled { pending = event }
                                lock.unlock()
                                if overlap || !args.contains("--approval-events") { throw StreamCheck.Invalid.stream }
                            }
                            DispatchQueue.main.async { onEvent(event) }
                        }
                        if buffer.count > 64*1024*1024 { throw StreamCheck.Invalid.stream }
                    } catch { bad = true; cancel() }
                }
                child.waitUntilExit()
                group.wait()
                let rc = child.terminationStatus
                lock.lock()
                let valid = !bad && buffer.isEmpty && pending == nil && child.terminationReason == .exit && !(cancelled && rc == 0)
                lock.unlock()
                let result = valid ? check.verified(rc) : nil
                let tail = String(decoding:diagnostics.tail,as:UTF8.self)
                DispatchQueue.main.async { done(result,tail,rc) }
            } catch { DispatchQueue.main.async { done(nil,error.localizedDescription,-1) } }
        }
    }
    private final class Diagnostic { var tail = Data() }
}
