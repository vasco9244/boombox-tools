import Foundation
import Darwin
import iTunesLibrary

struct Occurrence {
    let ordinal:Int, group:Int, position:Int, collection:MusicCollection, track:Track, key:String
    var bounds:PlaybackBounds { PlaybackBounds(track) }
    var data:Object {
        ["ordinal":ordinal,"source_ordinal":position,"collection":describe(collection),"id":track.id,"title":track.title,
         "artist":track.mediaItem == nil ? collection.artist : (track.mediaItem?.artist?.name ?? ""),"disc":track.originalDisc,"track":track.originalTrack,
         "duration_seconds":json(bounds.valid ? bounds.duration : nil),"start":bounds.start,"end":bounds.end]
    }
}

func indices(_ text:String?, limit:Int) throws -> [Int] {
    guard limit > 0 else { throw Failure(message:"Empty selection.",code:"selection.empty") }
    guard let text else { return Array(1...limit) }
    var seen = Set<Int>()
    for token in text.split(separator:",",omittingEmptySubsequences:false) {
        let bounds = token.split(separator:"-",omittingEmptySubsequences:false)
        guard (1...2).contains(bounds.count), bounds.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let lo = Int(bounds[0]),let hi = Int(bounds.last!),lo > 0,hi >= lo,hi <= limit else { throw invalid("Check --items against the selection.") }
        for i in lo...hi where !seen.insert(i).inserted { throw invalid("Repeated position.") }
    }
    return seen.sorted()
}
struct Selection {
    let id:String, rows:[Occurrence], record:Data
    static func file(_ id:String) throws -> URL {
        guard id.range(of:"^[0-9a-f]{64}$",options:.regularExpression) != nil else { throw invalid("Invalid selection ID.") }
        return jobs.appendingPathComponent("selection-\(id).json")
    }
    func save() throws {
        let file = try Self.file(id)
        try cancellation.check()
        if try entryInfo(file) == nil { try privateFile(record,file) }
        guard try readPersonalFile(file) == record else { throw invalid("Changed selection file.") }
    }
    init(library:Library, groups:[MusicCollection], items:String?) throws {
        var all = [Occurrence](), source = [Object]()
        for (g,c) in groups.enumerated() {
            try cancellation.check()
            let (group,tracks) = try c.resolved(in:library.collections)
            guard !tracks.isEmpty else { throw Failure(message:"Empty collection.",code:"selection.empty") }
            source.append(["kind":group.kind.rawValue,"id":group.id])
            for (i,t) in tracks.enumerated() {
                try cancellation.check()
                let bounds = PlaybackBounds(t)
                let key = try digest(encoded([library.id,t.id,bounds.start,bounds.end,bounds.total] as [Any]))
                all.append(Occurrence(ordinal:all.count+1,group:g,position:i+1,collection:group,track:t,key:key))
            }
        }
        guard !library.id.isEmpty, all.allSatisfy({ !$0.track.id.isEmpty && !$0.collection.id.isEmpty }) else {
            throw Failure(message:"Incomplete Music identifiers.",code:"selection.incomplete")
        }
        let chosen = try indices(items,limit:all.count)
        rows = chosen.map { all[$0-1] }
        record = try encoded(["sources":source,"library_id":library.id,"items":chosen,"positions":all.map(\.key),"lengths":groups.map(\.count)] as Object)
        id = digest(record)
    }
    static func load(_ id:String,library:Library,subset:String? = nil) throws -> Selection {
        let changed = Failure(message:"Selection unavailable or changed. Select again.",code:"selection.changed")
        guard let data = try readPersonalFile(file(id)),digest(data) == id,
              let spec = try? jsonObject(data),let sources = spec["sources"] as? [Object],
              let saved = spec["items"] as? [Int] else { throw changed }
        let groups = try sources.map { s -> MusicCollection in
            let found = library.collections.filter { $0.kind.rawValue == s["kind"] as? String && $0.id == s["id"] as? String }
            guard found.count == 1 else { throw changed }
            return found[0]
        }
        // These positions came from the pinned record, not the user's --items.
        // Resolve the full source first, even when only a subset was pinned.
        let current:Selection
        do {
            current = try Selection(library:library,groups:groups,items:saved.map(String.init).joined(separator:","))
        } catch let failure as Failure where ["selection.empty","arguments.invalid"].contains(failure.code) {
            throw changed
        }
        guard current.id == id else { throw changed }
        guard let subset else { return current }
        let numbers = try indices(subset,limit:saved.count).map { saved[$0-1] }
        return try Selection(library:library,groups:groups,items:numbers.map(String.init).joined(separator:","))
    }
    func recheck() throws {
        let current = try Selection.load(id,library:Library())
        guard try encoded(current.rows.map(\.data)) == encoded(rows.map(\.data)),
              rows.map({ $0.track.mediaItem?.album.albumArtist }) == current.rows.map({ $0.track.mediaItem?.album.albumArtist }),
              rows.map(\.track.location) == current.rows.map(\.track.location),
              rows.map(\.track.protected) == current.rows.map(\.track.protected) else {
            throw Failure(message:"Track data changed. Plan again.",code:"selection.changed")
        }
    }
}
func select(_ a:Arguments, _ names:[String]) throws -> Selection {
    let keys = ["selection","playlist","playlist-id","album","album-id"].filter { a[$0] != nil }
    guard keys.count + (names.isEmpty ? 0 : 1) == 1 else { throw invalid("Specify exactly one selection source.") }
    let key = keys.first ?? "name"
    let values = a.values["--"+key] ?? names
    if key == "name" && values.contains(where:{ $0 == "." || $0 == ".." || $0.hasPrefix("/") || $0.hasPrefix("./") || $0.hasPrefix("../") || $0.hasPrefix("~/") || $0.contains("://") }) {
        throw invalid("Use Music names or IDs. For filesystem input use import.")
    }
    let library = try Library()
    if key == "selection" { return try Selection.load(values[0],library:library,subset:a["items"]) }
    let kind:CollectionKind? = key.hasPrefix("album") || values.count > 1 ? .album : key.hasPrefix("playlist") ? .playlist : nil
    let byID = key.hasSuffix("-id")
    let groups = try values.map { name -> MusicCollection in
        let found = filteredCollections(library.collections,kind:kind,id:byID ? name : nil,name:byID ? nil : name)
        guard !found.isEmpty else { throw Failure(message:"No matching collection.",code:"selection.not_found") }
        if found.count > 1 && (response.machine || isatty(0) != 1 || isatty(1) != 1) {
            throw Failure(message:"Choose an explicit Music ID.",code:"selection.ambiguous",candidates:found)
        }
        let index = try collectionChoice(found.map(\.description),read:{ OrphanPlan.readTerminalLine(from:STDIN_FILENO) })
        return found[index]
    }
    return try Selection(library:library,groups:groups,items:a["items"])
}

