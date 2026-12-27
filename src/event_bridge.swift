import Foundation
import Darwin

private func includeEncoderTarget(_ fields: inout Fields) {
    if fields["format"] as? String == "aac", fields["copy_only"] as? Bool == false { fields["bitrate"] = 256 }
}

func configEvents(_ args: [String]) throws {
    let op = args.first ?? "--list"
    let operations = ["--list","--show","--resolve","--validate","--check-medium"]
    Events.start("config",operations.contains(op) ? String(op.dropFirst(2)) : "invalid")
    guard let out = Events.active, operations.contains(op) else { throw Problem("Choose a read-only operation.") }
    let db = try Profiles(readConfig(configURL))
    var rest = Array(args.dropFirst())
    var info: Fields = ["profiles":db.entries,"default_profile":db.standard,"overrides":Fields()]
    var p: Fields
    if op == "--validate" {
        guard let name = rest.first, safeName(name) else { throw Problem("Check the name.","config.name") }
        rest.removeFirst()
        let mode = rest.first
        var original = Fields()
        var editing = ""
        if mode == "--editing" || mode == "--duplicate" {
            guard rest.count >= 2 else { throw Problem("Specify the original profile name.") }
            original = try db.get(rest[1])
            if mode == "--editing" { editing = rest[1] }
            rest.removeFirst(2)
        }
        if name != editing { try requireNewName(name) }
        guard name == editing || db.entries[name] == nil else { throw Problem("Profile already exists.","config.duplicate") }
        guard rest.count == 1 else { throw Problem("Supply profile JSON.") }
        var draft = try object(Data(rest[0].utf8))
        draft["volume_uuid"] = nil; draft["disk_uuid"] = nil
        p = try validated(draft,draft:true)
        if !editing.isEmpty && p["volume"] as? String == original["volume"] as? String {
            p["volume_uuid"] = original["volume_uuid"]; p["disk_uuid"] = original["disk_uuid"]
        }
        info["selection"] = "draft"; info["name"] = name
    } else if op == "--show", rest.count == 1 {
        p = try db.get(rest[0])
        p["profile"] = rest[0]; p["dry_run"] = false
        info["selection"] = "explicit"
    } else {
        var card: Bool? = true
        if op == "--resolve" {
            if rest.first == "--for" {
                guard rest.count >= 2, ["convert","writesd"].contains(rest[1]) else {
                    throw Problem("Specify --for convert or --for writesd.")
                }
                card = rest[1] == "writesd"
                rest.removeFirst(2)
            } else {
                card = nil
            }
        } else if op == "--list" || op == "--show" {
            guard rest.isEmpty else { throw Problem("Check arguments.") }
        }
        p = try resolve(rest,card:card,database:db) { overrides,explicit,writing in
            if op == "--resolve" { info["resolution_target"] = writing ? "writesd":"convert" }
            info["selection"] = explicit ? "explicit" : db.standard.isEmpty ? "builtin" : "default"
            info["overrides"] = overrides
        }
    }
    includeEncoderTarget(&p)
    info["resolved"] = p
    let registered = p["volume_uuid"] != nil
    info["registered"] = registered
    info["medium_status"] = registered ? "unchecked":"unregistered"
    if op == "--check-medium" {
        let medium = try Medium(p["volume"] as! String)
        info["medium"] = medium
        if registered {
            let match = p["volume_uuid"] as? String == medium["uuid"] as? String &&
                (p["disk_uuid"] == nil || p["disk_uuid"] as? String == medium["partition"] as? String)
            info["medium_status"] = match ? "matched":"mismatch"
        }
    }
    out.send("settings",info)
    out.finish(0)
}

