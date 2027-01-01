import Foundation
import Darwin
typealias Object = [String:Any]
let fm = FileManager.default
let runID = UUID().uuidString.lowercased()
let version = "1.9.1-dev"

struct Failure: LocalizedError {
    let message: String
    var exitCode: Int32 = 1
    var eventCode = "record.failed"
    var systemCode: Int32?
    var musicCode: Int32?
    var code = "query.failed"
    var candidates: [MusicCollection] = []
    var errorDescription: String? { message }
}
func report(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
func json(_ value: Any?) -> Any { value ?? NSNull() }
func encoded(_ value: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
}
func describe(_ c: MusicCollection) -> Object {
    ["kind":c.kind.rawValue,"name":c.name,"id":c.id,"artist":c.artist,"count":c.count]
}
func invalid(_ message: String) -> Failure { Failure(message:message,exitCode:2,code:"arguments.invalid") }

enum Operation: String, CaseIterable {
    case config, tracks, prepare, write, orphans, `import`
    var usage: String {
        switch self {
        case .config: return "[show | jobs | output DIRECTORY | profile NAME mp3,aac,alac,flac [TARGET|- [album|artist|flat [ascending|descending|shuffle]]] | default NAME | remove NAME | set KEY VALUE | export FILE | import FILE | reset]\nChoose accepted formats separated by commas. Multiple formats require a conversion target. Use '-' for a single format or to keep an eligible target. Settings are UTF-8 JSON up to 1 MiB."
        case .import: return "[--playlist NAME] [--dry-run] [--best] [--title TEXT] [--artist TEXT] [--album TEXT] [--cookies-from-browser BROWSER] [--] FILE|DIRECTORY|HTTP(S)-URL\nDuplicates use local SQLite history and Music track IDs. Lost history may cause duplicates. No private tags are added."
        case .orphans: return "[--trash] MEDIA_DIRECTORY"
        case .tracks: return "[list | [select | info] " + selection + "]"
        case .prepare: return selection + " [--dry-run] [--rerecord | --test SECONDS] or --resume RUN_ID\nValid recordings are always reused, including with the legacy --rerecord flag. A test sample never replaces a recording."
        case .write: return selection + " [--stage | --output DIRECTORY] [--profile NAME] [--seed UUID] [--dry-run] [--plan-id ID] or --prepared ID [--output DIRECTORY | --discard]\nPreview without changes with --dry-run. Use --stage to prepare all tracks without a destination. Use --prepared ID --stage --dry-run to check reuse without a destination. Use --prepared ID --discard to remove that verified staging set. After recording approval and conversion, choose a folder or retry with write --prepared ID. The configured folder and --output are candidates. Supported audio is not re-encoded. Source selection skips .DS_Store. Empty folders need no erase approval. Otherwise choose add, empty or cancel once. Empty removes everything inside, including later changes, if total capacity permits. This is irreversible. Measured free space after erasure may still be insufficient. Only final readback counts as verified. Unconfirmed positions make no claim about files still present. Changing output or cancelling preserves valid staged files. Changing the active profile, discarding or finishing retires them."
        }
    }
    var selection: String {
        "(NAME... | --playlist NAME | --playlist-id ID | --album NAME ... | --album-id ID ... | --selection ID) [--items 1,3-5]"
    }
    var options: Set<String> {
        let select: Set<String> = ["--album","--album-id","--playlist","--playlist-id","--selection","--items"]
        switch self {
        case .config: return []
        case .import: return ["--playlist","--title","--album","--artist","--best","--cookies-from-browser","--dry-run"]
        case .tracks: return select
        case .prepare: return select.union(["--dry-run","--approval-events","--rerecord","--resume","--test"])
        case .write: return select.union(["--discard","--stage","--prepared","--approval-events","--profile","--output","--plan-id","--seed","--dry-run"])
        case .orphans: return ["--trash"]
        }
    }
}
struct Arguments {
    let operation: Operation
    var values = [String:[String]](), words = [String]()
    var literal = false
    subscript(_ key: String) -> String? { values["--" + key]?.first }
    var dry: Bool { self["dry-run"] != nil }
    init(_ operation: Operation, _ args: [String]) throws {
        self.operation = operation
        var it = args.makeIterator()
        while let a = it.next() {
            if !literal && a == "--" { literal = true; continue }
            guard !a.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw invalid("Empty argument.") }
            if literal || !a.hasPrefix("-") || (operation == .config && a == "-") { words.append(a); continue }
            guard operation.options.union(["--format","--events"]).contains(a),
                  values[a] == nil || (operation != .import && ["--album","--album-id"].contains(a)) else {
                throw invalid("Unknown or repeated option \(a).")
            }
            if ["--discard","--stage","--dry-run","--approval-events","--events","--rerecord","--best","--trash"].contains(a) {
                values[a] = ["true"]
            } else {
                guard let val = it.next(), !val.hasPrefix("--"),
                      !val.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw invalid("Supply a value for \(a).") }
                values[a,default:[]].append(val)
            }
        }
        if self["approval-events"] != nil && (self["events"] == nil || dry) { throw invalid("Use --approval-events only with live --events.") }
        if let format = self["format"], format != "json" || self["events"] != nil { throw invalid("Use --format json or --events.") }
    }
}
final class Response {
    let command: String, events: Bool, machine: Bool
    var approvals = false
    var payload = Object()
    var sequence = 0
    var stageStarts = [String:TimeInterval]()
    init(_ args:[String]) {
        command = args.first ?? ""
        let flags = args.prefix(while: { $0 != "--" })
        events = flags.contains("--events")
        machine = events || flags.contains("--format") || command == "--capabilities"
    }
    func send(_ type: String, _ data: Object) {
        if type != "result" && !events { return }
        sequence += 1
        var object = data
        object["type"] = type
        object["run_id"] = runID
        object["sequence"] = sequence
        object["protocol_version"] = "1.9"
        object["command"] = command
        object["version"] = version
        object["commit"] = buildCommit
        if !machine && type == "result" {
            if let rows = data["items"] as? [Object] {
                if command == "write" {
                    if data["written"] == nil { printPlan(data) }
                    for k in ["planned_conversions","file_bytes","converted","capacity_phase","required_bytes","total_bytes","total_remaining_bytes","available_bytes","shortfall_bytes","media_state","prepared_id","next_action","cleanup_pending"] {
                        if let value = data[k] { report("\(k)  \(value)") }
                    }
                    if data["media_state"] as? String == "erased" && data["written"] as? Int == 0 { report("Erasure completed. Nothing written. Choose another folder and retry.") }
                }
                for row in rows {
                    print(["ordinal","title","action","operation","state","reason","relative_path"].compactMap {
                        row[$0].map { clean(String(describing:$0)) }
                    }.joined(separator:"  "))
                }
                object["items"] = nil
            }
            if let message = data["message"] as? String { report("ERROR " + clean(message)) }
            if data["items"] != nil {
                if let id = data["selection_id"] { print("Selection  \(id)") }
                for key in ["total_duration_seconds","recording_duration_seconds","new_recording_count","new","existing","deleted","written","verified","unconfirmed","imported","failed","sample"] {
                    if let value = data[key] { print("\(key)  \(value)") }
                }
                print("Run  \(runID)  \(data["status"] ?? "failed")")
                return
            }
        }
        guard var bytes = try? JSONSerialization.data(withJSONObject:object,options:machine ? [.sortedKeys,.withoutEscapingSlashes] : [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]) else {
            report("ERROR Invalid response."); exit(1)
        }
        bytes.append(10)
        FileHandle.standardOutput.write(bytes)
    }
    func progress(_ stage:String, _ count:Int, _ total:Int, row:Object = [:]) {
        if count == 0 { stageStarts[stage] = now() }
        let elapsed = max(0,now() - (stageStarts[stage] ?? now()))
        let eta = count > 0 && elapsed > 0 ? elapsed * Double(total-count) / Double(count) : nil
        send("progress",row.filter { ["ordinal","id","write_ordinal","title"].contains($0.key) }.merging(["stage":stage,"completed":count,"total":total,"unit":"tracks","elapsed_seconds":elapsed,
                         "remaining_seconds":json(eta),"estimate_reason":eta == nil ? "unknown_throughput" : "stage_observed"]) { _,v in v })
    }
}
let response = Response(Array(CommandLine.arguments.dropFirst()))
func requireTool(_ name:String) throws -> URL {
    guard let url = try? executable(name) else {
        response.payload["tool"] = name
        throw Failure(message:"Missing \(name). Check the dependencies in the installing Homebrew prefix.",code:"dependency.missing")
    }
    return url
}
enum CLI {
    static func main() {
        umask(0o077)
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--version"] { print("boombox \(version) \(buildCommit)"); return }
        if args == ["--capabilities"] {
            var tools = [String:Bool]()
            var paths = [String:String]()
            for name in ["ffmpeg","ffprobe","yt-dlp"] {
                paths[name] = (try? executable(name))?.path
                tools[name] = paths[name] != nil
            }
            #if EVALUATION_FIXTURES
            let fixture = true
            #else
            let fixture = false
            #endif
            response.send("result",["fixtures":fixture,"status":"ok","operations":Operation.allCases.map(\.rawValue),
                "tools":tools,"tool_paths":paths,"formats":["json","events"],"approval_events":1,"folder_actions":["add","empty","cancel"],"recording":true,"internal":true])
            return
        }
        if args == ["--help"] || (args.count == 2 && args.last == "--help" && Operation(rawValue:args[0]) != nil) {
            for op in Operation.allCases where args.count == 1 || args.first == op.rawValue {
                print("boombox \(op.rawValue) \(op.usage)")
            }
            print("Use --format json or --events. For live prepare/write only, --events --approval-events requests one-shot confirmations on stdin. See boombox --capabilities for this internal build.")
            return
        }
        // Install both signal sources before the first observable start event.
        let monitor = cancellation
        ImportProcesses.interrupted = { monitor.requested }
        do {
            guard let op = Operation(rawValue:response.command) else { throw invalid("See boombox --help.") }
            let a = try Arguments(op,Array(args.dropFirst()))
            response.approvals = a["approval-events"] != nil
            response.send("start",["dry_run":a.dry])
            try monitor.check()
            let settings = try Settings()
            try monitor.check()
            switch op {
            case .config: try settings.configure(a.words)
            case .tracks, .prepare, .write: try operate(a,settings)
            case .import: try importMedia(a,settings)
            case .orphans: try diagnose(a,settings)
            }
            try monitor.check()
            response.payload["status"] = "ok"
            response.send("result",response.payload)
        } catch {
            let failure = error as? Failure
            if response.command == "write" { PreparedWrite.failure(failure?.code) }
            let code = cancellation.requested ? 130 : failure?.exitCode ?? 1
            let partial = (response.payload["written"] as? Int ?? 0) > 0 || (response.payload["verified"] as? Int ?? 0) > 0 || response.payload["media_state"] != nil
            response.payload["status"] = code == 130 ? "cancelled" : (response.payload["status"] ?? (partial ? "partial" : "failed"))
            response.payload["reason"] = code == 130 ? "interrupted" : failure?.code ?? "operation.failed"
            response.payload["message"] = error.localizedDescription
            if let options = failure?.candidates, !options.isEmpty { response.payload["candidates"] = options.map(describe) }
            response.send("result",response.payload)
            exit(code)
        }
    }
}
