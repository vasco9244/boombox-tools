import SwiftUI
import UniformTypeIdentifiers

struct LibraryPage:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    @LocalState private var search = ""
    var albums:Bool { s.albums }
    func index(_ group:Row) -> Int? {
        s.selectedGroups.firstIndex { $0.str("kind") == group.str("kind") && $0.str("id") == group.str("id") }
    }
    func toggle(_ group:Row,_ checked:Bool) {
        s.clearPinned()
        if checked {
            if !albums || s.selectedGroups.first?.str("kind") == "playlist" { s.selectedGroups = [] }
            s.selectedGroups.append(group)
        } else if let i = index(group) { s.selectedGroups.remove(at:i) }
    }
    var body:some View {
        HSplitView {
            VStack(alignment:.leading,spacing:10) {
                Button { s.launch(["tracks","list"]) } label:{ Label(t("load"),systemImage:"arrow.clockwise") }
                    .keyboardShortcut("r")
                Picker("",selection:$s.albums) {
                    Text(t("album")).tag(true)
                    Text(t("playlist")).tag(false)
                }.pickerStyle(.segmented).labelsHidden()
                TextField(t("search"),text:$search)
                List(s.groups.filter { group in
                    group.str("kind") == (albums ? "album":"playlist") &&
                    (search.isEmpty || ["name","artist","id"].contains { group.str($0).localizedCaseInsensitiveContains(search) })
                },id:\.collectionKey) { group in
                    Toggle(isOn:Binding(get:{index(group) != nil},set:{toggle(group,$0)})) {
                        VStack(alignment:.leading,spacing:3) {
                            Text(verbatim:group.str("name")).lineLimit(2).help(group.str("name"))
                            Text(verbatim:group.str("artist")+" · "+t.count(group.num("count"))+" · "+group.str("id")).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }.toggleStyle(.checkbox).padding(.vertical,3)
                }.listStyle(.bordered)
                if !s.selectedGroups.isEmpty {
                    HStack {
                        Text(t("order")).font(.headline)
                        Spacer()
                        Button(t("clear")) { s.selectedGroups = []; s.clearPinned() }.buttonStyle(.borderless)
                    }
                    ScrollView {
                        VStack(spacing:6) {
                            ForEach(s.selectedGroups.indices,id:\.self) { i in
                                HStack {
                                    Text(verbatim:"\(i+1)  "+s.selectedGroups[i].str("name")).lineLimit(1)
                                    Spacer()
                                    Button { s.selectedGroups.swapAt(i-1,i); s.clearPinned() } label:{Image(systemName:"arrow.up")}.disabled(i==0).accessibilityLabel(t("up"))
                                    Button { s.selectedGroups.remove(at:i); s.clearPinned() } label:{Image(systemName:"xmark")}.accessibilityLabel(t("remove"))
                                }
                            }
                        }
                    }.frame(maxHeight:100)
                    Button(t("pin")) { s.pin() }.buttonStyle(.borderedProminent).keyboardShortcut(.return,modifiers:[.command])
                }
            }.frame(minWidth:225,idealWidth:290,maxWidth:400).padding(.trailing,13).disabled(s.running)
            VStack(alignment:.leading,spacing:12) {
                if s.selection.isEmpty {
                    ContentUnavailableView(t("pickMusic"),systemImage:"music.note.list",description:Text(t("pinHint")))
                } else {
                    if s.metrics.isEmpty {
                        ProgressView(t("checkingSelection")).controlSize(.small)
                    } else if s.metrics["selected"] == nil {
                        Text(t("reselect")).foregroundStyle(.orange)
                    } else {
                        Metrics(row:s.metrics)
                    }
                    if s.arguments.starts(with:["tracks","info"]) && !s.last.isEmpty {
                        ScrollView { Raw(row:s.last.obj("audio").isEmpty ? (s.last.rows().first ?? s.last) : s.last.obj("audio")) }.frame(maxHeight:90)
                    }
                    TracksView(rows:s.tracks,editable:true,notices:s.pinned.notices)
                    HStack {
                        Button(t("check")) { s.launch(["tracks","select","--selection",s.selection]) }
                        Spacer()
                        Button(t("write")) { s.page = "write" }.buttonStyle(.borderedProminent)
                    }.disabled(s.running)
                }
            }.padding(.leading,14).frame(minWidth:365,maxWidth:.infinity)
        }
    }
}
extension Dictionary where Key == String,Value == Any {
    var collectionKey:String { str("kind")+"."+str("id") }
}
struct ImportPage:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    @LocalState private var playlist = ""
    @LocalState private var title = ""
    @LocalState private var artist = ""
    @LocalState private var album = ""
    @LocalState private var best = false
    @LocalState private var cookies = ""
    var args:[String] {
        var a = ["import"]
        for (k,v) in [("playlist",playlist),("title",title),("artist",artist),("album",album),("cookies-from-browser",cookies)] where !v.isEmpty { a += ["--"+k,v] }
        if best { a.append("--best") }
        return a+["--",s.source]
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Label(t("drop"),systemImage:"square.and.arrow.down").font(.headline)
            HStack {
                TextField(t("source"),text:$s.source).textFieldStyle(.roundedBorder)
                Button(t("browse")) { if let url = pick(true,files:true) { s.source = url } }.keyboardShortcut("o")
            }
            TextField(t("addPlaylist"),text:$playlist)
            DisclosureGroup(t("urlOptions")) {
                VStack {
                    HStack { TextField(t("title"),text:$title); TextField(t("artist"),text:$artist); TextField(t("album"),text:$album) }
                    HStack { Toggle(t("best"),isOn:$best); TextField(t("browser"),text:$cookies) }
                }
            }
            HStack {
                Button(t("preview")) { s.launch(Array(args.dropLast(2))+["--dry-run","--",s.source]) }
                    .disabled(s.source.isEmpty)
                Button(t("register")) { s.launch(args) }.buttonStyle(.borderedProminent)
                    .disabled(s.arguments != Array(args.dropLast(2))+["--dry-run","--",s.source] || s.last.str("status") != "ok")
            }
        }.padding(15).background(.quaternary.opacity(0.55),in:RoundedRectangle(cornerRadius:13))
        .disabled(s.running)
        .dropDestination(for:URL.self) { urls,_ in
            guard !s.running,urls.count == 1,let url = urls.first else { return false }
            s.source = url.isFileURL ? url.path : url.absoluteString
            return true
        }
        if s.command == "import" { ResultView(row:s.last) }
        else { Text(t("importHint")).foregroundStyle(.secondary); Spacer() }
    }
}
struct SelectionBar:View {
    @EnvironmentObject var t:Words
    @EnvironmentObject var s:Session
    var body:some View {
        HStack {
            Label(t("selected")+" · "+(s.selectedCount.map(t.count) ?? "—"),systemImage:"music.note.list")
            Text(verbatim:s.tracks.first?.obj("collection").str("name") ?? "").lineLimit(1)
            Spacer()
            Button(t("library")) { s.page = "library" }
        }
    }
}
struct WritePage:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    var body:some View {
        let saved = s.config.str("output")
        let usesDefault = sameDirectory(s.folder,saved)
        let plan = s.approval.str("kind") == "choice" ? s.approval.obj("plan") : s.last
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Picker(t("device"),selection:$s.profile) {
                    Text(t("choose")).tag("")
                    ForEach(s.config.obj("profiles").keys.sorted(),id:\.self) { Text(verbatim:$0).tag($0) }
                }.frame(maxWidth:300)
                let p = s.config.obj("profiles").obj(s.profile)
                if p.isEmpty { Button(t("needDevice")) { s.page = "settings" } }
                else { Text(t("layout."+p.str("layout"))+" · "+t(p.str("order"))).foregroundStyle(.secondary) }
                Spacer()
                if s.recoveryAction == "prepare" {
                    Button(t("reprepare")) { s.reprepare() }.buttonStyle(.borderedProminent)
                } else if s.hasFiles {
                    Button(t("changePlan")) { s.discardPreparation() }
                } else {
                    Button(t("checkTracks")) { s.stage(preview:true) }
                        .buttonStyle(.borderedProminent).disabled(s.selection.isEmpty || p.isEmpty)
                }
            }
            SelectionBar()
            if s.hasFiles && s.recoveryAction.isEmpty {
                HStack {
                    Label(t("filesReady"),systemImage:"checkmark.circle")
                    Text(t.count(s.prepared.num("selected"))+" · "+t.duration(s.prepared["total_duration_seconds"]))
                    Text(t("fileTotal")+" "+exactBytes(s.prepared["file_bytes"]))
                    Text(t("convert")+" "+String(s.prepared.num("converted")))
                }.font(.headline).textSelection(.enabled)
            }
            if s.hasFiles || (s.command == "write" && !s.staging && !s.last.isEmpty) {
                HStack {
                    VStack(alignment:.leading,spacing:4) {
                        Text(t(usesDefault ? "destination":"once")).font(.caption).foregroundStyle(.secondary)
                        // Keep even an unbroken path from setting the minimum height
                        // of the entire split view during zero-width measurement.
                        ScrollView(.vertical) {
                            Text(verbatim:s.folder).font(.headline).textSelection(.enabled)
                                .frame(maxWidth:.infinity,alignment:.leading)
                        }.frame(height:44).help(s.folder)
                        #if EVALUATION_FIXTURES
                        .background(PlanViewportProbe())
                        #endif
                    }
                    Spacer()
                    if !usesDefault && !saved.isEmpty { Button(t("restore")) { s.folder = saved } }
                    Button(t("once")) { s.invalidatePreview(); if let p = pick() { s.folder = p } }
                    if s.hasFiles && s.recoveryAction != "prepare" {
                        Button(t(s.recoveryAction == "recheck" ? "checkAgain":"checkFolder")) { s.output(s.profile,s.folder,preview:true,seed:s.replaySeed) }
                            .buttonStyle(.borderedProminent).disabled(s.folder.isEmpty)
                    }
                }
            }
        }.disabled(s.running)
        Divider()
        if s.previewValid || s.approval.str("kind") == "choice" {
            WritePlan(plan:plan)
        } else if (s.staging && !s.last.isEmpty && s.last.str("status") != "ok") || showsWriteResult(command:s.command,last:s.last,arguments:s.arguments,folder:s.folder) {
            ResultView(row:s.last)
        } else if s.hasFiles {
            TracksView(rows:s.prepared.rows(),editable:false,notices:s.prepared.notices)
        } else if !s.tracks.isEmpty {
            TracksView(rows:s.tracks,editable:true,notices:s.pinned.notices)
        } else { ContentUnavailableView(t("pickMusic"),systemImage:"music.note.list",description:Text(t("pinHint"))) }
    }
}

