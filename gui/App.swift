import SwiftUI
import AppKit

@main struct Boombox:App {
    @StateObject private var session = Session()
    @StateObject private var words = Words()
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    var body:some Scene {
        Window(synthetic ? "Boombox Tools · Synthetic" : "Boombox Tools",id:"workspace") {
            Workspace().environmentObject(session).environmentObject(words)
                .frame(minWidth:925,minHeight:620)
                .task {
                    delegate.session = session
                    guard !session.ready,!session.running else { return }
                    #if EVALUATION_FIXTURES
                    if let driver = ProcessInfo.processInfo.environment["BB_GUI_TEST"] {
                        await drive(session,driver,words)
                        return
                    }
                    guard ProcessInfo.processInfo.environment["BOOMBOX_FIXTURE"]?.hasPrefix("/") == true else {
                        session.last = ["status":"failed","reason":"fixture"]; return
                    }
                    #endif
                    session.boot()
                }
        }.defaultSize(width:1170,height:770)
        .commands {
            CommandGroup(replacing:.appSettings) {
                Button(words("settings")) { session.page = "settings" }.disabled(session.running || session.setup).keyboardShortcut(",")
            }
            CommandMenu(words("workspace")) {
                ForEach(pages.indices,id:\.self) { index in
                    Button(words(pages[index].0)) { session.page = pages[index].0 }.disabled(session.running || session.setup)
                        .keyboardShortcut(KeyEquivalent(Character(String(index+1))))
                }
                #if EVALUATION_FIXTURES
                Button("Save test snapshot") { captureReview(session,words) }
                    .keyboardShortcut("s",modifiers:[.command,.shift])
                #endif
                Divider()
                Button(words("cancel")) { session.stop() }.keyboardShortcut(".").disabled(!session.running)
            }
        }
    }
}
@MainActor final class Delegate:NSObject,NSApplicationDelegate {
    weak var session:Session?
    func applicationShouldHandleReopen(_ sender:NSApplication, hasVisibleWindows:Bool) -> Bool {
        guard let window = sender.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }) else { return true }
        if window.isMiniaturized { window.deminiaturize(nil) }
        sender.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
        window.attachedSheet?.makeKeyAndOrderFront(nil)
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        guard let session else { return .terminateNow }
        if session.running { session.stop() }
        Task {
            while session.running { try? await Task.sleep(nanoseconds:100_000_000) }
            await session.finishSession()
            sender.reply(toApplicationShouldTerminate:true)
        }
        return .terminateLater
    }
}
let pages = [("import","square.and.arrow.down"),("library","music.note.list"),("write","externaldrive"),
             ("orphans","magnifyingglass"),("history","clock.arrow.circlepath"),("settings","gearshape")]
struct Workspace:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    @LocalState private var details = false
    var body:some View {
        NavigationSplitView {
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:10) {
                    if let image = NSImage(contentsOf:Bundle.main.resourceURL!.appendingPathComponent("Mark.png")) {
                        Image(nsImage:image).resizable().scaledToFit().frame(width:49,height:49).accessibilityHidden(true)
                    }
                    VStack(alignment:.leading,spacing:4) {
                        Text(verbatim:"Boombox Tools").font(.headline)
                        Text(verbatim:edition).font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.horizontal,15).padding(.vertical,16)
                ScrollView {
                    VStack(spacing:4) {
                        ForEach(pages.indices,id:\.self) { i in
                            if i == 3 { Divider().padding(.vertical,6) }
                            let active = s.page == pages[i].0
                            Button { s.page = pages[i].0 } label:{
                                HStack(spacing:9) {
                                    Image(systemName:pages[i].1).frame(width:19)
                                    Text(t(pages[i].0)).lineLimit(2).multilineTextAlignment(.leading)
                                    Spacer(minLength:0)
                                }.padding(.vertical,9).padding(.horizontal,10)
                                    .foregroundStyle(active ? Color.white : Color.primary)
                                    .background(active ? Color.accentColor : Color.clear,in:RoundedRectangle(cornerRadius:9))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(s.running).accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }.padding(.horizontal,10)
                }
                VStack(alignment:.leading,spacing:8) {
                    if synthetic { Label(t("synthetic"),systemImage:"testtube.2").foregroundStyle(.orange) }
                    Text(t("selected")+" · "+(s.selectedCount.map(t.count) ?? "—")).font(.callout)
                    if !s.tracks.isEmpty {
                        Text(s.tracks[0].obj("collection").str("name")).lineLimit(2).foregroundStyle(.secondary)
                    }
                }.padding(16)
            }.navigationSplitViewColumnWidth(min:194,ideal:220,max:285)
        } detail: {
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    Text(t(s.page)).font(.largeTitle.bold())
                    Spacer()
                    if s.page != "settings" {
                        Button { s.page = "settings" } label:{ Image(systemName:"gearshape") }.disabled(s.running).help(t("settings")).accessibilityLabel(t("settings"))
                    }
                }
                if !s.ready {
                    if s.running { ProgressView() }
                    else { Label(t(s.last.str("reason") == "fixture" ? "fixture":"unconfirmed"),systemImage:"exclamationmark.triangle") }
                    Spacer()
                } else {
                    switch s.page {
                    case "library": LibraryPage()
                    case "import": ImportPage()
                    case "write": WritePage()
                    case "orphans": DiagnosticPage()
                    case "history": HistoryPage()
                    default: SettingsPage()
                    }
                }
                Divider()
                if s.cleanupPending { Text(t.safe("cleanupPending")).foregroundStyle(.orange) }
                if s.running { ActivityBar() }
                else {
                    HStack {
                        let ok = s.last.str("status") == "ok"
                        Label(t(s.last.str("status")),systemImage:ok ? "checkmark.circle.fill":"exclamationmark.triangle.fill")
                            .foregroundStyle(ok ? Color.green : Color.orange)
                        if !s.warnings.isEmpty { Text(t("warnings")+" \(s.warnings.count)") }
                        Text(t(s.command)).lineLimit(1)
                        if !ok { Text(t.recovery(s.last)).lineLimit(2) }
                        Spacer()
                        Text(t.duration(s.elapsed)).monospacedDigit().foregroundStyle(.secondary)
                        Button(t("details")) { details = true }
                    }
                }
            }.padding(21)
            .navigationTitle(t(s.page))
        }
        .disabled(s.approval.str("kind") == "choice" && s.page != "write")
        .sheet(isPresented:Binding(get:{s.setup},set:{_ in}),onDismiss:{
            // AppKit can deny termination while a modal sheet is still attached.
            if s.abandoningSetup {
                // AppKit waits for the deferred termination reply in a nested loop.
                // Enter it from a run-loop timer, outside the main dispatch queue
                // needed by the CLI cleanup task and its completion handler.
                NSApp.perform(#selector(NSApplication.terminate(_:)), with:nil, afterDelay:0)
            }
        }) {
            DestinationSetup().interactiveDismissDisabled()
        }
        .sheet(isPresented:Binding(get:{s.approval.str("kind") == "record"},set:{_ in})) {
            ApprovalPage().interactiveDismissDisabled()
        }
        .sheet(isPresented:$details) {
            VStack(alignment:.leading) {
                Text(t("details")).font(.title2.bold())
                ResultView(row:s.last)
                ScrollView { Text(verbatim:s.diagnostics).textSelection(.enabled).font(.caption.monospaced()) }.frame(maxHeight:90)
                if !s.warnings.isEmpty { ScrollView { ForEach(s.warnings.indices,id:\.self) { i in Raw(row:s.warnings[i]) } }.frame(maxHeight:70) }
                Button(t("close")) { details = false }.keyboardShortcut(.cancelAction)
            }.frame(width:760,height:525).padding(20)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didUnmountNotification)) { event in
            s.storageRemoved(event.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL)
        }
        .onChange(of:s.ready) {
            if s.ready && (!synthetic || ProcessInfo.processInfo.environment["BB_GUI_TEST"] == nil) { s.launch(["config","show"]) }
        }
    }
}