struct Preparation {
    let selection:Selection
    var items = [Object](), files = [Int:URL](), pending = [Occurrence]()
    var blocked = false
    var seconds = 0.0
    init(_ selection:Selection,_ settings:Settings, test:String? = nil) throws {
        self.selection = selection
        let plans = try makePlans(selection.rows.map(\.track))
        let store = RecordingStore(settings:settings)
        var decisions = [String:(String,String,URL?)](), total = 0.0, unknown = false
        for (row,plan) in zip(selection.rows,plans) {
            try cancellation.check()
            var data = row.data
            if row.bounds.valid { total += row.bounds.duration } else { unknown = true }
            var action = "review", reason = plan.reasonCode
            if let url = plan.source,[settings.work,settings.recordings,stateDir].contains(where:{ overlap(url,$0) }) {
                reason = "storage.overlap"
            } else if let url = plan.source, (try? validateBounds(row.track)) != nil && (!row.track.needsTrim || row.bounds.valid) {
                files[row.ordinal] = url; action = "export"
            } else if plan.recordingProtection.recordingSkipReason(musical:row.track.song) == nil && row.bounds.valid {
                if decisions[row.key] == nil {
                    do {
                        let saved = try store.find(row.key)
                        if let saved, test == nil { decisions[row.key] = ("reuse","recording.verified",saved) }
                        else {
                            decisions[row.key] = ("record",test != nil ? "recording.requested" : "recording.missing",nil)
                            pending.append(row)
                            seconds += row.bounds.duration
                        }
                    } catch {
                        try cancellation.check()
                        let review = (error as? Failure)?.code == "cache.review"
                        decisions[row.key] = review ? ("review","cache.review",nil) : ("unavailable","cache.unavailable",nil)
                    }
                }
                let decision = decisions[row.key]!
                (action,reason) = (decision.0,decision.1)
                files[row.ordinal] = decision.2
                data["recording_id"] = decision.2?.deletingPathExtension().lastPathComponent
            } else if !row.bounds.valid { reason = "range.unknown" }
            blocked = blocked || ["review","unavailable"].contains(action)
            data["action"] = action; data["reason"] = reason
            items.append(data)
        }
        if let test, !blocked {
            guard let length = Double(test), (1...60).contains(length), pending.count == 1 else {
                throw invalid("Test requires one recording and 1–60 seconds.")
            }
            seconds = min(length,seconds)
        }
        response.payload = ["items":items,"selected":items.count,"reuse_count":items.filter { $0["action"] as? String == "reuse" }.count,
            "total_duration_seconds":json(unknown ? nil : total),"known_recording_seconds":seconds,
            "known_recording_count":pending.count,"new_recording_count":json(blocked ? nil : pending.count),
            "recording_duration_seconds":json(blocked ? nil : seconds),
            "estimated_seconds":NSNull(),"estimate_reason":"unknown_throughput"]
        if test != nil { response.payload["sample_only"] = true }
        // Read-only plans can return an ID only when this exact record exists.
        if try readPersonalFile(Selection.file(selection.id)) == selection.record {
            response.payload["selection_id"] = selection.id
        }
    }
    func verify(_ settings:Settings) throws {
        try settings.unchanged()
        try selection.recheck()
        let previous = response.payload
        defer { response.payload = previous }
        let check = try Preparation(selection,settings)
        guard !check.blocked,check.files == files,check.pending.isEmpty else { throw Failure(message:"Preparation changed. Plan again.") }
    }
}

