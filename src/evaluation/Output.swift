import Foundation
import Darwin

private struct Delivery {
    let row:Occurrence, source:URL, parts:[String], hash:String, sourceStamp:String
    let action:Conversion, evidence:URL, destination:URL, number:Int
    var record:Object
    var existing:String?, staged:URL?
    func verifySource() throws {
        guard let st = try entryInfo(source),stamp(st) == sourceStamp,try fingerprint(source) == hash else {
            throw Failure(message:"Source changed. Replan.",code:"source.changed")
        }
    }
}

private func capacity(_ dir:URL) throws -> Int64 {
    guard let available = try fm.attributesOfFileSystem(forPath:dir.path)[.systemFreeSize] as? NSNumber else {
        throw Failure(message:"Free space unknown.",code:"capacity.unknown")
    }
    return available.int64Value
}
private func ordered(_ selection:Selection,profile:Profile,seed:String) -> [Occurrence] {
    switch profile.order {
    case "descending": return selection.rows.sorted { a,b in a.group != b.group ? a.group < b.group : a.position > b.position }
    case "shuffle": return selection.rows.map { (digest(Data((seed + ":" + String($0.ordinal)).utf8)), $0) }
        .sorted { $0.0 < $1.0 }.map(\.1)
    default: return selection.rows
    }
}

final class Output {
    let a:Arguments, settings:Settings, profile:Profile, name:String, root:OutputRoot
    let seed:String
    var old:FolderContents?
    var chosen:String?
    var approvedPlan = ""
    var expected = [Int:String]()
    init(_ args:Arguments,settings:Settings) throws {
        a = args; self.settings = settings
        profile = try settings.profile(a["profile"])
        name = a["profile"] ?? (settings.root["default_profile"] as? String ?? "")
        seed = a["seed"] ?? runID
        guard a["seed"] == nil || (profile.order == "shuffle" && UUID(uuidString:seed) != nil) else { throw invalid("Supply the shuffle seed from your plan.") }
        guard let folder = a["output"] ?? settings.root["output"] as? String else {
            throw Failure(message:"Set a folder with boombox config output DIRECTORY or pass --output DIRECTORY.",code:"output.required")
        }
        root = try OutputRoot(URL(fileURLWithPath:folder,isDirectory:true).standardizedFileURL)
        try root.protectStorage(settings)
        try root.protectOriginals()
    }

    private func choose(_ token:String) throws {
        #if EVALUATION_FIXTURES
        old?.trace("approval")
        #endif
        let answer:String
        if response.approvals { answer = try response.confirmEvent("choice") }
        else {
            guard !response.machine,isatty(0)==1,isatty(1)==1 else {
                throw Failure(message:"Choose an action interactively.",code:"output.approval_required")
            }
            printPlan(response.payload)
            report("Type add to keep existing files, empty to remove folder contents and write, or cancel.")
            answer = OrphanPlan.readTerminalLine(from:0) ?? ""
        }
        guard ["add","empty"].contains(answer) else { throw Failure(message:"Cancelled.",exitCode:130) }
        guard let option = response.payload[answer] as? Object, option["allowed"] as? Bool == true else {
            throw Failure(message:"Requested action unavailable. Review the plan.",code:"output.blocked")
        }
        try settings.unchanged()
        try checkContents(includeBytes:answer == "empty")
        chosen = answer
        approvedPlan = token
    }
    // Intermediate recording checks retain the inventory checks without
    // re-reading an entire destination for each recording. Erase always
    // verifies all bytes again after staging, before the first unlink.
    func checkContents(includeBytes:Bool = false) throws {
        try root.check()
        guard let expected = old else { return }
        let latest = try root.contents(includeBytes:includeBytes)
        #if EVALUATION_FIXTURES
        latest.trace(includeBytes ? "confirmed" : "intermediate")
        #endif
        if !expected.matches(latest,includeBytes:includeBytes) {
            throw Failure(message:"Folder contents changed. Review a new plan.",code:"output.changed")
        }
    }