func pick(_ directory:Bool = true,files:Bool = false) -> String? {
    let open = NSOpenPanel()
    open.canChooseDirectories = directory; open.canChooseFiles = files
    open.allowsMultipleSelection = false; open.canCreateDirectories = directory
    return open.runModal() == .OK ? open.url?.path : nil
}
func bytesText(_ value:Any?) -> String {
    guard let n = value as? Int64 else { return "—" }
    return ByteCountFormatter.string(fromByteCount:n,countStyle:.file)
}
extension Words {
    func recovery(_ row:Row) -> String {
        let reason = row.str("reason")
        if ["preparation.changed","preparation.unavailable","capacity.unknown","capacity.insufficient","output.unconfirmed","output.changed"].contains(reason) { return self(reason) }
        if row["gui_declined_recording"] as? Bool == true { return self("recordDeclined") }
        if row["media_state"] != nil && row.str("status") != "ok" { return self("partialMedia") }
        if reason == "preview.changed" { return self(reason) }
        if reason == "dependency.missing" { return row.str("tool") + " · " + self(reason) }
        if reason == "preparation.blocked" || reason.hasPrefix("cache.") || reason == "volume.changed" { return self("reconnect") }
        if reason.hasPrefix("selection.") { return self("reselect") }
        if reason.hasPrefix("output.") || reason.hasPrefix("media.") { return self("recheck") }
        if row.str("status") == "cancelled" { return self("checkHistory") }
        return self("trouble")
    }
}
struct ActivityBar:View {
    @EnvironmentObject var s:Session
    @EnvironmentObject var t:Words
    var body:some View {
        let p = s.progress
        TimelineView(.periodic(from:.now,by:1)) { tick in
            HStack {
                VStack(alignment:.leading,spacing:6) {
                    HStack {
                        Text(t(s.command)+" · "+t(p.str("stage"))).bold()
                        if p.num("ordinal") > 0 { Text("#\(p.num("ordinal")) "+p.str("title")).lineLimit(1) }
                        Spacer()
                        Text(t("elapsed")+" "+t.duration(s.duration(at:tick.date)))
                        Text(t("remaining")+" "+t.duration(p["remaining_seconds"]))
                    }
                    HStack {
                        if let n = p["completed"] as? Double,let total = p["total"] as? Double,total > 0 {
                            ProgressView(value:n,total:total).accessibilityLabel(t("progress"))
                            if p.str("unit") == "bytes" { Text(bytesText(p["completed"])+" / "+bytesText(p["total"])) }
                            if p.str("unit") == "seconds" { Text(t.duration(n)+" / "+t.duration(total)) }
                        } else { ProgressView().controlSize(.small) }
                        if !s.trackProgress.isEmpty { Text("\(s.trackProgress.num("completed")) / "+t.count(s.trackProgress.num("total"))) }
                    }
                }.monospacedDigit()
                Button(t("cancel")) { s.stop() }.disabled(s.interrupted)
            }
        }
    }
}

// Select the SwiftUI property wrapper on Command Line Tools without SwiftUIMacros.
typealias LocalState<Value> = SwiftUI.State<Value>