func operate(_ a:Arguments,_ settings:Settings) throws {
    if a["discard"] != nil {
        guard let id = a["prepared"], a.words.isEmpty,
              a.values.keys.allSatisfy({ ["--prepared","--discard","--format","--events"].contains($0) }) else { throw invalid("Use --prepared ID --discard.") }
        let lock = try activityLock()
        defer { lock.release() }
        try MusicImport.withLock(stateDir) {
            try settings.unchanged()
            let retained = try PreparedWrite.load(id).inspect(settings,retire:true)
            response.payload = ["phase":"discarded","prepared_id":id,"cleanup_pending":retained]
            PreparedWrite.State.inactive.report()
        }
        return
    }
    var names = a.words
    let tracks = a.operation == .tracks
    if !tracks {
        _ = try requireTool("ffmpeg")
        _ = try requireTool("ffprobe")
    }
    let command = tracks && !a.literal && ["list","info","select"].contains(names.first ?? "") ? names.removeFirst() : ""
    if tracks && (command == "list" || (command.isEmpty && names.isEmpty && a.values.keys.allSatisfy({ ["--format","--events"].contains($0) }))) {
        guard names.isEmpty, a.values.keys.allSatisfy({ ["--format","--events"].contains($0) }) else { throw invalid("Unexpected list selector.") }
        response.payload["collections"] = try Library().collections.map(describe)
        return
    }
    let selection:Selection
    if let ready = a["prepared"], names.isEmpty, a["selection"] == nil, a["album"] == nil, a["album-id"] == nil, a["playlist"] == nil, a["playlist-id"] == nil {
        guard a["items"] == nil else { throw invalid("Cannot change prepared positions.") }
        selection = try Selection.load(PreparedWrite.load(ready).selection,library:Library())
    } else if let resume = a["resume"] {
        guard UUID(uuidString:resume) != nil,names.isEmpty,a.values.keys.allSatisfy({ ["--format","--events","--approval-events","--resume","--dry-run"].contains($0) }),
              let bytes = try readPersonalFile(jobs.appendingPathComponent(resume+".json")),
              let job = try? jsonObject(bytes), job["command"] as? String == "prepare",
              job["settings"] as? String == (try settings.storageID()),
              let id = job["selection_id"] as? String else { throw invalid("Cannot resume this job. Check settings.") }
        selection = try Selection.load(id,library:Library())
    } else { selection = try select(a,names) }
    try cancellation.check()
    if command == "info", selection.rows.count != 1 { throw invalid("Select one track with --items.") }
    if a["rerecord"] != nil && (a["items"] == nil || a["test"] != nil) { throw invalid("Select explicit --items without --test.") }
    var prep = try Preparation(selection,settings,test:a["test"])
    try cancellation.check()
    if tracks {
        if command == "select" {
            try selection.save()
            response.payload["selection_id"] = selection.id
        }
        else if a["selection"] == nil { response.payload["selection_id"] = nil }
        if command == "info", let source = prep.files.values.first { response.payload["audio"] = try inspect(source).data }
        return
    }
    response.payload["work"] = settings.work.path
    response.payload["recordings"] = settings.recordings.path
    guard !prep.blocked else { throw Failure(message:"Resolve unavailable tracks before continuing.",code:"preparation.blocked") }
    let writing = a.operation == .write
    let output = writing ? try Output(a,settings:settings) : nil
    try output?.run(prep,preview:true)
    let sample = a["test"] == nil ? nil : prep.seconds
    if !writing && !prep.pending.isEmpty {
        try settings.checkDrive("work_dir")
        try capacityBudget(settings:settings,recording:sample ?? prep.seconds,stage:0)
    }
    if a.dry { return }
    if !prep.pending.isEmpty {
        if response.approvals {
            try response.confirmEvent("record")
        } else {
            guard !response.machine, isatty(0) == 1, isatty(1) == 1 else {
                throw Failure(message:"Interactive recording approval required.",code:"recording.approval_required")
            }
            for row in prep.pending { report("RECORD \(row.ordinal) \(clean(row.track.title))") }
            report("Record \(prep.pending.count) track(s), \(sample ?? prep.seconds) seconds? Type yes to continue.")
            guard OrphanPlan.readTerminalLine(from:0) == "yes" else { throw Failure(message:"Cancelled.",exitCode:130) }
        }
    }
    let lock = try activityLock()
    defer { lock.release() }
    try MusicImport.withLock(stateDir) {
        try settings.unchanged()
        try selection.save()
        response.payload["selection_id"] = selection.id
        try selection.recheck()
        var job:Object = ["command":a.operation.rawValue,"selection_id":selection.id,"settings":try settings.storageID(),
                           "work":settings.work.path,"recordings":settings.recordings.path]
        if let output {
            job["profile"] = output.name
            job["seed"] = response.payload["seed"]
            job["prepared_id"] = output.prior?.id
        }
        if !writing && sample == nil { try privateFile(encoded(job),jobs.appendingPathComponent(runID+".json")) }
        if !prep.pending.isEmpty {
            let startCount = prep.pending.count
            try settings.checkDrive("work_dir")
            try settings.checkDrive("recording_cache_dir")
            let updated = try Preparation(selection,settings,test:a["test"])
            guard !updated.blocked,updated.pending.map(\.key) == prep.pending.map(\.key) else { throw Failure(message:"Recording plan changed.") }
            for (index,row) in prep.pending.enumerated() {
                response.progress("record",index,startCount,row:row.data)
                try cancellation.check()
                try settings.checkDrive("work_dir")
                try settings.checkDrive("recording_cache_dir")
                try selection.recheck()
                let take = try capture(row,settings:settings,sample:sample)
                response.progress("record",index+1,startCount,row:row.data)
                if sample != nil { response.payload["sample"] = take.path; return }
                try RecordingStore(settings:settings).store(row.key,take)
                try fm.removeItem(at:take)
                response.send("recorded",["ordinal":row.ordinal,"id":row.track.id])
            }
            prep = try Preparation(selection,settings)
            response.payload["recorded"] = startCount
        }
        try prep.verify(settings)
        if let output {
            func saveJob() throws {
                job["folder"] = response.payload["destination"]
                job["prepared_id"] = response.payload["prepared_id"]
                job["phase"] = response.payload["phase"]
                if response.payload["written"] != nil {
                    for key in ["deleted","written","verified","unconfirmed","operation","media_state"] { job[key] = response.payload[key] }
                    let rows = response.payload["items"] as? [Object] ?? []
                    job["items"] = rows.map { $0.filter { ["ordinal","write_ordinal","relative_path","state","written","verified","id"].contains($0.key) } }
                    job["unconfirmed_paths"] = rows.filter { $0["verified"] as? Bool != true }.compactMap { $0["relative_path"] as? String }
                }
                try privateFile(encoded(job),jobs.appendingPathComponent(runID+".json"))
            }
            do { try output.run(prep,preview:false) }
            catch {
                if (error as? Failure)?.code == PreparedWrite.changed.code,
                   let id = response.payload["prepared_id"] as? String ?? output.prior?.id {
                    response.payload["cleanup_pending"] = (try? PreparedWrite.load(id).inspect(settings,retire:true)) ?? 1
                }
                try saveJob()
                throw error
            }
            try saveJob()
        }
        try privateFile(encoded(response.payload),jobs.appendingPathComponent(runID+".result.json"))
    }
}
