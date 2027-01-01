#if EVALUATION_FIXTURES
import SwiftUI
// Check real window coordinates. An accessible control can still be offscreen.
@MainActor struct PlanViewportProbe:NSViewRepresentable {
    static weak var current:NSView?
    func makeNSView(context:Context) -> NSView {
        let v = NSView()
        Self.current = v
        return v
    }
    func updateNSView(_ view:NSView,context:Context) {}
}
// In a manually operated synthetic session save only the application's own view.
@MainActor func captureReview(_ session:Session,_ words:Words) {
    guard let dir = ProcessInfo.processInfo.environment["BOOMBOX_FIXTURE"],
          dir.hasSuffix("/music"), let window = NSApp.mainWindow,
          let view = window.contentView, let png = windowImage(window,view) else { NSSound.beep(); return }
    let root = URL(fileURLWithPath:dir).deletingLastPathComponent()
    guard (try? String(contentsOf:root.appendingPathComponent(".synthetic"),encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)) == revision else { return }
    let key = String(Int(Date().timeIntervalSince1970*1000))+"-"+session.page
    let info:Row = ["page":session.page,"language":words.chosen,"commit":revision,"version":edition,
        "metrics":session.metrics,"positions":session.positions,"selected":session.selectedCount as Any,
        "exit":session.lastExit as Any,"selection":session.selection,
        "command":session.arguments,"result":session.last,"prepared":session.prepared,"jobs":session.jobList,"capabilities":session.capabilities,
        "prompt":session.approval.str("kind"),"plan":session.approval.obj("plan")]
    do {
        let data = try JSONSerialization.data(withJSONObject:info,options:.sortedKeys)
        try data.write(to:root.appendingPathComponent(key+".json"),options:.withoutOverwriting)
        try png.write(to:root.appendingPathComponent(key+".png"),options:.withoutOverwriting)
    } catch { NSSound.beep() }
}

