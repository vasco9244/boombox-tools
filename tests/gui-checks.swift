import Foundation

let revision = "0123456789abcdef0123456789abcdef01234567"
@main struct Checks {
    static func main() throws {
        let target = URL(fileURLWithPath:"/private/tmp").appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at:target,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:target) }
        for name in ["short",String(repeating:"L",count:140)] {
            let folder = target.appendingPathComponent(name)
            try fm.createDirectory(at:folder,withIntermediateDirectories:false)
            var st = stat()
            precondition(lstat(folder.path,&st) == 0)
            let plan:Row = ["requested_destination":folder.path,"destination":folder.standardizedFileURL.path,"mode":"folder","profile":"QA",
                            "destination_device":String(st.st_dev),"destination_inode":String(st.st_ino)]
            func check(_ row:Row,_ path:String) -> Bool { matchesWriteTarget(row,requested:path,profile:"QA") }
            var standardized = plan
            standardized["requested_destination"] = folder.standardizedFileURL.path
            precondition(check(plan,folder.path) && check(standardized,folder.standardizedFileURL.path))
            for (key,value) in ["mode":"volume","destination":target.path,"profile":"other","destination_inode":"0","volume":"x","erase":"yes"] {
                var wrong = plan; wrong[key] = value
                precondition(!check(wrong,folder.path))
            }
            var unrelated = plan
            unrelated["requested_destination"] = target.path
            precondition(!check(unrelated,folder.path))
            // Physical replacement, disconnect and symlink checks are run
            // against the live CLI by evaluation-scope and evaluation-folders.
        }
        print("PASS #75 #100 echoed request, normalized spelling, mode, profile, malformed identity")
        let profiles:Row = ["First":["formats":["mp3"],"preferred":"mp3","layout":"flat","order":"descending"] as Row,
                            "Other":["formats":["aac","flac"],"preferred":"aac"] as Row]
        let edit = ProfileRequest(name:"First",profiles:profiles)!
        let add = ProfileRequest()
        let second = ProfileRequest(name:"Other",profiles:profiles)!
        precondition(edit.name == "First" && edit.values["formats"] as? [String] == ["mp3"])
        precondition(edit.values.str("layout") == "flat" && edit.values.str("order") == "descending")
        precondition(add.name.isEmpty && add.values.isEmpty && add.id != edit.id)
        precondition(second.name == "Other" && second.values.str("preferred") == "aac")
        precondition(ProfileRequest(name:"Missing",profiles:profiles) == nil)
        print("PASS independent edit, add and second edit requests")
        let root = URL(fileURLWithPath:CommandLine.arguments[1])
        let files = try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil).filter{$0.pathExtension=="json"}
        let en = Catalog(root.appendingPathComponent("en.json"))
        var failed = en.values.isEmpty || !en.errors.isEmpty || !files.contains{ $0.lastPathComponent=="ja.json" }
        for f in files {
            let c = Catalog(f,base:en.values)
            let required = ["en.json","ja.json"].contains(f.lastPathComponent)
            print(f.lastPathComponent,c.values.count,"keys",c.errors,"missing",c.missing)
            if !c.errors.isEmpty || (required && !c.missing.isEmpty) { failed = true }
        }
        if failed { exit(1) }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:temp) }
        for (i,text) in ["{",#"{"settings":"a","\u0073ettings":"b"}"#,#"{"fake":"x"}"#,
                         #"{"settings":" "}"#,#"{"tracks.one":"{count}"}"#,#"{"settings":"{bad}"}"#].enumerated() {
            let file = temp.appendingPathComponent("fr.json")
            try Data(text.utf8).write(to:file)
            precondition(!Catalog(file,base:en.values).errors.isEmpty,"invalid fixture \(i)")
        }
        precondition(!Catalog.language("../fr") && !Catalog.language("en_US") && Catalog.language("fr-CA"))
        print("PASS locale validation, escaped duplicate and plural checks")
        let run = UUID().uuidString
        func event(_ n:Int,_ type:String,_ values:Row = [:]) throws -> Data {
            try JSONSerialization.data(withJSONObject:values.merging(["run_id":run,"sequence":n,"command":"write",
                "version":edition,"commit":revision,"protocol_version":"1.9","type":type]) { a,_ in a })
        }
        var start = StreamCheck(command:"write")
        _ = try start.consume(event(1,"start"))
        for data in [Data("bad".utf8),try event(2,"future"),try event(2,"result",["run_id":UUID().uuidString]),
                     try event(3,"result"),try event(2,"approval"),try event(2,"result",["commit":"old"])] {
            var copy = start
            precondition((try? copy.consume(data)) == nil)
        }
        precondition(start.verified(0) == nil)
        var done = start
        _ = try done.consume(event(2,"result",["status":"ok"]))
        precondition(done.verified(1) == nil && done.verified(0) != nil)
        precondition((try? done.consume(event(3,"result"))) == nil)
        var aborted = start
        _ = try aborted.consume(event(2,"result",["status":"cancelled"]))
        precondition(aborted.verified(130) != nil && aborted.verified(0) == nil)
        var staged = start
        let ready:Row = ["phase":"ready","prepared_id":String(repeating:"a",count:64),"file_bytes":500,"selected":1,"items":[["ordinal":1]]]
        _ = try staged.consume(event(2,"ready",ready))
        var repeated = staged
        precondition((try? repeated.consume(event(3,"ready",ready))) == nil)
        precondition((try? staged.consume(event(3,"result",["status":"ok","prepared_id":"other"]))) == nil)
        let challenge:Row = ["kind":"record","request_id":UUID().uuidString,"plan":["items":[["ordinal":1]]]]
        _ = try start.consume(event(2,"approval",challenge))
        precondition((try? start.consume(event(3,"approval",challenge))) == nil)
        print("PASS stream: malformed, unknown, wrong run/revision, gap, missing/duplicate terminal, cancellation, status mismatch, repeated challenge")
    }
}
