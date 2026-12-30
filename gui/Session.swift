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
    @Published var marked = Set<Int>() { didSet { if oldValue != marked { invalidatePreview() } } }
    @Published var profile = "" { didSet { if profile != oldValue { invalidatePreview() } } }
    @Published var volume = "" { didSet { if !volume.utf8.elementsEqual(oldValue.utf8) { invalidatePreview() } } }
    @Published var folder = "" { didSet { if !folder.utf8.elementsEqual(oldValue.utf8) { invalidatePreview() } } }
    private var generation = 0
    @Published private(set) var previewValid = false
    func invalidatePreview() {
        generation &+= 1
        previewValid = false
    }
    func storageRemoved(_ url:URL?) {
        let removedDisk = url == nil || url?.path == "/Volumes/"+volume
        let removedFolder = url.map { folder == $0.path || folder.hasPrefix($0.path+"/") } ?? true
        guard removedDisk || removedFolder else { return }
        if removedDisk { volume = "" }
        if removedFolder { invalidatePreview() }
        if command == "write", running, arguments.count >= 5,
           arguments[3] == "--volume" ? removedDisk : removedFolder { stop() }
    }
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
    @Published var replaySeed = "" { didSet { if replaySeed != oldValue { invalidatePreview() } } }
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
        let writing = name == "write"
        let preview = writing && args.last == "--dry-run"
        if writing && !preview && !canStartWrite(args) { return }
        let expectedVolume = writing && !preview ? last.obj("volume").str("uuid") : ""
        invalidatePreview()
        let requestGeneration = generation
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
                let plan = event.obj("plan")
                if writing && (!self.matchesTarget(plan, args) ||
                    (!expectedVolume.isEmpty && plan.obj("volume").str("uuid") != expectedVolume)) {
                    self.stop(); return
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
            if preview, let row = reply, row.str("status") == "ok" {
                if requestGeneration == self.generation && self.matchesTarget(row,args) {
                    self.previewValid = true
                } else {
                    checked = ["status":"unconfirmed","reason":"preview.changed","command":name,"run_id":row.str("run_id")]
                }
            }
            if writing && !preview, let row = reply,row.str("status") == "ok" {
                let replace = args[3] == "--volume"
                if !self.matchesTarget(row,args) || (!expectedVolume.isEmpty && row.obj("volume").str("uuid") != expectedVolume) ||
                    self.latestGate != (replace ? "erase" : "folder") || row.num("verified") == 0 ||
                    row.num("verified") != row.num("selected") || row.rows().count != row.num("selected") ||
                    !row.rows().allSatisfy({ ["saved_verified","existing_verified"].contains($0.str("state")) }) ||
                    (replace && row.str("media_state") != "verified") { checked = nil }
            }
            if name == "tracks", args.starts(with:["tracks","select"]), let row=reply, row.str("status")=="ok" {
                let indices = row.rows().map { $0.num("ordinal") }
                if indices.isEmpty || indices.contains(where:{$0 <= 0}) || Set(indices).count != indices.count ||
                    row.str("selection_id").isEmpty { checked = nil }
            }
            var snapshot = checked ?? ["status":"unconfirmed","command":name]
            if !self.warnings.isEmpty {
                snapshot["gui_warnings"] = self.warnings
                if snapshot["run_id"] == nil { snapshot["run_id"] = self.warnings.first?.str("run_id") }
            }
            self.last = snapshot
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
    // Checkboxes identify original occurrences. Only the pinned array (never
    // its sorted presentation) defines the one-based --items namespace.
    func itemArguments(for originals:Set<Int>) -> [String] {
        guard !originals.isEmpty else { return [] }
        let numbers = tracks.enumerated().compactMap { index,row in
            originals.contains(row.num("ordinal")) ? String(index+1) : nil
        }
        // An invalid subset must never fall back to all tracks.
        return ["--items",numbers.count == originals.count ? numbers.joined(separator:",") : ""]
    }
    var positions:[String] { itemArguments(for:marked) }
    func info(_ original:Int) {
        let items = itemArguments(for:[original])
        guard items.last != "" else { return }
        launch(["tracks","info","--selection",selection]+items)
    }
    func pin() {
        guard !selectedGroups.isEmpty else { return }
        launch(["tracks","select"] + selectedGroups.flatMap { ["--"+$0.str("kind")+"-id",$0.str("id")] })
    }
    func writeArguments(_ profile:String,_ path:String,replace:Bool,seed:String) -> [String] {
        var args = ["write","--selection",selection,replace ? "--volume" : "--output",path] + positions
        if !profile.isEmpty { args += ["--profile",profile] }
        if !seed.isEmpty { args += ["--seed",seed] }
        return args
    }
    private func matchesTarget(_ plan:Row,_ args:[String]) -> Bool {
        guard args.count >= 5, args[1] == "--selection", !args[4].isEmpty else { return false }
        let target = args[4], dest = plan.str("destination"), disk = plan.obj("volume")
        switch args[3] {
        case "--output":
            return plan.str("mode") == "folder" && dest.utf8.elementsEqual(target.utf8)
                && (plan["volume"] == nil || plan["volume"] is NSNull) && plan["erase"] == nil
        case "--volume":
            guard plan.str("mode") == "replace", disk.str("volume").utf8.elementsEqual(target.utf8),
                  dest.utf8.elementsEqual(("/Volumes/"+target).utf8) else { return false }
            if let listed = volumes.first(where: { $0.str("volume").utf8.elementsEqual(target.utf8) }) {
                return !listed.str("uuid").isEmpty && listed.str("uuid") == disk.str("uuid")
            }
            return volumes.isEmpty && !disk.str("uuid").isEmpty
        default: return false
        }
    }
    // Single predicate shared by SwiftUI and the last boundary before Process.run.
    func canStartWrite(_ args:[String]) -> Bool {
        guard previewValid, !running, !selection.isEmpty, last.str("status") == "ok",
              matchesTarget(last,args) else { return false }
        let replace = args[3] == "--volume", target = replace ? volume : folder
        let preview = writeArguments(profile,target,replace:replace,seed:replaySeed)+["--dry-run"]
        let live = writeArguments(profile,target,replace:replace,seed:last.str("seed"))
        func same(_ a:[String],_ b:[String]) -> Bool {
            a.elementsEqual(b) { $0.utf8.elementsEqual($1.utf8) }
        }
        return same(arguments,preview) && same(args,live) &&
            (replaySeed.isEmpty || replaySeed == last.str("seed"))
    }
    func output(_ profile:String,_ path:String,replace:Bool,preview:Bool,seed:String = "") {
        guard !path.isEmpty,!selection.isEmpty else { return }
        let args = writeArguments(profile,path,replace:replace,seed:seed)
        launch(args + (preview ? ["--dry-run"] : []))
    }
}
