import SwiftUI

@MainActor final class Session:ObservableObject {
    @Published var running = false; @Published var ready = false; @Published var interrupted = false
    @Published var last = Row(); @Published var progress = Row(); @Published var approval = Row(); @Published var capabilities = Row()
    @Published var command = ""; @Published var diagnostics = ""; @Published var token = ""; @Published var selection = ""; @Published var page = "library"
    @Published var config = Row(); @Published var volumes = [Row](); @Published var groups = [Row](); @Published var tracks = [Row]()
    @Published var history = [Row]()
    @Published var started = Date()
    @Published var pinned = Row()
    @Published var jobList = [Row]()
    @Published var albums = true
    @Published var selectedGroups = [Row]()
    @Published var marked = Set<Int>()
    @Published var profile = ""
    @Published var volume = ""
    @Published var folder = ""
    @Published var source = ""
    @Published var latestGate = ""
    @Published var work = ""
    @Published var recordings = ""
    @Published var legacy = false
    @Published var resume = ""
    @Published var trackProgress = Row()
    @Published var elapsed = 0.0
    @Published var warnings = [Row]()
    private var waiting:Date?
    private var paused = 0.0
    var returning:Row?
    @Published var replaySeed = ""
    var pipe:Companion?
    var busy:Bool { pipe != nil }
    var arguments = [String]()
    var eventObserver:((Row)->Void)?
    var onFinish:((Row,Int32)->Void)?
    func boot() { launch(["--capabilities"]) }
    func stop() {
        interrupted = true
        approval = [:]; token = ""
        pipe?.cancel()
    }
    func confirm(_ input:String) {
        let request = approval
        guard !request.isEmpty,!interrupted else { return }
        let expected = request.str("kind") == "erase" ? request.obj("plan").obj("volume").str("volume") : "yes"
        guard !expected.isEmpty, input.utf8.elementsEqual(expected.utf8) else { return }
        if let waiting { paused += Date().timeIntervalSince(waiting); self.waiting = nil }
        latestGate = request.str("kind")
        approval = [:]; token = ""
        pipe?.answer(request,input)
    }

    func launch(_ args:[String]) {
        guard !busy, let name = args.first, ready || name == "--capabilities" else { return }
        let client = Companion()
        pipe = client
        running = true; started = Date(); command = name; interrupted = false
        last = [:]; progress = [:]; approval = [:]; token = ""; diagnostics = ""
        arguments = args
        trackProgress = [:]; warnings = []; paused = 0; waiting = nil; latestGate = ""
        if args.starts(with:["config","media"]) { volumes = []; volume = "" }
        var launchArgs = args
        if name != "--capabilities" {
            let index = launchArgs.firstIndex(of:"--") ?? launchArgs.endIndex
            let live = ["write","prepare"].contains(name) && !args.contains("--dry-run")
            launchArgs.insert(contentsOf:live ? ["--events","--approval-events"] : ["--events"],at:index)
        }
        client.run(launchArgs,onEvent:{ [weak self] event in
            guard let self,self.pipe === client else { return }
            self.eventObserver?(event)
            switch event.str("type") {
            case "approval" where !self.interrupted:
                let plan = event.obj("plan"), kind = event.str("kind")
                if kind != "record" {
                    let flag = kind == "erase" ? "--volume" : "--output"
                    let actual = kind == "erase" ? plan.obj("volume").str("volume") : plan.str("destination")
                    guard let i = args.firstIndex(of:flag),i+1 < args.count, args[i+1].utf8.elementsEqual(actual.utf8) else {
                        self.stop(); return
                    }
                }
                self.waiting = Date(); self.token = ""; self.approval = event
            case "progress":
                self.progress = event
                if event.str("unit") == "tracks" { self.trackProgress = event }
            case "warning": self.warnings.append(event)
            default: break
            }
        },done:{ [weak self] reply,tail,status in
            guard let self,self.pipe === client else { return }
            self.approval = [:]; self.token = ""; self.diagnostics = tail
            self.elapsed = self.duration(at:Date())
            self.pipe = nil; self.running = false
            var checked = reply
            if name == "write", !args.contains("--dry-run"), let row = reply,row.str("status") == "ok" {
                let replace = args.contains("--volume")
                if self.latestGate != (replace ? "erase" : "folder") || row.num("verified") == 0 ||
                    row.num("verified") != row.num("selected") || row.rows().count != row.num("selected") ||
                    !row.rows().allSatisfy({ ["saved_verified","existing_verified"].contains($0.str("state")) }) ||
                    (replace && row.str("media_state") != "verified") { checked = nil }
            }
            self.last = checked ?? ["status":"unconfirmed","command":name]
            defer { self.returning = nil }
            if self.last.str("status") == "ok" {
                switch name {
                case "--capabilities": self.ready = true; self.capabilities = self.last
                case "config":
                    if self.last["configuration"] != nil {
                        self.config = self.last.obj("configuration")
                        if self.config.obj("profiles")[self.profile] == nil { self.profile = "" }
                    }
                    if let path = self.last["work"] as? String { self.work = path; self.recordings = self.last.str("recordings") }
                    if let legacy = self.last["migration_pending"] as? Bool { self.legacy = legacy }
                    if args.starts(with:["config","jobs"]) { self.jobList = self.last.rows("jobs") }
                    if self.last["available"] != nil { self.volumes = self.last.rows("available") }
                case "tracks":
                    if args.starts(with:["tracks","list"]) { self.groups = self.last.rows("collections") }
                    if args.starts(with:["tracks","select"]) {
                        self.pinned = self.last; self.marked = []; self.resume = ""
                        self.selection = self.last.str("selection_id")
                        self.tracks = self.last.rows()
                        if let job = self.returning {
                            self.replaySeed = job.str("seed")
                            self.profile = job.str("profile")
                            self.folder = job.str("folder")
                            self.volume = ""
                        }
                    }
                default: break
                }
            }
            if name != "--capabilities" {
                self.history.insert(self.last,at:0)
                if self.history.count > 30 { self.history.removeLast() }
            }
            self.onFinish?(self.last,status)
        })
    }
    func duration(at date:Date) -> Double { max(0,(waiting ?? date).timeIntervalSince(started)-paused) }
    func clearPinned() { replaySeed = ""; selection = ""; pinned = [:]; tracks = []; marked = []; resume = "" }
    var positions:[String] { marked.isEmpty ? [] : ["--items",marked.sorted().map(String.init).joined(separator:",")] }
    func pin() {
        guard !selectedGroups.isEmpty else { return }
        launch(["tracks","select"] + selectedGroups.flatMap { ["--"+$0.str("kind")+"-id",$0.str("id")] })
    }
    func output(_ profile:String,_ path:String,replace:Bool,preview:Bool,seed:String = "") {
        guard !path.isEmpty,!selection.isEmpty else { return }
        var args = ["write","--selection",selection,replace ? "--volume" : "--output",path] + positions
        if !profile.isEmpty { args += ["--profile",profile] }
        if !seed.isEmpty { args += ["--seed",seed] }
        launch(args + (preview ? ["--dry-run"] : []))
    }
}
