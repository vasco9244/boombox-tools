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
                    Metrics(row:s.pinned)
                    if s.arguments.starts(with:["tracks","info"]) && !s.last.isEmpty {
                        ScrollView { Raw(row:s.last.obj("audio").isEmpty ? (s.last.rows().first ?? s.last) : s.last.obj("audio")) }.frame(maxHeight:90)
                    }
                    TracksView(rows:s.tracks,editable:true,notices:s.pinned.notices)
                    HStack {
                        Button(t("check")) { s.launch(["tracks","select","--selection",s.selection]) }
                        Spacer()
                        Button(t("prepare")) { s.page = "prepare" }
                        Button(t("folder")) { s.page = "folder" }.buttonStyle(.borderedProminent)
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
struct PreparePage:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    @LocalState private var mode = "normal"
    @LocalState private var seconds = 10
    var args:[String] {
        if !s.resume.isEmpty { return ["prepare","--resume",s.resume] }
        let extra = mode == "test" ? ["--test",String(seconds)] : (mode == "rerecord" ? ["--rerecord"] : [])
        return ["prepare","--selection",s.selection]+s.positions+extra
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            if !s.resume.isEmpty {
                Text(t("resume")+" "+s.resume)
                Button(t("clear")) { s.resume = "" }
            } else {
                Text(t("prepareHint"))
                Picker("",selection:$mode) {
                    ForEach(["normal","test","rerecord"],id:\.self) { Text(t($0)).tag($0) }
                }.pickerStyle(.segmented)
                if mode == "test" { Stepper(t("seconds")+" \(seconds)",value:$seconds,in:1...60) }
                if mode != "normal" { Text(t("markHint")).foregroundStyle(.secondary) }
                SelectionBar()
            }
            HStack {
                Button(t("preview")) { s.launch(args+["--dry-run"]) }
                Button(t("begin")) { s.launch(args) }.buttonStyle(.borderedProminent)
                    .disabled(s.arguments != args+["--dry-run"] || s.last.str("status") != "ok")
            }.disabled(s.resume.isEmpty && (s.selection.isEmpty || (mode == "rerecord" && s.marked.isEmpty) || (mode == "test" && s.marked.count != 1)))
        }.disabled(s.running)
        if s.command == "prepare" { ResultView(row:s.last) }
        else if !s.pinned.isEmpty { Metrics(row:s.pinned); TracksView(rows:s.tracks,editable:true,notices:s.pinned.notices) }
        else { Spacer() }
    }
}
struct SelectionBar:View {
    @EnvironmentObject var t:Words
    @EnvironmentObject var s:Session
    var body:some View {
        HStack {
            Label(t("selected")+" · "+t.count(s.marked.isEmpty ? s.tracks.count:s.marked.count),systemImage:"music.note.list")
            Text(verbatim:s.tracks.first?.obj("collection").str("name") ?? "").lineLimit(1)
            Spacer()
            Button(t("library")) { s.page = "library" }
        }
    }
}
struct WritePage:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    let replace:Bool
    var path:String { replace ? s.volume : s.folder }
    func run(_ preview:Bool) {
        s.output(s.profile,path,replace:replace,preview:preview,seed:preview ? s.replaySeed : s.last.str("seed"))
    }
    var planned:Bool {
        s.canStartWrite(s.writeArguments(s.profile,path,replace:replace,seed:s.last.str("seed")))
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            SelectionBar()
            HStack {
                Picker(t("device"),selection:$s.profile) {
                    Text(t("default")+" · "+s.config.str("default_profile")).tag("")
                    ForEach(s.config.obj("profiles").keys.sorted(),id:\.self) { Text(verbatim:$0).tag($0) }
                }
                Button(t("settings")) { s.page = "settings" }
            }
            if !s.replaySeed.isEmpty { Button(t("newOrder")) { s.replaySeed = "" } }
            if replace {
                Label(t.safe("eraseWarning"),systemImage:"exclamationmark.triangle.fill").foregroundStyle(.red)
                MediaPicker()
            } else {
                Label(t("folderHint"),systemImage:"folder.badge.plus")
                HStack {
                    Text(verbatim:s.folder.isEmpty ? t("noFolder"):s.folder).truncationMode(.middle).lineLimit(2).textSelection(.enabled)
                    Spacer()
                    Button(t("browse")) { s.invalidatePreview(); if let url = pick() { s.folder = url } }
                }
            }
            HStack {
                Button(t("preview")) { run(true) }
                Button(t("begin")) { run(false) }.buttonStyle(.borderedProminent).disabled(!planned).accessibilityIdentifier("write.begin")
                if replace { Text(t("separateApproval")).font(.caption).foregroundStyle(.secondary) }
            }.disabled(path.isEmpty || s.selection.isEmpty)
        }.disabled(s.running)
        if s.command == "write" && s.arguments.contains(replace ? "--volume":"--output") { ResultView(row:s.last) }
        else if !s.pinned.isEmpty { Metrics(row:s.pinned); TracksView(rows:s.tracks,editable:true,notices:s.pinned.notices) }
        else { Spacer() }
    }
}
struct MediaPicker:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    var body:some View {
        HStack {
            Picker(t("volume"),selection:$s.volume) {
                Text(t("selectVolume")).tag("")
                ForEach(s.volumes,id:\.diskID) { d in
                    Text(verbatim:d.str("volume")+" · "+bytesText(d["capacity"])+" · "+d.str("uuid")).tag(d.str("volume"))
                }
            }
            Button(t("refresh")) { s.launch(["config","media"]) }
        }
    }
}
extension Dictionary where Key == String,Value == Any {
    var diskID:String { str("uuid") }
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
    @LocalState private var opened:Row?
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    var body:some View {
        HStack {
            Text(t("historyHint"))
            Spacer()
            Button(t("loadJobs")) { s.launch(["config","jobs"]) }.disabled(s.running)
        }
        List {
            ForEach(s.jobList.indices,id:\.self) { i in
                let job = s.jobList[i]
                let finished = job["finished"] as? Bool == true
                HStack {
                    Text(t(job.str("command"))+" · "+t(finished ? "ok":"unconfirmed"))
                    if let count = job["confirmed"] as? Int { Text(t("verified")+" \(count)") }
                    Text(Date(timeIntervalSince1970:TimeInterval(job.num("date"))),style:.date)
                    Text(verbatim:job.str("folder")+job.str("volume")).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if !finished && job["storage_matches"] as? Bool == false { Text(t("reconnect")) }
                    else if !finished && job.str("command") == "prepare" {
                        Button(t("resume")) { s.resume = job.str("job_id"); s.page = "prepare" }
                    } else {
                        Button(t("reselect")) {
                            s.clearPinned(); s.selectedGroups = []; s.returning = job
                            s.launch(["tracks","select","--selection",job.str("selection_id")]); s.page = "library"
                        }.accessibilityIdentifier("jobs.reselect."+job.str("job_id"))
                    }
                }.disabled(s.running)
            }
            ForEach(s.history.indices,id:\.self) { i in
                let row = s.history[i]
                let notices = row.rows("gui_warnings")
                HStack {
                    DisclosureGroup(t(row.str("command"))+" · "+t(row.str("status"))+" · "+row.str("run_id")) { Raw(row:row) }
                    if !notices.isEmpty {
                        Button { opened = row } label: {
                            Label(t("warnings")+" \(notices.count)",systemImage:"exclamationmark.triangle")
                        }.accessibilityIdentifier("history.warnings."+row.str("run_id"))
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