// Private channel: argc then exactly argc NUL-terminated UTF-8 fields. stdout
// and diagnostics of encoders are never interpreted as events.
private struct Bridge {
    let out: Events
    var inputs = 0, exclusions = 0, existing = 0, saves = 0
    var plan = Fields()
    var inspected = [String:(ordinal:Int,format:String)]()
    var expectedDigest: String?
    var rejected = false
    var hasEnd = false
    mutating func receive(_ v: [String]) throws {
        let bad = Problem("Cannot verify event data.","bridge.invalid")
        guard !v.isEmpty, !hasEnd else { throw bad }
        func number(_ i: Int) throws -> Int {
            guard v.indices.contains(i), let n = Int(v[i]), n >= 0 else { throw bad }
            return n
        }
        func absolute(_ name: String) -> String {
            // Keep /private/var as returned by cd -P in writesd. Standardizing a
            // file URL can collapse this prefix and break the artifact join.
            guard name.hasPrefix("./") else { return name }
            return FileManager.default.currentDirectoryPath + "/" + name.dropFirst(2)
        }
        switch (v[0],v.count) {
        case ("settings",2),("medium",2):
            var fields = try object(Data(v[1].utf8))
            if v[0] == "settings" { includeEncoderTarget(&fields) }
            plan[v[0]] = fields
            out.send("plan",[v[0]:fields])
        case ("progress",5):
            out.progress(v[1],try number(2),v[3].isEmpty ? nil : try number(3),v[4])
        case ("reject",3):
            rejected = true
            out.issue(v[1],v[2],retryable:true)
        case ("warning",4):
            out.issue(v[2],v[3],try number(1),warning:true)
        case ("expected",2):
            guard let hash = Data(base64Encoded:v[1]), hash.count == 32 else { throw bad }
            expectedDigest = hash.map { String(format:"%02x",$0) }.joined()
        case ("peak",6):
            let n = try number(1)
            let peak = Double(v[5]).flatMap { $0.isFinite ? $0 : nil }
            out.send("verification",try ["item_id":out.itemID(n),"attempt":number(2),
                "samples":number(3),"over":number(4),"peak_dbfs":peak as Any])
        case ("conversion",7):
            let n = try number(1)
            let source = absolute(v[2]), target = v[3].isEmpty ? nil : absolute(v[3])
            let fields = v[4].split(separator:" ").map(String.init)
            var data: Fields = ["source":source,"action":"unknown"]
            if fields.count == 14 {
                data["action"] = fields[0]; data["input_format"] = fields[2]
                data["sample_rate_hz"] = Int(fields[3]); data["output_format"] = fields[7]
                data["decision"] = fields[1]
            }
            data["target"] = target
            let state = v[5]
            inputs += 1
            if state == "excluded" { exclusions += 1 }
            if state == "existing" { existing += 1 }
            if state == "saved", let target {
                let digest = try? Events.hash(target)
                let verified = digest != nil && digest == expectedDigest
                expectedDigest = nil
                out.saved(n,target,source:source,verified:verified,digest:digest)
                guard verified else {
                    out.item(n,"failed","output.changed",data)
                    throw Problem("Recheck destination.","output.changed")
                }
                saves += 1
            }
            if state == "failed" { out.issue(v[6],"Check input and output.",n,details:data) }
            out.item(n,state,v[6],data)
        case ("inspect",5):
            inputs += 1
            if v[2] == "exclude" {
                exclusions += 1
                out.item(inputs,"excluded",v[3],["source":v[1],"action":"exclude","input_format":v[4]])
            } else { inspected[v[1]] = (inputs,v[4]) }
            out.progress("inspect",inputs)
        case ("target",5):
            let n = try number(1)
            guard let item = inspected[v[2]] else { throw bad }
            let digest = try Events.hash(v[2])
            out.item(item.ordinal,"planned","media.copy",["source":v[2],"target":v[3],"action":"copy","position":n,
                        "sha256":digest,"identity":v[4],"input_format":item.format])
        case ("entry",6):
            out.send("entry",["action":v[1],"path":v[2],"kind":v[3],"identity":v[4],"fingerprint":v[5]])
        case ("card",8):
            plan["directories"] = try number(1); plan["bytes"] = try number(2)
            plan["formats"] = try ["mp3":number(3),"aac":number(4),"flac":number(5),"alac":number(6)]
            plan["tracks"] = try number(7)
            plan["plan_id"] = out.id
            plan["approval"] = "not_requested"
            out.send("plan",plan)
        case ("erase",5):
            let data: Fields = try ["erase_files":number(1),"erase_directories":number(2),"retained":number(3),"other":number(4)]
            out.send("plan",data)
        case ("capacity",3):
            out.send("plan",try ["available_bytes":number(1),"required_bytes":number(2)])
        case ("end",1): hasEnd = true
        default: throw bad
        }
    }
}

