import SwiftUI

@MainActor final class Session:ObservableObject {
    @Published var running = false; @Published var ready = false; @Published var interrupted = false
    @Published var last = Row(); @Published var progress = Row(); @Published var approval = Row(); @Published var capabilities = Row()
    @Published var command = ""; @Published var diagnostics = ""; @Published var token = ""; @Published var selection = ""; @Published var page = "library"
    @Published var config = Row(); @Published var groups = [Row](); @Published var tracks = [Row]()
    @Published var history = [Row]()
    @Published var started = Date()
    @Published var pinned = Row()
    @Published var jobList = [Row]()
    @Published var albums = true
    @Published var selectedGroups = [Row]()
    @Published private(set) var prepared = Row()
    @Published private(set) var recoveryAction = ""
    var hasFiles:Bool { prepared["can_retry"] as? Bool == true }
    func canReuse(_ result:Row) -> Bool {
        hasFiles && recoveryAction.isEmpty && result["can_retry"] as? Bool == true && prepared.str("prepared_id") == result.str("prepared_id")
    }
    // Serialize retirement with the next launch without replacing its result,
    // user-facing history, progress or approval pipe.
    private var maintenance:Task<Void,Never>?
    @Published private var maintenancePending = false
    // A write reports its own pending cleanup. Don't carry it into the next result.
    var cleanupPending:Bool { maintenancePending || last.num("cleanup_pending") > 0 }
    private func enqueue(_ args:[String]) {
        let earlier = maintenance
        maintenance = Task { [weak self] in
            await earlier?.value
            let reply:Row? = await withCheckedContinuation { continuation in
                Companion().run(args+["--events"],onEvent:{ _ in },done:{ row,_,_ in continuation.resume(returning:row) })
            }
            if reply?.str("status") != "ok" || (reply?.num("cleanup_pending") ?? 0) > 0 {
                self?.maintenancePending = true
            }
        }
    }
    func finishSession() async {
        if ready { enqueue(["config","staging","end"]) }
        await maintenance?.value
    }
    var staging:Bool { command == "write" && arguments.dropFirst(3).first == "--stage" }
    func discardPreparation() {
        if hasFiles { enqueue(["write","--prepared",prepared.str("prepared_id"),"--discard"]) }
        prepared = [:]
        recoveryAction = ""
        invalidatePreview()
    }
    func reprepare() {
        guard !busy, recoveryAction == "prepare" else { return }
        discardPreparation()
        stage(preview:true)
    }
    @Published var marked = Set<Int>() { didSet { if oldValue != marked { discardPreparation(); refreshMetrics() } } }
    @Published var profile = "" { didSet { if profile != oldValue { discardPreparation() } } }
    @Published var loaded = false
    @Published private(set) var abandoningSetup = false
    var setup:Bool { loaded && !abandoningSetup && config.str("output").isEmpty }
    func abandonSetup() {
        guard setup && !running else { return }
        abandoningSetup = true
    }
    var selectedCount:Int? {
        if previewValid { return last.num("selected") }
        if command == "write", let n = approval.obj("plan")["selected"] as? Int { return n }
        return selection.isEmpty ? 0 : metrics["selected"] as? Int
    }
    // Keep the pinned rows and the foreground job intact. Only the latest
    // read-only query may supply totals for the current set of occurrences.
    @Published private(set) var metrics = Row()
    private var query:Companion?
    private var debounce:Task<Void,Never>?
    private func resetMetrics(_ initial:Row) {
        debounce?.cancel()
        query?.cancel()
        query = nil
        metrics = initial
    }
    private func refreshMetrics() {
        resetMetrics([:])
        guard !selection.isEmpty else { return }
        debounce = Task { [weak self] in
            do { try await Task.sleep(nanoseconds:120_000_000) } catch { return }
            guard let self, !Task.isCancelled else { return }
            let client = Companion()
            self.query = client
            let args = ["tracks","--selection",self.selection] + self.positions + ["--events"]
            let expected = self.tracks.filter { self.marked.isEmpty || self.marked.contains($0.position) }
            client.run(args,onEvent:{ _ in },done:{ [weak self] reply,_,_ in
                guard let self, self.query === client else { return }
                self.query = nil
                guard let row = reply, row.str("status") == "ok",
                      row.num("selected") == expected.count,
                      row.rows().elementsEqual(expected,by:{ $0.position == $1.position && $0.str("id") == $1.str("id") })
                else {
                    self.metrics = ["status":"unconfirmed"]
                    return
                }
                self.metrics = row
            })
        }
    }
    private var requestedAction = ""
    private var completedAction = ""
    @Published var folder = "" { didSet { if !folder.utf8.elementsEqual(oldValue.utf8) { invalidatePreview() } } }
    private var generation = 0
    @Published private(set) var previewValid = false
    func invalidatePreview() {
        generation &+= 1
        previewValid = false
    }
    func storageRemoved(_ url:URL?) {
        if staging { return }
        guard url.map({folder == $0.path || folder.hasPrefix($0.path+"/")}) ?? true else { return }
        invalidatePreview()
        if command == "write", running, !staging { stop(userInitiated:false) }
    }
    @Published var source = ""
    @Published var latestGate = ""
    @Published var work = ""
    @Published var recordings = ""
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
    #if EVALUATION_FIXTURES
    private(set) var lastExit:Int32?
    #endif
    var eventObserver:((Row)->Void)?
    var onFinish:((Row,Int32)->Void)?
    func boot() { launch(["--capabilities"]) }
    private var declinedRecording = false
    private var approvedRecording = false
    func stop(userInitiated:Bool = true) {
        if !interrupted { declinedRecording = userInitiated && approval.str("kind") == "record" }
        interrupted = true
        approval = [:]; token = ""
        pipe?.cancel()
    }
    func confirm(_ input:String) {
        let request = approval
        guard !request.isEmpty,!interrupted else { return }
        if request.str("kind") == "choice" {
            guard ["empty","add"].contains(input), request.obj("plan").obj(input)["allowed"] as? Bool == true else { return }
            completedAction = input
        } else if request.str("kind") != "record" || input != "yes" { return }
        if let waiting { paused += Date().timeIntervalSince(waiting); self.waiting = nil }
        latestGate = request.str("kind")
        if latestGate == "record" { approvedRecording = true }
        approval = [:]; token = ""
        pipe?.answer(request,input)
    }

