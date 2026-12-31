import Foundation
let revision = "fixture"
@main struct TargetCheck {
    static func main() throws {
        let cli = URL(fileURLWithPath:CommandLine.arguments[1])
        let root = CommandLine.arguments[2]
        let fm = FileManager.default
        try fm.createDirectory(atPath:root,withIntermediateDirectories:false)
        var failures = 0
        for (i,name) in ["タ","ダ","タ\u{3099}",String(repeating:"独立再試験フォルダ",count:8),
                        "short",String(repeating:"Z",count:140)].enumerated() {
            let base = root+"/case-\(i)"
            try fm.createDirectory(atPath:base,withIntermediateDirectories:false)
            let path = base+"/"+name
            try fm.createDirectory(atPath:path,withIntermediateDirectories:false)
            var id = ""
            for (j,requested) in [path,path.decomposedStringWithCanonicalMapping,path.replacingOccurrences(of:"/private/tmp/",with:"/tmp/")].enumerated() {
                let args = ["write","Mix","--output",requested,"--profile","Player","--dry-run","--events"]
                let child = Process(), pipe = Pipe()
                child.executableURL = cli
                child.arguments = args
                child.environment = outputEnvironment(args,ProcessInfo.processInfo.environment)
                child.standardOutput = pipe
                try child.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                child.waitUntilExit()
                try data.write(to:URL(fileURLWithPath:root+"/\(i)-\(j).events"))
                let plan = try JSONSerialization.jsonObject(with:data.split(separator:10).last!) as! Row
                if id.isEmpty { id = plan.str("plan_id") }
                let good = child.terminationStatus == 0 && !id.isEmpty && id == plan.str("plan_id") &&
                    matchesWriteTarget(plan,requested:requested,profile:"Player")
                print(i,j,child.terminationStatus,good,id,plan.str("reason"))
                if !good { failures += 1 }
                for (k,v) in ["mode":"volume","destination":base,"requested_destination":base,"profile":"other"] {
                    var wrong = plan;wrong[k] = v
                    precondition(!matchesWriteTarget(wrong,requested:requested,profile:"Player"))
                }
            }
        }
        if failures > 0 { exit(1) }
    }
}