private var interrupted: Int32 = 0
private var worker: Int32 = 0
private func relaySignal(_ signal: Int32) {
    interrupted = signal
    if worker > 0 { kill(worker,signal) }
}
func eventBridge(_ command: String, _ args: [String]) throws -> Int32 {
    guard ["boombox-convert","boombox-writesd"].contains(command) else { throw Problem("Unsupported operation.") }
    let card = command == "boombox-writesd"
    let dry = args.contains("--dry-run")
    Events.start(String(command.dropFirst(8)),dry ? "plan" : card ? "invalid":"convert")
    let out = Events.active!
    if card {
        out.effects.append(["kind":"sd_write","state":"unchanged","deleted":0,"copied":0])
        guard dry else { throw Problem("Events require --dry-run for this operation.") }
    }
    out.progress("settings")
    _ = try resolve(args,card:card)
    let proc = Process(), pipe = Pipe()
    proc.executableURL = URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent(command)
    proc.arguments = ["--stream-worker"] + args
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = pipe
    try proc.run()
    worker = proc.processIdentifier
    signal(SIGINT,relaySignal); signal(SIGTERM,relaySignal)
    var bridge = Bridge(out:out)
    var buffer = Data(), frame = [String](), left = 0
    do {
        while true {
            let bytes = pipe.fileHandleForReading.availableData
            if bytes.isEmpty { break }
            buffer.append(bytes)
            while let i = buffer.firstIndex(of:0) {
                guard let s = String(data:buffer[..<i],encoding:.utf8) else { throw Problem("Invalid UTF-8.","path.invalid") }
                buffer.removeSubrange(...i)
                if left == 0 {
                    guard let n = Int(s), (1...16).contains(n) else { throw Problem("Invalid event data.","bridge.invalid") }
                    left = n
                } else {
                    frame.append(s); left -= 1
                    if left == 0 { try bridge.receive(frame); frame.removeAll(keepingCapacity:true) }
                }
            }
        }
    } catch {
        proc.terminate()
        pipe.fileHandleForReading.closeFile()
        proc.waitUntilExit()
        throw error
    }
    proc.waitUntilExit()
    worker = 0
    var rc = proc.terminationStatus + (proc.terminationReason == .uncaughtSignal ? 128:0)
    if interrupted != 0 { rc = 128 + interrupted }
    if rc == 130 || rc == 143 { out.send("stop_requested",["signal":Int(rc-128)]) }
    if rc == 0 && (!bridge.hasEnd || left != 0 || !buffer.isEmpty || bridge.rejected) { rc = 1 }
    if rc != 0 && rc != 130 && rc != 143 && out.reason == nil {
        out.issue("operation.failed","Check input, permissions and external tools.",retryable:true)
    }
    out.summary = ["inputs":bridge.inputs,"excluded":bridge.exclusions,"existing":bridge.existing,"saved":bridge.saves]
    out.finish(rc,bridge.inputs == 0 ? "empty" : bridge.inputs == bridge.exclusions ? "all_excluded" :
                bridge.inputs == bridge.existing ? "all_existing" : dry ? "planned":"completed")
    return rc
}