@MainActor private func windowImage(_ window:NSWindow,_ view:NSView) -> Data? {
    let target = window.attachedSheet?.contentView ?? view
    target.layoutSubtreeIfNeeded()
    target.displayIfNeeded()
    guard let image = target.bitmapImageRepForCachingDisplay(in:target.bounds) else { return nil }
    target.cacheDisplay(in:target.bounds,to:image)
    // Capture only this window. Layer rendering covers SwiftUI, the
    // AppKit cache adds native text fields and visual effect views.
    do {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:image.pixelsWide,pixelsHigh:image.pixelsHigh,
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let ctx = NSGraphicsContext(bitmapImageRep:bitmap)!.cgContext
        target.effectiveAppearance.performAsCurrentDrawingAppearance {
            ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
        }
        ctx.fill(CGRect(x:0,y:0,width:image.pixelsWide,height:image.pixelsHigh))
        ctx.saveGState()
        ctx.translateBy(x:0,y:CGFloat(image.pixelsHigh))
        ctx.scaleBy(x:CGFloat(image.pixelsWide)/target.bounds.width,y: -CGFloat(image.pixelsHigh)/target.bounds.height)
        target.layer?.render(in:ctx)
        ctx.restoreGState()
        if let cg = image.cgImage { ctx.draw(cg,in:CGRect(x:0,y:0,width:image.pixelsWide,height:image.pixelsHigh)) }
        return bitmap.representation(using:.png,properties:[:])
    }
}
@MainActor func drive(_ s:Session,_ root:String,_ words:Words) async {
    let env = ProcessInfo.processInfo.environment
    guard root.hasPrefix("/"), env["BOOMBOX_FIXTURE"] == root+"/music",
          FileManager.default.fileExists(atPath:root+"/.new-gui-test") else { exit(91) }
    let volume = env["BOOMBOX_TEST_VOLUME"] ?? ""
    func save(_ name:String,_ data:Data) {
        try! data.write(to:URL(fileURLWithPath:root+"/"+name),options:.withoutOverwriting)
    }
    func waitFor(_ name:String) async {
        for _ in 0..<600 {
            if FileManager.default.fileExists(atPath:root+"/"+name) { return }
            try? await Task.sleep(nanoseconds:100_000_000)
        }
        exit(92)
    }
    func shot(_ name:String,_ lang:String,_ dark:Bool = false,_ narrow:Bool = false) async {
        words.choose(lang)
        guard let window = NSApp.windows.first(where:{$0.title.contains("Boombox") || $0.canBecomeMain}),
              let view = window.contentView else { exit(101) }
        NSApp.activate()
        NSApp.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
        window.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
        window.setContentSize(narrow ? NSSize(width:960,height:640) : NSSize(width:1170,height:770))
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(nanoseconds:420_000_000)
        if name == "plan" {
            guard let probe = PlanViewportProbe.current, probe.window === window else { exit(103) }
            let frame = probe.convert(probe.bounds,to:view)
            save(name+"-"+lang+".layout", Data("path=\(frame) view=\(view.bounds)\n".utf8))
            guard frame.width > 100, frame.height > 0, view.bounds.contains(frame) else { exit(104) }
        }
        if let data = windowImage(window,view) { save(name+"-"+lang+".png",data) } else { exit(102) }
    }
    @MainActor func run(_ name:String,_ expected:Int32 = 0,status:String? = nil,_ action:()->Void) async {
        var log = Data()
        s.eventObserver = { row in
            log.append(try! JSONSerialization.data(withJSONObject:row,options:.sortedKeys))
            log.append(10)
        }
        var rc:Int32 = -1
        s.onFinish = { _,code in rc = code }
        action()
        guard s.busy else { exit(93) }
        while s.busy {
            if !s.approval.isEmpty {
                if name == "cancel" || (name == "record-only" && s.approval.str("kind") == "record") { s.stop() }
                else if s.approval.str("kind") == "choice" {
                    let request = s.approval
                    for bad in ["","yes",volume] {
                        s.confirm(bad)
                        precondition(s.approval.str("request_id") == request.str("request_id"))
                    }
                    if name == "replace" {
                        await shot("erase","ja"); await shot("erase","en",true)
                        save("waiting",Data()); await waitFor("authorize-image")
                        s.confirm("empty")
                    } else if name == "record-only" {
                        s.confirm("empty")
                    } else { s.confirm("add") }
                } else {
                    if name == "record" { await shot("approval","en") }
                    s.confirm("yes")
                }
            }
            try? await Task.sleep(nanoseconds:35_000_000)
        }
        s.eventObserver = nil; s.onFinish = nil
        save(name+".ndjson",log)
        save(name+".status",Data("\(rc)\n\(s.diagnostics)".utf8))
        guard rc == expected,s.last.str("status") == (status ?? (expected == 0 ? "ok" : expected == 130 ? "cancelled":"partial")) else { exit(94) }
    }
    let setup = Session()
    setup.loaded = true
    precondition(setup.setup)
    setup.abandonSetup()
    precondition(!setup.setup && setup.abandoningSetup && setup.config.isEmpty)
    await run("boot") { s.boot() }
    if env["BB_GUI_CANCEL_SETUP"] == "1" {
        // A model-only cancellation misses deadlocks between sheet dismissal
        // and the asynchronous application termination delegate.
        DispatchQueue.global().asyncAfter(deadline:.now()+15) { exit(109) }
        await run("empty-config") { s.launch(["config","show"]) }
        while !NSApp.windows.contains(where: { $0.attachedSheet != nil }) {
            try? await Task.sleep(nanoseconds:50_000_000)
        }
        precondition(s.setup)
        save("cancel-start",Data("setup".utf8))
        s.abandonSetup()
        return
    }
    if let icon = NSApp.applicationIconImage?.tiffRepresentation { save("app-icon.tiff",icon) }
    if let icon = NSWorkspace.shared.icon(forFile:Bundle.main.bundlePath).tiffRepresentation { save("workspace-icon.tiff",icon) }
    precondition(s.folder.isEmpty && s.capabilities.obj("tools")["ffmpeg"] as? Bool == true)
    s.page = "import"; s.source = root+"/input"
    s.output("Test","",preview:false)
    precondition(!s.busy && s.folder.isEmpty)
    await run("empty-jobs") { s.launch(["config","jobs"]) }
    precondition(s.last["jobs"] is [Row] && s.jobList.isEmpty)
    precondition(!FileManager.default.fileExists(atPath:root+"/config/boombox-tools/config.json"))
    await run("initial-output") { s.launch(["config","output",root+"/out"]) }
    await run("profile") { s.launch(["config","profile","Test",#"{"formats":["mp3"]}"#]) }
    await run("preview") { s.launch(["import","--dry-run","--",root+"/input"]) }
    await shot("import","ja")
    await shot("import","en",true)
    await run("import") { s.launch(["import","--",root+"/input"]) }
    await waitFor("listed")
    s.page = "library"; s.albums = false
    await run("list") { s.launch(["tracks","list"]) }
    precondition(s.groups.count >= 3)
    await run("whole") { s.launch(["tracks","select","--playlist-id","10"]) }
    precondition(s.selectedCount == 3)
    func checkMetrics(_ key:String,_ count:Int,_ seconds:Double,_ recordings:Int = 0) async {
        for _ in 0..<400 where s.metrics.isEmpty { try? await Task.sleep(nanoseconds:25_000_000) }
        let row = s.metrics
        precondition(s.selectedCount == count && row.num("selected") == count)
        precondition(abs((row["total_duration_seconds"] as? Double ?? -1) - seconds) < 0.001)
        precondition(row.num("new_recording_count") == recordings && row.num("recording_duration_seconds") == 180*recordings)
        save("metrics-"+key+".json",try! JSONSerialization.data(withJSONObject:row,options:.sortedKeys))
    }
    let wholeID = s.last.str("run_id")
    await checkMetrics("whole",3,1.2)
    s.marked = [1]
    await checkMetrics("one",1,0.4)
    s.marked = [1,2]
    await checkMetrics("two",2,0.8)
    precondition(s.selectedCount == 2)
    s.marked = [2]; s.marked = [1,2]; s.marked = [3]
    await checkMetrics("rapid",1,0.4)
    precondition(s.metrics.rows().first?.position == 3 && s.last.str("run_id") == wholeID)
    s.marked = []
    await checkMetrics("clear",3,1.2)
    precondition(s.selectedCount == 3)
    await run("select") { s.launch(["tracks","select","--playlist-id","10","--items","1,2"]) }
    s.selectedGroups = s.groups.filter { $0.str("id") == "10" }
    await shot("library","ja")
    await shot("library","en",true,true)
    s.page = "write"; s.profile = "Test"; s.folder = root+"/out"
    precondition(sameDirectory(s.folder,s.config.str("output")))
    func prepareFiles(_ key:String) async {
        await run(key+"-check") { s.stage(preview:true) }
        precondition(!s.hasFiles && s.previewValid && s.last["destination"] == nil)
        await run(key+"-files") { s.stage(preview:false) }
        precondition(s.hasFiles && s.prepared.num("file_bytes") > 0 && s.prepared["destination"] == nil)
    }
    // Exercise the real GUI owner across separate CLI processes. Only an
    // explicit retirement or a changed selection/device may consume the set.
    await prepareFiles("temporary")
    let firstID = s.prepared.str("prepared_id")
    let priorWork = URL(fileURLWithPath:s.work).appendingPathComponent(s.prepared.str("run_id")).path
    precondition(FileManager.default.fileExists(atPath:priorWork))
    try! FileManager.default.createDirectory(atPath:root+"/standby",withIntermediateDirectories:false)
    await run("save-alternate") { s.launch(["config","output",root+"/standby"]) }
    await run("save-original") { s.launch(["config","output",root+"/out"]) }
    await run("save-same") { s.launch(["config","profile","Test","mp3"]) }
    await run("other-player") { s.launch(["config","profile","Other","aac"]) }
    precondition(s.hasFiles && s.prepared.str("prepared_id")==firstID)
    let temporary = priorWork+"/output-1.mp3"
    let fm = FileManager.default
    try! fm.setAttributes([.posixPermissions:0],ofItemAtPath:temporary)
    await run("read-denied",1,status:"failed") { s.output("Test",s.folder,preview:true) }
    precondition(s.hasFiles && s.recoveryAction=="recheck" && !s.previewValid)
    try! fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:temporary)
    await run("read-restored") { s.output("Test",s.folder,preview:true) }
    precondition(s.previewValid && s.recoveryAction.isEmpty && s.last.str("prepared_id")==firstID)
    let oldStop:Row = ["prepared_id":firstID,"can_retry":true]
    precondition(s.canReuse(oldStop))
    s.profile = "Other"; s.profile = "Test"
    await run("changed-player") { s.launch(["config","show"]) }
    precondition(!s.canReuse(oldStop) && !s.hasFiles && !FileManager.default.fileExists(atPath:priorWork))
    await prepareFiles("marked")
    let subsetWork = URL(fileURLWithPath:s.work).appendingPathComponent(s.prepared.str("run_id")).path
    let beforeLoss = s.prepared.str("prepared_id")
    let held = root+"/held.mp3"
    try! fm.moveItem(atPath:subsetWork+"/output-1.mp3",toPath:held)
    await run("read-lost",1,status:"failed") { s.output("Test",s.folder,preview:true) }
    precondition(s.recoveryAction=="prepare" && !s.previewValid && s.hasFiles)
    await run("observe-lost") { s.launch(["config","show"]) }
    precondition(fm.fileExists(atPath:subsetWork+"/output-0.mp3"))
    // Return the original owned file before explicit retirement, so this also
    // checks that a user-requested restart still discards a complete set.
    try! fm.moveItem(atPath:held,toPath:subsetWork+"/output-1.mp3")
    await run("reprepare-preview") { s.reprepare() }
    precondition(!s.hasFiles && s.previewValid)
    await run("reprepare") { s.stage(preview:false) }
    precondition(s.hasFiles && s.prepared.str("prepared_id") != beforeLoss)
    let freshWork = URL(fileURLWithPath:s.work).appendingPathComponent(s.prepared.str("run_id")).path
    s.marked = [1]; s.marked = []
    await run("changed-position") { s.launch(["config","show"]) }
    precondition(!s.hasFiles && !FileManager.default.fileExists(atPath:subsetWork) && !fm.fileExists(atPath:freshWork))
    await prepareFiles("first")
    let exchanged = s.work+"/"+s.prepared.str("run_id")+"/output-1.mp3"
    let original = root+"/held-copy.mp3"
    for name in ["plan","write","retry"] {
        if name=="retry" { await prepareFiles("retry"); await run("plan-retry") { s.output("Test",s.folder,preview:true) } }
        if name == "write" {
            // A byte-identical replacement is usable, but the CLI must leave it alone.
            try! fm.moveItem(atPath:exchanged,toPath:original)
            try! fm.copyItem(atPath:original,toPath:exchanged)
        }
        await run(name) { s.output("Test",root+"/out",preview:name=="plan") }
        if name == "plan" { await shot("plan","ja"); await shot("plan","en",true,true) }
        if name == "write" {
            precondition(s.last.num("cleanup_pending") == 1 && s.cleanupPending)
            precondition(fm.contentsEqual(atPath:original,andPath:exchanged))
            await shot("pending","ja"); await shot("pending","en",true)
            precondition(showsWriteResult(command:s.command,last:s.last,arguments:s.arguments,folder:s.folder))
            precondition(showsWriteResult(command:s.command,last:s.last,arguments:s.arguments,folder:s.config.str("output")))
        }
        if name == "retry" {
            precondition(s.last["cleanup_pending"] as? Int == 0 && !s.cleanupPending)
        }
    }
    for status in ["ok","cancelled","partial"] {
        let targets = [root+"/out",root+"/temp1",root+"/temp2",root+"/out"]
        for (a,b) in zip(targets,targets.dropFirst()) {
            let result:Row = ["status":status,"destination":a,"required_bytes":20480,"deleted":1,"verified":2]
            let args = ["write","--output",a]
            precondition(showsWriteResult(command:"write",last:result,arguments:args,folder:a))
            precondition(!showsWriteResult(command:"write",last:result,arguments:args,folder:b))
        }
    }
    s.page = "library"
    await run("prepare") { s.launch(["prepare","--selection",s.selection]) }
    if !volume.isEmpty {
        s.page = "write"
        s.folder = "/Volumes/"+volume+"/subfolder"
        precondition(!sameDirectory(s.folder,s.config.str("output")))
        await prepareFiles("replace")
        await run("replace-preview") { s.output("Test",s.folder,preview:true) }
        await run("replace") { s.output("Test",s.folder,preview:false) }
        precondition(s.last.num("deleted") >= 1 && s.last.num("verified") == 2)
        precondition(showsWriteResult(command:s.command,last:s.last,arguments:s.arguments,folder:s.folder))
        await shot("replace-result","ja")
        s.folder = s.config.str("output")
        precondition(sameDirectory(s.folder,s.config.str("output")))
        precondition(!s.previewValid)
        precondition(!showsWriteResult(command:s.command,last:s.last,arguments:s.arguments,folder:s.folder))
        await shot("restore-default","ja")
        await shot("restore-default","en",true)
    }
    s.page = "settings"
    await run("settings") { s.launch(["config","show"]) }
    await shot("settings","ja")
    await shot("settings","en",true)
    await run("info") { s.launch(["tracks","info","--selection",s.selection,"--items","1"]) }
    let translations = words.root.appendingPathComponent("locales")
    try! FileManager.default.createDirectory(at:translations,withIntermediateDirectories:true)
    let fr = translations.appendingPathComponent("fr.json")
    let last = s.last.str("run_id")
    try! Data(#"{"settings":"Réglages","tracks.one":"Titre {count}","tracks.other":"Titres {count}"}"#.utf8).write(to:fr)
    words.reload(); words.choose("fr")
    precondition(words.count(2) == "Titres 2" && words("settings") == "Réglages" && words("import") == "Import to Music")
    await shot("partial","fr")
    try! Data(#"{"settings":"Options","tracks.one":"{bad}","tracks.other":"{count}","empty":"Ignore"}"#.utf8).write(to:fr)
    words.reload()
    precondition(words("settings") == "Options" && words.count(2) == "2 tracks" && !words.issues.isEmpty && words.safe("empty") == "Empty folder and write")
    try! FileManager.default.removeItem(at:fr)
    words.reload()
    precondition(!words.languages.contains("fr") && s.last.str("run_id")==last)
    save("reload.pass",Data("fr / partial / fallback / edit / protected label / remove / same run".utf8))
    s.page = "library"
    await run("optional") { s.launch(["tracks","select","--playlist-id","22"]) }
    await checkMetrics("with-recording",2,180.4,1)
    s.marked = [2]
    await checkMetrics("without-recording",1,0.4)
    await run("recSelect") { s.launch(["tracks","select","--playlist-id","20"]) }
    s.marked = [2]
    await checkMetrics("duplicate",1,180,1)
    precondition(s.metrics.rows().first?.position == 2)
    s.marked = []
    await checkMetrics("duplicate-all",2,360,1)
    await run("sample-plan") { s.launch(["prepare","--selection",s.selection,"--items","1","--test","5","--dry-run"]) }
    precondition(s.last.num("recording_duration_seconds")==5)
    await run("recPlan") { s.launch(["prepare","--selection",s.selection,"--dry-run"]) }
    await shot("prepare","ja")
    await run("cancel",130) { s.launch(["prepare","--selection",s.selection]) }
    let stopped = s.last
    let disconnected:Row = ["status":"partial","media_state":"started","reason":"output.changed"]
    for code in ["en","ja"] {
        words.choose(code)
        precondition(words.recovery(stopped).contains(code == "ja" ? "利用者が録音を中止" : "You cancelled recording"))
        precondition(words.recovery(disconnected).contains(code == "ja" ? "フォルダを選び直し" : "Select the folder again"))
        precondition(words.recovery(["status":"cancelled","reason":"interrupted"]) != words.recovery(stopped))
        precondition(s.last.str("run_id") == stopped.str("run_id") && !s.busy)
    }
    await run("record") { s.launch(["prepare","--selection",s.selection]) }
    let previous = s.last.str("run_id")
    await run("resumed") { s.launch(["prepare","--resume",previous]) }
    await run("reuse") { s.launch(["prepare","--selection",s.selection,"--dry-run"]) }
    await shot("prepare","en",true)
    await run("again") { s.launch(["prepare","--selection",s.selection,"--items","1","--rerecord"]) }
    s.page = "write"
    await run("record-select") { s.launch(["tracks","select","--playlist-id","21"]) }
    await run("record-plan") { s.stage(preview:true) }
    await run("record-only",130) { s.stage(preview:false) }
    let cancelled = s.last.str("run_id")
    precondition(!cancelled.isEmpty && s.last.num("deleted") == 0 && s.last.num("written") == 0)
    await run("unconfirmed") { s.launch(["config","jobs"]) }
    precondition(!s.jobList.contains { $0.str("job_id") == cancelled && $0.num("confirmed") > 0 })
    s.page = "orphans"
    await run("orphans") { s.launch(["orphans","--",root+"/music"]) }
    await shot("diagnosis","ja")
    await shot("diagnosis","en",true)
    s.page = "history"
    await run("jobs") { s.launch(["config","jobs"]) }
    let jobIDs = s.jobList.map { $0.str("job_id") }
    precondition(jobIDs.count == Set(jobIDs).count && jobIDs.allSatisfy { !$0.isEmpty })
    precondition(s.jobList.contains { $0.str("job_id") == previous && $0["finished"] as? Bool == true })
    precondition(s.jobList.contains { $0.str("command") == "write" && $0.num("confirmed") == 2 })
    await shot("history","en",true)
    await shot("history","ja")
    s.page = "import"
    await run("partial",1) { s.launch(["import","--",root+"/broken"]) }
    if env["BB_GUI_SCALE"] == "1" {
        s.page = "library"
        await run("mixed") { s.launch(["tracks","select","--playlist-id","30"]) }
        s.selectedGroups = s.groups.filter { $0.str("id")=="30" }
        await shot("mixed","ja",true,true)
        s.page = "write"; s.folder = root+"/large"
        for name in ["scale","scale-retry"] {
            await prepareFiles(name)
            await run(name+"-preview") { s.output("Test",s.folder,preview:true) }
            await run(name) { s.output("Test",s.folder,preview:false) }
        }
    }
    exit(0)
}
#endif