    func launch(_ args:[String]) {
        guard !busy, let name = args.first, ready || name == "--capabilities" else { return }
        let writing = name == "write"
        let preview = writing && args.last == "--dry-run"
        let preparing = writing && args.dropFirst(3).first == "--stage"
        if writing && !preview && !canStartWrite(args) { return }
        let expectedPlan = writing && !preview ? last.str("plan_id") : ""
        let replyOnce = requestedAction
        requestedAction = ""; completedAction = ""
        invalidatePreview()
        let requestGeneration = generation
        let client = Companion()
        pipe = client
        running = true; started = Date(); command = name; interrupted = false
        declinedRecording = false; approvedRecording = false
        last = [:]; progress = [:]; approval = [:]; token = ""; diagnostics = ""
        #if EVALUATION_FIXTURES
        lastExit = nil
        #endif
        arguments = args
        trackProgress = [:]; warnings = []; paused = 0; waiting = nil; latestGate = ""
        var launchArgs = args
        if name != "--capabilities" {
            let index = launchArgs.firstIndex(of:"--") ?? launchArgs.endIndex
            let live = ["write","prepare"].contains(name) && !args.contains("--dry-run")
            launchArgs.insert(contentsOf:live ? ["--events","--approval-events"] : ["--events"],at:index)
        }
        if writing && !preview { launchArgs += ["--plan-id",expectedPlan] }
        let previous = maintenance
        let start = { [weak self] in
        client.run(launchArgs,onEvent:{ [weak self] event in
            guard let self,self.pipe === client else { return }
            self.eventObserver?(event)
            switch event.str("type") {
            case "approval" where !self.interrupted:
                let plan = event.obj("plan")
                if writing && (event.str("kind") != (preparing ? "record":"choice") || !self.matchesTarget(plan,args) || self.generation != requestGeneration ||
                    expectedPlan != plan.str("plan_id")) {
                    self.stop(userInitiated:false); return
                }
                self.waiting = Date(); self.token = ""; self.approval = event
                if event.str("kind") == "choice", self.latestGate.isEmpty,
                   expectedPlan == plan.str("plan_id"), !replyOnce.isEmpty {
                    self.confirm(replyOnce)
                }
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
            if preparing && !preview, let row = reply, row.str("status") == "ok" {
                if requestGeneration == self.generation, row.str("phase") == "ready",
                   row.str("mode") == "preparation", self.matchesTarget(row,args),
                   row.str("prepared_id").count == 64, row.num("file_bytes") > 0 {
                    self.prepared = row; self.recoveryAction = ""
                } else { checked = nil }
            } else if writing && !preview, let row = reply,row.str("status") == "ok" {
                let action = row["choice_required"] as? Bool == false ? "add" : self.completedAction
                if !self.matchesTarget(row,args,result:true) || expectedPlan != row.str("plan_id") ||
                    action.isEmpty || action != row.str("operation") || row.num("verified") == 0 ||
                    row.num("verified") != row.num("selected") || row.rows().count != row.num("selected") ||
                    !row.rows().allSatisfy({ ["saved_verified","existing_verified"].contains($0.str("state")) }) ||
                    (action == "empty" && row.str("media_state") != "verified") ||
                    (action == "add" && row.num("deleted") != 0) { checked = nil }
                else { self.prepared = [:]; self.recoveryAction = "" }
            }
            // A preview never retires files. Keep the receipt across a transient
            // failure so that the next check uses the same preparation.
            if writing && !preparing, let row = checked, requestGeneration == self.generation,
               let i = args.firstIndex(of:"--prepared"), args.indices.contains(i+1),
               args[i+1] == self.prepared.str("prepared_id"),
               row.str("prepared_id").isEmpty || row.str("prepared_id") == args[i+1] {
                switch row.str("next_action") {
                case "prepare" where row.str("reason") == "preparation.changed":
                    if !preview { self.prepared = [:] }
                    self.recoveryAction = "prepare"
                case "recheck": self.recoveryAction = "recheck"
                case "preview": self.recoveryAction = ""
                default: break
                }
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
            if self.declinedRecording, snapshot.str("status") == "cancelled", ["interrupted","approval.cancelled"].contains(snapshot.str("reason")) {
                snapshot["gui_declined_recording"] = true
            }
            #if EVALUATION_FIXTURES
            self.lastExit = status
            #endif
            self.last = snapshot
            defer { self.returning = nil }
            if self.last.str("status") == "ok" {
                switch name {
                case "--capabilities":
                    self.ready = true; self.capabilities = self.last
                    self.enqueue(["config","staging","start"])
                case "config":
                    if self.last["configuration"] != nil {
                        self.config = self.last.obj("configuration")
                        if let ids = self.last["ready_ids"] as? [String], self.hasFiles,
                           !ids.contains(self.prepared.str("prepared_id")) {
                            self.prepared = [:]; self.recoveryAction = ""
                        }
                        if self.last.num("cleanup_pending") > 0 { self.maintenancePending = true }
                        if !self.loaded || args.starts(with:["config","default"]) || self.config.obj("profiles")[self.profile] == nil {
                            self.profile = self.config.str("default_profile")
                        }
                        if !self.loaded || args.starts(with:["config","output"]) || !self.hasFiles {
                            self.folder = self.config.str("output")
                        }
                        self.loaded = true
                        if !self.hasFiles { self.replaySeed = "" }
                    }
                    if let path = self.last["work"] as? String { self.work = path; self.recordings = self.last.str("recordings") }
                    if args.starts(with:["config","jobs"]) { self.jobList = self.last.rows("jobs") }
                case "tracks":
                    if args.starts(with:["tracks","list"]) { self.groups = self.last.rows("collections") }
                    if args.starts(with:["tracks","select"]) {
                        self.discardPreparation(); self.pinned = self.last; self.marked = []; self.resume = ""
                        self.selection = self.last.str("selection_id")
                        self.tracks = self.last.rows()
                        self.resetMetrics(self.pinned)
                        if let job = self.returning {
                            self.replaySeed = job.str("seed")
                            self.profile = job.str("profile")
                            self.folder = job.str("folder")
                            if self.folder.isEmpty { self.folder = self.config.str("output") }
                        }
                    }
                default: break
                }
            }
            if self.approvedRecording { self.refreshMetrics() }
            if name != "--capabilities" {
                self.history.insert(self.last,at:0)
                if self.history.count > 30 { self.history.removeLast() }
            }
            self.onFinish?(self.last,status)
        })
        }
        Task { await previous?.value; start() }
    }
    func duration(at date:Date) -> Double { max(0,(waiting ?? date).timeIntervalSince(started)-paused) }
    func clearPinned() { discardPreparation(); replaySeed = ""; selection = ""; pinned = [:]; tracks = []; marked = []; resetMetrics([:]); resume = "" }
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
    func stageArguments(_ seed:String) -> [String] {
        var args = ["write","--selection",selection,"--stage"] + positions + ["--profile",profile]
        if !seed.isEmpty { args += ["--seed",seed] }
        return args
    }
    func stage(preview:Bool) {
        guard !hasFiles,!selection.isEmpty,!profile.isEmpty else { return }
        launch(stageArguments(preview ? replaySeed:last.str("seed")) + (preview ? ["--dry-run"]:[]))
    }
    func writeArguments(_ profile:String,_ path:String,seed:String) -> [String] {
        var args = ["write","--selection",selection,"--output",path] + positions + ["--prepared",prepared.str("prepared_id")]
        if !profile.isEmpty { args += ["--profile",profile] }
        if !seed.isEmpty { args += ["--seed",seed] }
        return args
    }
    private func matchesTarget(_ plan:Row,_ args:[String],result:Bool = false) -> Bool {
        if args.dropFirst(3).first == "--stage" {
            return !hasFiles && plan.str("profile") == profile &&
                ["preparation","ready"].contains(plan.str("phase")) && plan["destination"] == nil &&
                plan.str("plan_id").count == 64 && plan.str("plan_id").allSatisfy(\.isHexDigit) &&
                plan.rows().count == plan.num("selected") && plan.num("selected") > 0
        }
        guard hasFiles, plan.str("prepared_id") == prepared.str("prepared_id"),
              plan.str("selection_id") == prepared.str("selection_id"), args.count >= 5, args[1] == "--selection", !args[4].isEmpty else { return false }
        return args[3] == "--output" && matchesWriteTarget(plan,requested:args[4],profile:profile) &&
            plan.str("plan_id").utf8.count == 64 && plan.str("plan_id").allSatisfy(\.isHexDigit) &&
            plan["choice_required"] is Bool &&
            plan.rows().count == plan.num("selected") && plan.num("selected") > 0 &&
            (result ? plan.str("next_action") == "complete" && plan["can_retry"] as? Bool == false :
                (plan["choice_required"] as? Bool == true || plan.obj("empty")["allowed"] as? Bool == false) &&
                plan.obj("add")["allowed"] is Bool && plan.obj("empty")["allowed"] is Bool)
    }
    func chooseWrite(_ action:String) {
        guard ["add","empty"].contains(action) else { return }
        if approval.str("kind") == "choice" { confirm(action); return }
        let args = writeArguments(profile,folder,seed:last.str("seed"))
        guard canStartWrite(args), last.obj(action)["allowed"] as? Bool == true else { return }
        requestedAction = action
        launch(args)
    }
    // Single predicate shared by SwiftUI and the last boundary before Process.run.
    func canStartWrite(_ args:[String]) -> Bool {
        guard previewValid, !running, !selection.isEmpty, last.str("status") == "ok",
              matchesTarget(last,args) else { return false }
        if staging {
            return last.str("phase") == "preparation" && args == stageArguments(last.str("seed")) &&
                arguments == stageArguments(replaySeed) + ["--dry-run"]
        }
        let preview = writeArguments(profile,folder,seed:replaySeed)+["--dry-run"]
        let live = writeArguments(profile,folder,seed:last.str("seed"))
        func same(_ a:[String],_ b:[String]) -> Bool {
            a.elementsEqual(b) { $0.utf8.elementsEqual($1.utf8) }
        }
        return same(arguments,preview) && same(args,live) &&
            (replaySeed.isEmpty || replaySeed == last.str("seed"))
    }
    func output(_ profile:String,_ path:String,preview:Bool,seed:String = "") {
        guard hasFiles,recoveryAction != "prepare",!path.isEmpty,!selection.isEmpty else { return }
        let args = writeArguments(profile,path,seed:seed)
        launch(args + (preview ? ["--dry-run"] : []))
    }
}
