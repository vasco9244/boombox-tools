#if EVALUATION_FIXTURES
import SwiftUI
@MainActor func drive(_ s:Session,_ root:String,_ words:Words) async {
    let env = ProcessInfo.processInfo.environment
    guard root.hasPrefix("/"), env["BOOMBOX_FIXTURE"] == root+"/music",
          FileManager.default.fileExists(atPath:root+"/.new-gui-test") else { exit(91) }
    func save(_ name:String,_ data:Data) {
        try! data.write(to:URL(fileURLWithPath:root+"/"+name),options:.withoutOverwriting)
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
    setbuf(stdout,nil)
    func nap(_ ms:UInt64=200) async {try? await Task.sleep(nanoseconds:ms*1_000_000)}
    func mode(_ name:String) { try! name.write(toFile:root+"/probe",atomically:true,encoding:.utf8) }
    var num=0, stream=Data()
    var status:Int32?
    s.eventObserver = { event in
        stream.append(try! JSONSerialization.data(withJSONObject:event,options:.sortedKeys))
        stream.append(10)
    }
    s.onFinish = { _,code in status=code }
    func finish(_ name:String) async {
        for _ in 0..<1500 where s.busy {
            if !s.approval.isEmpty {s.confirm(s.approval.str("kind")=="erase" ? "TestCard":"yes")}
            await nap(10)
        }
        precondition(!s.busy)
        num += 1
        precondition(status != nil && !stream.isEmpty)
        save("\(num)-"+name+".ndjson",stream)
        save("\(num)-"+name+".status",Data("\(status!)\n".utf8))
        stream.removeAll(); status=nil
        print(name,s.arguments,s.last.str("status"),s.last.str("reason"),s.last.rows().map{$0.position})
        save("\(num)-"+name+".json",try! JSONSerialization.data(withJSONObject:s.last,options:[.prettyPrinted,.sortedKeys]))
    }
    func run(_ name:String,_ args:[String]) async {
        s.launch(args)
        precondition(s.busy)
        await finish(name)
    }
    words.choose("en")
    s.boot(); await finish("boot")
    await run("config",["config","profile","Test",#"{"formats":["mp3"]}"#])
    s.profile="Test";s.folder=root+"/pair"
    await run("all",["tracks","select","--playlist-id","p"])
    s.marked=[2,3]
    s.page="folder"
    s.output("Test",s.folder,replace:false,preview:true)
    await finish("initial-preview")
    s.output("Test",s.folder,replace:false,preview:false)
    await finish("initial-save")
    await run("jobs",["config","jobs"])
    s.page="history"
    func click(_ x:CGFloat,_ y:CGFloat) async {
        let main = NSApp.windows.first(where:{$0.canBecomeMain})!
        let window = main.attachedSheet ?? main
        let bounds = window.contentView!.bounds
        let p = NSPoint(x:x*bounds.width/970,y:bounds.height*(1-y/638))
        print("click",x,y,window.title,bounds)
        func mouse(_ type:NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with:type,location:p,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
        }
        // Queue both events in order. AppKit may enter a nested tracking loop
        // while another sheet is closing. Use a separate timer for the release.
        let down = mouse(.leftMouseDown), release = mouse(.leftMouseUp)
        let up = DispatchWorkItem { NSApplication.shared.postEvent(release,atStart:false) }
        NSApp.postEvent(down,atStart:false)
        DispatchQueue.global().asyncAfter(deadline:.now()+0.075,execute:up)
        await nap(780)
    }
    func count(_ name:String) -> Int {
        (try! String(contentsOfFile:root+"/"+name,encoding:.utf8)).split(separator:"\n").count
    }
    func checkRow(_ original:Int,_ id:String) {
        let rows=s.last.rows()
        precondition(s.last.str("status")=="ok" && rows.count==1 && rows[0].position==original && rows[0].str("id")==id)
    }
    // All events are delivered to this test app's own window, never to the desktop.
    let first = s.jobList[0].str("selection_id")
    for lang in ["en","ja"] {
        s.page="history"
        await shot("history",lang)
        await click(892,151)
        await finish("restored-"+lang)
        precondition(s.page=="library" && s.selection==first && s.tracks.map(\.position)==[2,3])
        await shot("restore",lang)
        await click(565,199)
        precondition(s.marked == [2])
        await shot("check",lang)
        await click(920,164)
        await shot("sort",lang)
        precondition(s.marked == [2])
        // The former last row is now first. Exercise the checkbox after sorting.
        await click(565,240)
        precondition(s.marked.isEmpty)
        await click(565,199)
        precondition(s.marked == [3])
        for ord in [2,3] {
            s.marked=[ord]
            s.folder=root+"/one-\(lang)-\(ord)"
            try! FileManager.default.createDirectory(atPath:s.folder,withIntermediateDirectories:false)
            s.info(ord)
            await finish("info-\(lang)-\(ord)")
            checkRow(ord,String(ord))
            precondition(s.arguments.suffix(2)==["--items",String(ord-1)])
            await run("prepare-\(lang)-\(ord)",["prepare","--selection",s.selection]+s.positions+["--dry-run"])
            checkRow(ord,String(ord))
            for preview in [true,false] {
                s.output("Test",s.folder,replace:false,preview:preview)
                precondition(s.busy)
                await finish((preview ? "preview-":"output-")+"\(lang)-\(ord)")
                checkRow(ord,String(ord))
            }
        }
    }
    print("PASS 74 restored rows and live output")
    await run("nonconsecutive",["tracks","select","--playlist-id","x","--items","1,3-5"])
    let subset = s.selection
    await run("repin",["tracks","select","--selection",subset])
    // 1 and 3 refer to the exact same track. 4 has the same title but a different ID.
    precondition(s.tracks.map(\.position)==[1,3,4,5])
    for lang in ["en","ja"] {
        words.choose(lang)
        for (index,ord) in [1,3,4,5].enumerated() {
            let id=["1","1","3","2"][index]
            s.marked=[ord]
            s.folder=root+"/repeat-"+lang+"-\(ord)"
            try! FileManager.default.createDirectory(atPath:s.folder,withIntermediateDirectories:false)
            s.info(ord); await finish("repeat-info\(ord)"); checkRow(ord,id)
            await run("repeat-prep\(ord)",["prepare","--selection",subset]+s.positions+["--dry-run"]); checkRow(ord,id)
            for preview in [true,false] {
                s.output("Test",s.folder,replace:false,preview:preview)
                precondition(s.busy)
                await finish("repeat-write\(ord)");checkRow(ord,id)
            }
        }
    }
    s.marked=[1,4]
    precondition(s.positions==["--items","1,3"])
    print("PASS 74 nonconsecutive and repeated IDs, same title")
    await run("pair",["tracks","select","--selection",first])
    s.marked=[2]
    s.folder=root+"/out"
    s.volumes=[["volume":"TestCard","capacity":12345678,"uuid":"4FE414A5-4F4A-4853-A1A6-F98802179F00"]]
    s.volume="TestCard"
    for replace in [false,true] {
        if replace { s.volume="TestCard" }
        s.page=replace ? "replace":"folder"
        let path=replace ? s.volume:s.folder
        let args=s.writeArguments("Test",path,replace:replace,seed:"")
        for variation in ["plan-ok","plan-reverse","plan-target"] {
            for lang in ["en","ja"] {
                let good=variation=="plan-ok", name=s.page+"-"+variation
                mode(variation)
                let live=count("live"),sent=count("sent")
                s.output("Test",path,replace:replace,preview:true)
                await finish(name)
                precondition(s.canStartWrite(args)==good)
                await shot(name,lang)
                await click(291,220)
                if good {
                    precondition(s.busy)
                    await finish("accepted")
                    precondition(s.last.str("status")=="ok")
                } else {
                    precondition(!s.busy)
                    s.output("Test",path,replace:replace,preview:false)
                    precondition(!s.busy)
                    s.launch(args)
                    precondition(!s.busy)
                }
                let started=count("live")-live, replies=count("sent")-sent
                print("PLAN",name,lang,good,started,replies)
                precondition(started==(good ? 1:0) && replies==started)
            }
        }
        if replace {
            mode("plan-path")
            s.output("Test",path,replace:true,preview:true)
            await finish("changed-mount")
            precondition(!s.canStartWrite(args))
        }
        mode("plan-ok")
        s.output("Test",path,replace:replace,preview:true)
        await finish("valid")
        precondition(s.canStartWrite(args))
        if replace {s.volume="Other";s.volume=path} else {s.folder=root;s.folder=path}
        precondition(!s.canStartWrite(args))
        s.launch(args);precondition(!s.busy)
        s.output("Test",path,replace:replace,preview:true)
        await finish("replan")
        precondition(s.canStartWrite(args))
        NSWorkspace.shared.notificationCenter.post(name:NSWorkspace.didUnmountNotification,object:nil,userInfo:[
          NSWorkspace.volumeURLUserInfoKey:URL(fileURLWithPath:replace ? "/Volumes/"+path:root)])
        await nap()
        precondition(!s.canStartWrite(args))
        s.launch(args);precondition(!s.busy)
        if replace {s.volume=path}
        s.output("Test",path,replace:replace,preview:true)
        await finish("reconnected")
        precondition(s.canStartWrite(args))
        s.launch(args);await finish("renewed")
        precondition(s.last.str("status")=="ok")
    }
    print("PASS 75 matching controls, mismatches, changed target, disconnect and refresh")
    mode("warning")
    s.page="library"
    await run("warn",["tracks","select","--playlist-id","x"])
    let warned=s.last.str("run_id")
    let prior=count("spawns.tsv")
    precondition(s.last.str("status")=="ok" && s.last.notices.count==1)
    let event=s.last.notices[0]
    precondition(s.tracks.filter{event.refers(to:$0)}.map(\.position)==[5])
    await shot("warn","ja")
    precondition(words.warning(event)=="画像なし")
    await shot("warn","en")
    precondition(words.warning(event)=="No artwork")
    await click(920,164)
    await shot("warn-sorted","en")
    precondition(count("spawns.tsv")==prior)
    mode("cli")
    await run("next",["config","show"])
    precondition(s.warnings.isEmpty && s.last.notices.isEmpty)
    let previous=s.history.first{$0.str("run_id")==warned}!
    precondition(previous.notices.count==1 && previous.notices[0].str("reason")=="cover.offline")
    s.page="history"
    let after=count("spawns.tsv")
    await shot("warn-history","en")
    await shot("warn-history","ja")
    await click(542,203)
    precondition(NSApp.windows.contains{$0.attachedSheet != nil})
    await shot("opened","ja")
    await shot("opened","en")
    await click(790,375)
    await shot("reason","en")
    await shot("reason","ja")
    var otherRun=previous
    otherRun["run_id"]=UUID().uuidString
    precondition(otherRun.notices.isEmpty && !event.refers(to:["ordinal":5,"id":"other"]))
    precondition(after==count("spawns.tsv"))
    print("PASS language and history: CLI launches",count("spawns.tsv")-after)
    mode("warning-partial")
    await run("partial",["tracks","select","--playlist-id","x"])
    precondition(s.last.str("status")=="partial" && s.last.notices.count==1)
    mode("warning-unknown")
    await run("unknown",["tracks","select","--playlist-id","x"])
    precondition(s.last.notices[0].warningCode=="future.sample" && words.warning(s.last.notices[0])==words("unknownWarning"))
    precondition(s.history.filter{$0.str("run_id")==warned}.count==1)
    print("PASS 76 occurrence, translation, history, partial and unknown code")
    exit(0)
}
#endif