    func run(_ prep:Preparation,preview:Bool) throws {
        try checkContents()
        if old == nil { old = try? root.contents() }
        try settings.checkDrive("work_dir")
        let flat = profile.order == "shuffle" || profile.layout == "flat"
        let rows = ordered(prep.selection,profile:profile,seed:seed)
        let byOrdinal = Dictionary(uniqueKeysWithValues:zip(prep.selection.rows.map(\.ordinal),prep.items))
        let counts = Dictionary(grouping:rows,by:\.group).mapValues(\.count)
        var numbers = [Int:Int](), owners = [String:Int](), paths = Set<String>()
        var planned = [Object](), deliveries = [Delivery]()
        var audio = [URL:(AudioSpec,String,String)]()
        var failed = false, conflict = false
        var required:Int64 = 0
        let width = max(3,String(rows.count).count)
        for (i,row) in rows.enumerated() {
            try cancellation.check()
            let collection = row.collection
            let playlist = collection.kind == .playlist
            numbers[row.group,default:0] += 1
            let number = numbers[row.group]!
            var record = byOrdinal[row.ordinal]!
            record["write_ordinal"] = i+1
            do {
                let input = prep.files[row.ordinal]
                if let input, audio[input] == nil {
                    guard let st = try entryInfo(input),st.st_mode & S_IFMT == S_IFREG else { throw invalid("Missing source.") }
                    audio[input] = (try inspect(input),try fingerprint(input),stamp(st))
                }
                // A successful take is always ALAC. Bit depth/rate are verified by RecordingStore.
                let (spec,hash,stamp) = input.flatMap { audio[$0] } ?? (AudioSpec(codec:"alac",rate:48000,bits:24,channels:2,kbps:0),"","")
                if input != nil {
                    let token = hash + ":" + stamp
                    if let first = expected[row.ordinal],first != token { throw Failure(message:"Changed source.") }
                    expected[row.ordinal] = token
                }
                let action = try Conversion(spec,profile)
                var parts = [String]()
                if !flat {
                    let artist = playlist ? settings.artist : collection.albumArtist ?? collection.artist
                    let label = artist.isEmpty ? "Unknown Artist" : artist
                    if profile.layout == "artist" { parts = [safeTitle(label),safeTitle(collection.name)] }
                    else { parts = [safeTitle(playlist ? collection.name : label+" - "+collection.name)] }
                    let folder = folded(parts.joined(separator:"/"))
                    if let other = owners[folder],other != row.group { throw invalid("Colliding collection folders.") }
                    owners[folder] = row.group
                }
                let prefix = String(format:"%0*d",width,flat ? i+1 : number)
                parts.append(prefix+" "+safeTitle(row.track.title)+"."+action.target.ext)
                try parts.forEach(checkName)
                let relative = parts.joined(separator:"/")
                guard paths.insert(folded(relative)).inserted else { throw invalid("Destination collision.") }
                let dest = root.url.appendingPathComponent(relative)
                record["relative_path"] = relative
                record["operation"] = action.copy ? "copy" : "convert"
                record["format_reason"] = action.copy ? "supported" : "unsupported"
                record["input_audio"] = input == nil ? ["codec":"alac"] : spec.data
                record["output_audio"] = input == nil ? ["codec":action.target.codec] : action.target.data
                guard let input else {
                    record["state"] = "pending"
                    if (try? entryInfo(dest)) != nil { record["pending_existing"] = true }
                    planned.append(record)
                    continue
                }
                guard !overlap(dest,input) else { throw invalid("Cannot use source as output.") }
                let receipt:Object = ["hash":hash,"key":row.key,"settings":profile.raw,"artist":settings.artist,
                    "track":row.data,"number":number,"count":counts[row.group]!,"path":dest.path,"root":"\(root.device):\(root.inode)"]
                let key = digest(try encoded(receipt))
                let evidence = jobs.appendingPathComponent("check-\(key).json")
                var existing:String?
                record["constraints"] = action.reasons
                record["input_sha256"] = hash
                do {
                    var dir = root.url
                    for part in parts.dropLast() {
                        dir.appendPathComponent(part)
                        if let info = try entryInfo(dir) {
                            guard info.st_mode & S_IFMT == S_IFDIR,info.st_dev == root.device,access(dir.path,W_OK|X_OK) == 0 else { throw invalid("Unsafe destination folder.") }
                        }
                    }
                    if let info = try entryInfo(dest) {
                        guard info.st_mode & S_IFMT == S_IFREG,info.st_dev == root.device else { throw invalid("Conflicting destination.") }
                        let found = try fingerprint(dest)
                        // Receipts and byte equality cannot prove the tags match Music.
                        do {
                            let actual = try found == hash ? spec : inspect(dest)
                            try action.verifyTags(actual,row)
                            record["output_audio"] = actual.data
                        } catch { record["state"] = "conflict"; throw error }
                        let exact = !playlist && action.copy && !row.track.needsTrim && found == hash
                        let check = try readPersonalFile(evidence).map(jsonObject)
                        guard exact || (check?["key"] as? String == key && check?["output"] as? String == found) else {
                            record["state"] = "conflict"
                            throw Failure(message:"Unverified existing output.",code:"output.conflict")
                        }
                        existing = found
                    }
                } catch {
                    try cancellation.check()
                    conflict = true
                    record["state"] = "conflict"
                    record["reason"] = (error as? Failure)?.code ?? "output.conflict"
                    record["conflict"] = error.localizedDescription
                }
                if existing == nil {
                    guard let size = try entryInfo(input)?.st_size else { throw invalid("Source unavailable.") }
                    let seconds = row.bounds.valid ? row.bounds.duration : 0
                    guard seconds < 1e8 else { throw invalid("Invalid duration.") }
                    let estimate = action.copy ? size : Int64(seconds * Double(action.target.kbps > 0 ? action.target.kbps * 125 : action.target.rate * action.target.channels * 4))
                    required += estimate + 65536
                }
                record["state"] = record["state"] ?? (existing == nil ? "planned" : "existing")
                deliveries.append(Delivery(row:row,source:input,parts:parts,hash:hash,sourceStamp:stamp,action:action,
                    evidence:evidence,destination:dest,number:number,record:record,existing:existing))
            } catch {
                record["state"] = record["state"] ?? "unavailable"
                record["reason"] = (error as? Failure)?.code ?? "conversion.failed"
                record["detail"] = error.localizedDescription
                failed = true
            }
            planned.append(record)
        }
        response.payload["items"] = planned
        response.payload["mode"] = "folder"
        response.payload["destination"] = root.url.path
        response.payload["destination_device"] = String(root.device)
        response.payload["destination_inode"] = String(root.inode)
        response.payload["profile"] = name
        response.payload["layout"] = profile.layout
        response.payload["order"] = profile.order
        if profile.order == "shuffle" { response.payload["seed"] = seed }
        let retained = deliveries.filter { $0.existing != nil }.count
        let pendingExisting = planned.contains { $0["pending_existing"] as? Bool == true }
        let reencode = planned.filter { $0["operation"] as? String == "convert" }
        let estimate = deliveries.count == rows.count
        response.payload["estimated_bytes"] = json(estimate ? required : nil)
        let details = old?.other.sorted(by:{$0.key < $1.key}).map { "\($0.key) × \($0.value)" }.joined(separator:", ") ?? ""
        let space = try capacity(root.url)
        let addReason = failed ? "output.blocked" : conflict ? "output.conflict" : required > space ? "capacity.insufficient" : ""
        let emptyReason = failed ? "output.blocked" : old == nil ? "output.unreadable" : required > space + (old?.reclaimable ?? 0) ? "capacity.insufficient" : ""
        let add:Object = ["allowed":addReason.isEmpty,"reason":addReason,
            "new":json(pendingExisting || conflict ? nil : rows.count-retained),"existing":retained,
            "conversions":json(pendingExisting || conflict ? nil : reencode.filter{$0["state"] as? String != "existing"}.count)]
        let empty:Object = ["allowed":emptyReason.isEmpty,"reason":emptyReason,"new":rows.count,
            "music":json(old?.audio),"folders":json(old?.folders),"other":json(old.map{$0.files-$0.audio}),
            "details":details,"conversions":reencode.count]
        response.payload["managed"] = old?.managedCounts
        response.payload["add"] = add
        response.payload["empty"] = empty
        response.payload["paths_to_remove"] = old?.entries.keys.sorted()
        var seen = Set<Int>(), samples = [String]()
        for (row,plan) in zip(rows,planned) {
            if let path = plan["relative_path"] as? String, flat ? samples.count < 3 : seen.insert(row.group).inserted { samples.append(path) }
        }
        response.payload["examples"] = samples
        let identity:Object = ["settings":settings.root,"profile":name,"selection":prep.selection.id,
            "folder":root.url.path,"device":Int(root.device),"inode":String(root.inode),
            "entries":json(old?.entries),"contents":json(old?.fingerprints),
            "items":planned,"add":add,"empty":empty]
        let token = try digest(encoded(identity))
        response.payload["plan_id"] = token
        if !a.dry {
            response.payload["written"] = 0
            response.payload["deleted"] = 0
            response.payload["verified"] = 0
            response.payload["unconfirmed"] = rows.count
        }
        guard !failed,!rows.isEmpty else { throw Failure(message:"Resolve all unavailable outputs.",code:"output.blocked") }
        if preview {
            try capacityBudget(settings:settings,recording:prep.seconds,stage:0,output:nil)
            if !a.dry { try choose(token) }
            return
        }
        if token != approvedPlan { try choose(token) }
        let replacing = chosen == "empty"
        response.payload["operation"] = chosen
        if replacing {
            guard old != nil else { throw Failure(message:"Cannot verify folder contents.",code:"output.unreadable") }
            for i in deliveries.indices {
                if deliveries[i].existing != nil {
                    required += (try entryInfo(deliveries[i].destination)?.st_size ?? 0) + 65536
                }
                deliveries[i].existing = nil
                deliveries[i].record["state"] = "planned"
            }
        }
        try capacityBudget(settings:settings,recording:0,stage:required,output:replacing ? nil : root.url)
        guard deliveries.count == rows.count else { throw Failure(message:"Incomplete preparation.") }
        try realDirectory(settings.work,create:settings.root["work_dir"] == nil)
        let work = settings.work.appendingPathComponent(runID)
        try MusicImport.privateDirectory(work)
        let same = try entryInfo(work)?.st_dev == root.device
        guard try capacity(work) >= required * (same ? 2 : 1) else { throw Failure(message:"Insufficient staging space.",code:"capacity.insufficient") }
        response.progress("stage",0,rows.count)
        var bytes:Int64 = 0
        for i in deliveries.indices {
            var d = deliveries[i]
            if d.existing == nil {
                let input = work.appendingPathComponent("input-\(i)."+d.source.pathExtension)
                // Stage only the data fork. Copying xattrs may implicitly open
                // an unrelated sidecar on exFAT and even fail before rendering.
                guard copyfile(d.source.path,input.path,nil,
                    copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL | COPYFILE_NOFOLLOW)) == 0 else {
                    throw Failure(message:"Cannot stage the source audio.")
                }
                guard try fingerprint(input) == d.hash else { throw Failure(message:"Input changed.") }
                let file = work.appendingPathComponent("output-\(i)."+d.action.target.ext)
                let actual = try d.action.render(input:input,to:file,row:d.row,profile:profile,artist:settings.artist,
                    playlistOrdinal:d.number,total:counts[d.row.group]!,recorded:d.record["action"] as? String == "reuse")
                try fm.removeItem(at:input)
                d.staged = file
                d.record["output_audio"] = actual.data
                d.record["sha256"] = try fingerprint(file)
                let unit = Int64(4096)
                guard let size = try entryInfo(file)?.st_size,size > 0 else { throw invalid("Invalid staged output.") }
                bytes += ((size+unit-1)/unit+1)*unit
            } else { d.record["sha256"] = d.existing }
            deliveries[i] = d
            response.progress("stage",i+1,rows.count,row:d.record)
        }
        response.payload["items"] = deliveries.map(\.record)
        response.payload["required_bytes"] = bytes
        guard try capacity(root.url) + (replacing ? old?.reclaimable ?? 0 : 0) >= bytes else {
            throw Failure(message:"Insufficient usable space.",code:"capacity.insufficient")
        }
        try prep.verify(settings)
        try privateFile(encoded(response.payload),jobs.appendingPathComponent(runID+".plan.json"))
        for d in deliveries {
            try d.verifySource()
            if let file = d.staged {
                guard try fingerprint(file) == d.record["sha256"] as? String else { throw Failure(message:"Staged file changed.") }
            } else { guard try fingerprint(d.destination) == d.existing else { throw Failure(message:"Existing file changed.") } }
        }
        try root.protectOriginals()
        try settings.unchanged()
        try settings.checkDrive("work_dir")
        #if EVALUATION_FIXTURES
        if environment["BB_TEST_INVENTORY"] == "1" { try root.contents().trace("staged") }
        #endif
        try checkContents()
        try cancellation.check()
        defer { response.payload["items"] = deliveries.map(\.record) }
        if replacing, let old { try root.erase(old) }
        response.progress("verified",0,rows.count)
        var added = 0
        for i in deliveries.indices {
            try cancellation.check()
            var d = deliveries[i]
            let hash = d.record["sha256"] as! String
            deliveries[i].record["state"] = "unconfirmed"
            if let staged = d.staged {
                try root.publish(staged,parts:d.parts,hash:hash,row:d.record)
                added += 1
                response.payload["written"] = added
            }
            try root.check()
            guard try fingerprint(d.destination) == hash else { throw Failure(message:"Readback failed.",code:"output.unconfirmed") }
            if d.existing == nil {
                let key = String(d.evidence.deletingPathExtension().lastPathComponent.dropFirst(6))
                let bytes = try encoded(["key":key,"output":hash,"run_id":runID])
                try bytes.write(to:d.evidence,options:.atomic)
            }
            d.record["state"] = d.existing == nil ? "saved_verified" : "existing_verified"
            deliveries[i] = d
            try privateFile(encoded(d.record),jobs.appendingPathComponent("\(runID).\(i+1).json"))
            response.progress("verified",i+1,rows.count,row:d.record)
            response.payload["verified"] = i+1
            response.payload["unconfirmed"] = rows.count-i-1
            response.payload["new"] = added
            response.payload["existing"] = i+1-added
        }
        try root.check()
        for d in deliveries {
            guard try fingerprint(d.destination) == d.record["sha256"] as? String else {
                throw Failure(message:"Output changed during transfer.",code:"output.unconfirmed")
            }
        }
        response.payload["items"] = deliveries.map(\.record)
        if replacing { response.payload["media_state"] = "verified" }
        try settings.checkDrive("work_dir")
        for d in deliveries {
            if let file = d.staged, try fingerprint(file) == d.record["sha256"] as? String { try fm.removeItem(at:file) }
        }
        guard rmdir(work.path) == 0 else { throw Failure(message:"Check remaining work files.") }
    }
}