struct WritePlan:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    let plan:Row
    func n(_ row:Row,_ key:String) -> String { (row[key] as? Int).map(String.init) ?? t("unknown") }
    var body:some View {
        let add = plan.obj("add"), choice = plan["choice_required"] as? Bool == true
        let pending = s.approval.str("kind") == "choice"
        let can = pending || s.canStartWrite(s.writeArguments(s.profile,s.folder,seed:plan.str("seed")))
        ScrollView {
            VStack(alignment:.leading,spacing:13) {
                if pending { Label(t("updated"),systemImage:"arrow.clockwise").foregroundStyle(.orange) }
                HStack(spacing:18) {
                    Label(t.count(plan.num("selected")),systemImage:"music.note.list")
                    if plan["new_recording_count"] as? Int == 0 { Label(t("noRecord")+" · 0 · "+t.duration(plan["recording_duration_seconds"]),systemImage:"checkmark.circle") }
                    else { Label(t("record")+" "+n(plan,"new_recording_count")+" · "+t.duration(plan["recording_duration_seconds"]),systemImage:"waveform") }
                    Spacer()
                    Text(t("layout."+plan.str("layout"))+" · "+t(plan.str("order")))
                }.font(.headline)
                if s.staging {
                    Text(t("convert")+" "+n(plan,"planned_conversions")+" · "+t("laterFolder"))
                    Button(t("stage")) { s.stage(preview:false) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!s.canStartWrite(s.stageArguments(plan.str("seed"))))
                } else if choice {
                    Text(t.safe("eraseQuestion")).font(.headline).fixedSize(horizontal:false,vertical:true)
                }
                ForEach(s.staging ? [] : (choice ? ["add","empty"] : ["add"]),id:\.self) { key in
                    let option = plan.obj(key), erase = key == "empty"
                    HStack(spacing:16) {
                        VStack(alignment:.leading,spacing:5) {
                            Text(t.safe(erase ? "removeInside":"keepInside")).fontWeight(.medium)
                            if !erase { Text(t("verified")+" "+n(add,"existing")) }
                            Text(t(erase ? "writeTotal":"new")+" "+n(option,"new"))
                            CapacityView(row:option)
                            if !option.str("reason").isEmpty { Text(t.reason(option.str("reason"))).foregroundStyle(.orange) }
                        }
                        Spacer()
                        Button(t.safe(choice ? key : "startWrite"),role:erase ? .destructive:nil) { s.chooseWrite(key) }
                            .buttonStyle(.borderedProminent).tint(erase ? .red:.accentColor)
                            .disabled(!can || option["allowed"] as? Bool != true)
                    }.padding(12).background(.quaternary.opacity(0.45),in:RoundedRectangle(cornerRadius:12))
                }
                HStack {
                    Button(t.safe("cancel")) { if pending { s.stop() } else { s.invalidatePreview(); s.last = ["status":"cancelled","requested_destination":s.staging ? "" : s.folder] } }
                    Spacer()
                    Text(t("separateApproval")).font(.caption).foregroundStyle(.secondary)
                }
                DisclosureGroup(t("breakdown")) {
                    LazyVStack(alignment:.leading,spacing:8) {
                        ForEach(plan["examples"] as? [String] ?? [],id:\.self) { Text(verbatim:$0).font(.body.monospaced()).textSelection(.enabled) }
                        Divider()
                        ForEach(plan.rows(),id:\.position) { item in
                            HStack {
                                Text(verbatim:String(item.num("write_ordinal"))+"  "+item.str("title"))
                                Text(t.reason(item.str("reason")))
                                Spacer()
                                Text(verbatim:item.obj("input_audio").str("codec").uppercased()+" → "+item.obj("output_audio").str("codec").uppercased())
                                Text(t(item.str("format_reason")))
                                if item.str("state") == "existing" { Text(t("existing")) }
                            }
                        }
                    }.padding(.top,8)
                }
            }.padding(.trailing,8)
        }
    }
}
struct DiagnosticPage:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    @LocalState private var path = ""
    var body:some View {
        Text(t("diagnoseHint"))
        HStack {
            Button(t("browse")) { if let value = pick() { path = value } }
            Text(verbatim:path).lineLimit(2).truncationMode(.middle)
            Spacer()
            Button(t("analyze")) { s.launch(["orphans","--",path]) }.disabled(path.isEmpty).buttonStyle(.borderedProminent)
        }.disabled(s.running)
        if s.command == "orphans",s.last.str("status") == "ok" {
            Text(t("busy")+" \(s.last.num("busy"))   ·   "+t("candidates")+" \(s.last.rows("candidates").count)")
            DisclosureGroup(t("held")) { Raw(row:s.last.obj("held")) }
            List(s.last.rows("candidates"),id:\.position) { row in
                DisclosureGroup(t(row.str("reason"))+"  "+row.str("path")+"  "+bytesText(row["bytes"])) { Raw(row:row) }
            }
        } else { Spacer() }
    }
}
struct HistoryPage:View {
    private struct Entry:Identifiable {
        let id:String
        let row:Row
    }
    @LocalState private var opened:Row?
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    var body:some View {
        let jobEntries = s.jobList.enumerated().map { i, job in
            let key = job.str("job_id")
            return Entry(id:key.isEmpty ? "job.\(i)" : "job.\(key).\(i)",row:job)
        }
        let runEntries = s.history.enumerated().map { i, row in
            let key = row.str("run_id")
            return Entry(id:key.isEmpty ? "run.\(i)" : "run.\(key).\(i)",row:row)
        }
        HStack {
            Text(t("historyHint"))
            Spacer()
            Button(t("loadJobs")) { s.launch(["config","jobs"]) }.disabled(s.running)
        }
        List {
            Section {
                ForEach(jobEntries) { entry in
                    let job = entry.row
                    let finished = job["finished"] as? Bool == true
                    HStack {
                        Text(t(job.str("phase") == "ready" ? "stage":job.str("command"))+" · "+t(finished ? "ok":"unconfirmed"))
                            .help(job.str("job_id"))
                        if job["written"] != nil {
                            Text(t("deleted")+" "+String(job.num("deleted")))
                            Text(t("written")+" "+String(job.num("written")))
                        }
                        if job.str("phase") != "ready", let count = job["confirmed"] as? Int { Text(t("verified")+" \(count)") }
                        if let count = job["unconfirmed"] as? Int {
                            Text(t("unverified")+" \(count)").foregroundStyle(.orange)
                                .help((job["unconfirmed_paths"] as? [String] ?? []).joined(separator:"\n"))
                        }
                        Button(t("details")) {
                            var detail = job
                            detail["run_id"] = job.str("job_id")
                            detail["status"] = finished ? "ok" : "unconfirmed"
                            opened = detail
                        }.buttonStyle(.borderless).accessibilityIdentifier("jobs.details."+job.str("job_id"))
                        Text(Date(timeIntervalSince1970:TimeInterval(job.num("date"))),style:.date)
                        Text(verbatim:job.str("folder")+job.str("volume")).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if !finished && job["storage_matches"] as? Bool == false { Text(t("reconnect")) }
                        else {
                            Button(t("reselect")) {
                                s.clearPinned(); s.selectedGroups = []; s.returning = job
                                s.launch(["tracks","select","--selection",job.str("selection_id")]); s.page = "library"
                            }.accessibilityIdentifier("jobs.reselect."+job.str("job_id"))
                        }
                    }.disabled(s.running)
                }
            }
            Section {
                ForEach(runEntries) { entry in
                    let row = entry.row
                    let notices = row.rows("gui_warnings")
                    HStack {
                        Text(t(row.str("command"))+" · "+t(row.str("status"))+" · "+row.str("run_id")).lineLimit(1).textSelection(.enabled)
                        Spacer()
                        Button(t("details")) { opened = row }.buttonStyle(.borderless)
                            .accessibilityIdentifier("history.details."+row.str("run_id"))
                        if !notices.isEmpty {
                            Button { opened = row } label: {
                                Label(t("warnings")+" \(notices.count)",systemImage:"exclamationmark.triangle")
                            }.accessibilityIdentifier("history.warnings."+row.str("run_id"))
                        }
                    }
                }
            }
        }
        .sheet(isPresented:Binding(get:{ opened != nil },set:{ if !$0 { opened = nil } })) {
            if let row = opened {
                VStack(alignment:.leading) {
                    Text(t(row.str("command"))+" · "+t(row.str("status"))).font(.title2.bold())
                    Text(verbatim:row.str("run_id")).font(.caption.monospaced()).textSelection(.enabled)
                    ResultView(row:row)
                    HStack { Spacer(); Button(t("close")) { opened = nil }.keyboardShortcut(.cancelAction) }
                }.frame(width:765,height:535).padding(20)
            }
        }
    }
}
