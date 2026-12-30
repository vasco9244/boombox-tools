#if EVALUATION_FIXTURES
import SwiftUI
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
        let target = window.attachedSheet?.contentView ?? view
        target.layoutSubtreeIfNeeded()
        target.displayIfNeeded()
        guard let image = target.bitmapImageRepForCachingDisplay(in:target.bounds) else { exit(102) }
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
            save(name+"-"+lang+".png",bitmap.representation(using:.png,properties:[:])!)
        }
    }
    @MainActor func run(_ name:String,_ expected:Int32 = 0,_ action:()->Void) async {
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
                if name == "cancel" { s.stop() }
                else if name == "record-only" && s.approval.str("kind") == "erase" {
                    // An explicit recording answer is not valid at an erase challenge.
                    s.pipe?.answer(s.approval,"yes")
                }
                else if s.approval.str("kind") == "erase" {
                    let id = s.approval.str("request_id")
                    for bad in ["","Test",volume.lowercased()] {
                        s.confirm(bad)
                        precondition(s.approval.str("request_id") == id)
                    }
                    s.token = volume
                    await shot("erase","ja")
                    await shot("erase","en",true)
                    precondition(s.approval.str("request_id") == id)
                    save("waiting",Data())
                    await waitFor("authorize-image")
                    s.confirm(volume)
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
        guard rc == expected,s.last.str("status") == (expected == 0 ? "ok" : expected == 130 ? "cancelled":"partial") else { exit(94) }
    }
    await run("boot") { s.boot() }
    if let icon = NSApp.applicationIconImage?.tiffRepresentation { save("app-icon.tiff",icon) }
    if let icon = NSWorkspace.shared.icon(forFile:Bundle.main.bundlePath).tiffRepresentation { save("workspace-icon.tiff",icon) }
    precondition(s.volume.isEmpty && s.folder.isEmpty && s.capabilities.obj("tools")["ffmpeg"] as? Bool == true)
    s.page = "import"; s.source = root+"/input"
    s.output("Test","",replace:false,preview:false)
    precondition(!s.busy && s.volume.isEmpty)
    await run("empty-jobs") { s.launch(["config","jobs"]) }
    precondition(s.last["jobs"] is [Row] && s.jobList.isEmpty)
    precondition(!FileManager.default.fileExists(atPath:root+"/config/boombox-tools/config.json"))
    await run("profile") { s.launch(["config","profile","Test",#"{"formats":["mp3"],"max_bitrate":192}"#]) }
    await run("preview") { s.launch(["import","--dry-run","--",root+"/input"]) }
    await shot("import","ja")
    await shot("import","en",true)
    await run("import") { s.launch(["import","--",root+"/input"]) }
    await waitFor("listed")
    s.page = "library"; s.albums = false
    await run("list") { s.launch(["tracks","list"]) }
    precondition(s.groups.count >= 3)
    await run("select") { s.launch(["tracks","select","--playlist-id","10","--items","1,2"]) }
    s.selectedGroups = s.groups.filter { $0.str("id") == "10" }
    await shot("library","ja")
    await shot("library","en",true,true)
    s.page = "folder"; s.profile = "Test"; s.folder = root+"/out"
    for name in ["plan","write","retry"] {
        if name=="retry" { await run("plan-retry") { s.output("Test",s.folder,replace:false,preview:true) } }
        await run(name) { s.output("Test",root+"/out",replace:false,preview:name=="plan") }
        if name == "plan" { await shot("plan","ja"); await shot("plan","en",true) }
    }
    s.page = "prepare"
    await run("prepare") { s.launch(["prepare","--selection",s.selection]) }
    if !volume.isEmpty {
        s.page = "replace"
        await run("media") { s.launch(["config","media"]) }
        precondition(s.volume.isEmpty && s.volumes.count == 1)
        s.volume = volume
        await run("replace-preview") { s.output("Test",volume,replace:true,preview:true) }
        await run("replace") { s.output("Test",volume,replace:true,preview:false) }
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
    try! Data(#"{"settings":"Options","tracks.one":"{bad}","tracks.other":"{count}","execute.erase":"Ignore"}"#.utf8).write(to:fr)
    words.reload()
    precondition(words("settings") == "Options" && words.count(2) == "2 tracks" && !words.issues.isEmpty && words.safe("execute.erase") == "Erase and write")
    try! FileManager.default.removeItem(at:fr)
    words.reload()
    precondition(!words.languages.contains("fr") && s.last.str("run_id")==last)
    save("reload.pass",Data("fr / partial / fallback / edit / protected label / remove / same run".utf8))
    s.page = "prepare"
    await run("recSelect") { s.launch(["tracks","select","--playlist-id","20"]) }
    await run("sample-plan") { s.launch(["prepare","--selection",s.selection,"--items","1","--test","5","--dry-run"]) }
    precondition(s.last.num("recording_duration_seconds")==5)
    await run("recPlan") { s.launch(["prepare","--selection",s.selection,"--dry-run"]) }
    await shot("prepare","ja")
    await run("cancel",130) { s.launch(["prepare","--selection",s.selection]) }
    await run("record") { s.launch(["prepare","--selection",s.selection]) }
    let previous = s.last.str("run_id")
    await run("resumed") { s.launch(["prepare","--resume",previous]) }
    await run("reuse") { s.launch(["prepare","--selection",s.selection,"--dry-run"]) }
    await shot("prepare","en",true)
    await run("again") { s.launch(["prepare","--selection",s.selection,"--items","1","--rerecord"]) }
    s.page = "replace"
    await run("record-select") { s.launch(["tracks","select","--playlist-id","21"]) }
    await run("record-plan") { s.output("Test",volume,replace:true,preview:true) }
    await run("record-only",130) { s.output("Test",volume,replace:true,preview:false) }
    await run("unconfirmed") { s.launch(["config","jobs"]) }
    precondition(s.jobList.contains { $0.str("command") == "write" && $0["finished"] as? Bool == false })
    s.page = "orphans"
    await run("orphans") { s.launch(["orphans","--",root+"/music"]) }
    await shot("diagnosis","ja")
    await shot("diagnosis","en",true)
    s.page = "history"
    await run("jobs") { s.launch(["config","jobs"]) }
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
        s.page = "folder"; s.folder = root+"/large"
        for name in ["scale","scale-retry"] {
            await run(name+"-preview") { s.output("Test",s.folder,replace:false,preview:true) }
            await run(name) { s.output("Test",s.folder,replace:false,preview:false) }
        }
    }
    exit(0)
}
#endif