// Dry-run resolves the nearest existing ancestor without creating any folders.
// Group concurrent reservations by device, including temporary PCM and the new take.
func capacityBudget(settings:Settings,recording:Double,stage:Int64,output:URL?) throws {
    var paths = [dev_t:[String]]()
    var needs = [dev_t:Int64](), free = [dev_t:Int64]()
    func add(_ dir:URL,_ bytes:Int64) throws {
        guard bytes > 0 else { return }
        var base = dir
        while try entryInfo(base) == nil {
            guard base.path != "/" else { throw invalid("Cannot check free space.") }
            base = base.deletingLastPathComponent()
        }
        try realDirectory(base)
        guard let stat = try entryInfo(base),access(base.path,W_OK|X_OK) == 0 else { throw Failure(message:"Storage is not writable.") }
        let dev = stat.st_dev
        paths[dev,default:[]].append(dir.path)
        free[dev] = try capacity(base)
        needs[dev,default:0] += bytes
    }
    guard recording >= 0,recording < 1e8 else { throw invalid("Invalid recording duration.") }
    let takes = Int64(recording.rounded(.up))*48000*2*4
    try add(settings.work,stage + takes*2)
    try add(settings.recordings,takes)
    if let output { try add(output,stage) }
    for (dev,bytes) in needs where free[dev,default:0] < bytes {
        throw Failure(message:"Insufficient free space on shared storage.",code:"capacity.insufficient")
    }
    response.payload["reservations_bytes"] = needs.values.sorted()
    response.payload["reservations"] = needs.keys.sorted().map { dev -> Object in
        ["paths":paths[dev] ?? [],"required_bytes":needs[dev] ?? 0,"available_bytes":free[dev] ?? 0]
    }
}
