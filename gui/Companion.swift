import Foundation
import Darwin
typealias Row = [String:Any]
extension Dictionary where Key == String, Value == Any {
    func str(_ key:String) -> String { self[key] as? String ?? "" }
    func num(_ key:String) -> Int { self[key] as? Int ?? 0 }
    func rows(_ key:String = "items") -> [Row] { self[key] as? [Row] ?? [] }
    func obj(_ key:String) -> Row { self[key] as? Row ?? [:] }
}
let edition = "1.9.0-dev"
#if EVALUATION_FIXTURES
let synthetic = true
#else
let synthetic = false
#endif

func childEnvironment() -> [String:String] {
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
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
                  event.num("approval_events") == 1, event["full_replace"] as? Bool == true,
                  event["recording"] as? Bool == true, (event["formats"] as? [String])?.contains("events") == true,
                  Set(event["operations"] as? [String] ?? []) == ["config","import","prepare","write","tracks","orphans"] else { throw Invalid.stream }
        } else if (kind == "start") != (count == 0) { throw Invalid.stream }
        switch kind {
        case "approval":
            let gate = event.str("kind"), plan = event.obj("plan")
            guard UUID(uuidString:event.str("request_id")) != nil,
                  !plan.rows().isEmpty, gates.insert(gate).inserted,
                  gates.isDisjoint(with:["folder","erase"]) && gate == "record" && ["prepare","write"].contains(command) ||
                  command == "write" && ((gate == "folder" && plan.str("mode") == "folder" && !gates.contains("erase")) ||
                  (gate == "erase" && plan.str("mode") == "replace" && !gates.contains("folder") &&
                   !plan.obj("volume").str("volume").isEmpty && plan.num("required_bytes") > 0 &&
                   plan["erase"] is [String] && plan.rows().count == plan.num("selected"))) else { throw Invalid.stream }
        case "result": result = event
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
                child.environment = childEnvironment()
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
