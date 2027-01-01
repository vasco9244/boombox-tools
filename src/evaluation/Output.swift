import Foundation
import Darwin

private struct Delivery {
    let row:Occurrence, source:URL, parts:[String], hash:String, sourceStamp:String
    let action:Conversion, number:Int
    var evidence:URL!, destination:URL!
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
    let a:Arguments, settings:Settings, profile:Profile, name:String
    let prior:PreparedWrite?
    let seed:String
    var needsChoice = false
    var expected = [Int:String]()
    init(_ args:Arguments,settings:Settings) throws {
        a = args; self.settings = settings
        prior = try a["prepared"].map(PreparedWrite.load)
        profile = try settings.profile(a["profile"] ?? prior?.profile)
        name = a["profile"] ?? prior?.profile ?? (settings.root["default_profile"] as? String ?? "")
        seed = a["seed"] ?? prior?.seed ?? runID
        guard a["seed"] == nil || (profile.order == "shuffle" && UUID(uuidString:seed) != nil) else { throw invalid("Supply the shuffle seed from your plan.") }
        guard a["stage"] == nil || ((prior == nil || a.dry) && a["output"] == nil) else { throw invalid("Use --stage without a destination. Inspect prepared files with --dry-run.") }
    }

    var candidate:String? { a["output"] ?? settings.root["output"] as? String }
    var plannedToken = ""

    private func destination() throws -> String {
        if !response.machine, isatty(0)==1,isatty(1)==1 {
            if let path = candidate { report("Candidate  "+clean(path)) }
            report("Enter output folder, use for the candidate, or cancel:")
            guard let line = OrphanPlan.readTerminalLine(from:0), !line.isEmpty, line != "cancel" else {
                throw Failure(message:"Cancelled.",exitCode:130)
            }
            if line != "use" { return line }
        }
        guard let path = candidate else {
            throw Failure(message:"Choose a directory with --prepared ID --output DIRECTORY.",code:"output.required")
        }
        return path
    }
    private func choose(_ token:String, root:OutputRoot) throws -> String {
        if let expected = a["plan-id"], expected != token {
            throw Failure(message:"Output or selection changed. Preview again.",code:"preview.changed")
        }
        let answer:String
        if !needsChoice {
            answer = "add"
        } else if response.approvals { answer = try response.confirmEvent("choice") }
        else {
            guard !response.machine,isatty(0)==1,isatty(1)==1 else {
                throw Failure(message:"Choose an action interactively.",code:"output.approval_required")
            }
            printPlan(response.payload)
            report("The output folder is not empty. Erase everything inside, including later additions and changes? Erased contents cannot be restored. Space may still be insufficient after erasure.")
            report("Type add to keep existing files, empty to erase everything and write, or cancel.")
            answer = OrphanPlan.readTerminalLine(from:0) ?? ""
        }
        guard ["add","empty"].contains(answer) else { throw Failure(message:"Cancelled.",exitCode:130) }
        try settings.unchanged()
        try root.check()
        return answer

    }
    func run(_ prep:Preparation,preview:Bool) throws {
        let stagingOnly = a["stage"] != nil
        if prior != nil && preview && !a.dry && prep.pending.isEmpty { return }
        if prior != nil && !preview {
            for field in ["written","verified","deleted"] { response.payload[field] = 0 }
            response.payload["unconfirmed"] = prep.selection.rows.count
        }
        if prior != nil && !prep.pending.isEmpty { throw PreparedWrite.changed }
        let initial = preview && prior == nil
        let inspectCandidate = a.dry && !stagingOnly && prior == nil && candidate != nil
        try settings.checkDrive("work_dir")
        let flat = profile.order == "shuffle" || profile.layout == "flat"
        let rows = ordered(prep.selection,profile:profile,seed:seed)
        let byOrdinal = Dictionary(uniqueKeysWithValues:zip(prep.selection.rows.map(\.ordinal),prep.items))
        let counts = Dictionary(grouping:rows,by:\.group).mapValues(\.count)
        var numbers = [Int:Int](), owners = [String:Int](), paths = Set<String>()
        var planned = [Object](), deliveries = [Delivery]()
        var audio = [URL:(AudioSpec,String,String)]()
        var failed = false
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
                record["relative_path"] = relative
                record["operation"] = action.copy ? "copy" : "convert"
                record["format_reason"] = action.copy ? "supported" : "unsupported"
                record["input_audio"] = input == nil ? ["codec":"alac"] : spec.data
                record["output_audio"] = input == nil ? ["codec":action.target.codec] : action.target.data
                guard let input else {
                    record["state"] = "pending"
                    planned.append(record)
                    continue
                }
                record["constraints"] = action.reasons
                record["input_sha256"] = hash
                record["state"] = "planned"
                deliveries.append(Delivery(row:row,source:input,parts:parts,hash:hash,sourceStamp:stamp,action:action,
                    number:number,record:record))
            } catch {
                record["state"] = record["state"] ?? "unavailable"
                record["reason"] = (error as? Failure)?.code ?? "conversion.failed"
                record["detail"] = error.localizedDescription
                failed = true
            }
            planned.append(record)
        }
        response.payload["items"] = planned
        response.payload["profile"] = name
        response.payload["layout"] = profile.layout
        response.payload["order"] = profile.order
        if profile.order == "shuffle" { response.payload["seed"] = seed }
        var seen = Set<Int>(), samples = [String]()
        for (row,plan) in zip(rows,planned) {
            if let path = plan["relative_path"] as? String, flat ? samples.count < 3 : seen.insert(row.group).inserted { samples.append(path) }
        }
        response.payload["examples"] = samples
        let binding:Object = ["profile":name,"settings":profile.raw,"artist":settings.artist,
            "storage":try settings.storageID(),"selection":prep.selection.id,"rows":rows.map(\.data),
            "paths":planned.map { $0.filter { ["relative_path","input_sha256","action","recording_id"].contains($0.key) } }]
        let key = try digest(encoded(binding))
        response.payload["planned_conversions"] = planned.filter { $0["operation"] as? String == "convert" }.count
        response.payload["candidate"] = json(candidate)
        response.payload["phase"] = "preparation"
        response.payload["plan_id"] = key
        guard !failed,!rows.isEmpty else { throw Failure(message:"Resolve all unavailable outputs.",code:"output.blocked") }
        if initial || prior != nil { plannedToken = key }
        if initial {
            try capacityBudget(settings:settings,recording:prep.seconds,stage:0)
            if stagingOnly, let requested = a["plan-id"], requested != key { throw Failure(message:"Prepare again.",code:"preview.changed") }
            if !inspectCandidate { return }
            if a["output"] == nil, let path = candidate, !fm.fileExists(atPath:path) { return }
        }
        if preview && !a.dry { return }
        let work = settings.work.appendingPathComponent(prior?.job ?? runID)
        if !inspectCandidate {
            guard deliveries.count == rows.count else { throw PreparedWrite.changed }
            try stage(&deliveries,work:work,key:key,counts:counts,selection:prep.selection.id)
            for d in deliveries { try d.verifySource() }
            try prep.verify(settings)
            response.payload["items"] = deliveries.map(\.record)
            response.payload["phase"] = "ready"
            response.payload["mode"] = "preparation"
            if !a.dry {
                response.send("ready",response.payload)
                if !response.machine {
                    report("Prepared  \(rows.count) tracks / \(response.payload["total_duration_seconds"]!) seconds / \(response.payload["file_bytes"]!) bytes")
                    report("Retry with write --prepared \(response.payload["prepared_id"]!) --output DIRECTORY")
                }
            }
            if stagingOnly { return }
        }
        try planFolder(&deliveries,prep:prep,counts:counts,ready:!inspectCandidate)
    }

    private func stage(_ deliveries:inout [Delivery],work:URL,key:String,counts:[Int:Int],selection:String) throws {
        if let prior {
            guard prior.binding == key, prior.hashes.count == deliveries.count else { throw PreparedWrite.changed }
            _ = try PreparedWrite.load(prior.id).inspect(settings)
        } else {
            var scratch:Int64 = 0
            for d in deliveries {
                guard let size = try entryInfo(d.source)?.st_size else { throw PreparedWrite.changed }
                scratch = try OutputSpace.sum(scratch,size)
            }
            try capacityBudget(settings:settings,recording:0,stage:scratch)
            try realDirectory(settings.work,create:settings.root["work_dir"] == nil)
            guard mkdir(work.path,0o700) == 0 else { throw Failure(message:"Cannot create staging folder.") }
            response.progress("stage",0,deliveries.count)
        }
        var total:Int64 = 0, hashes = [String]()
        var temporary = [URL]()
        var committed = false
        defer {
            if prior == nil && !committed {
                for url in temporary { _ = unlink(url.path) }
                _ = rmdir(work.path)
            }
        }
        for i in deliveries.indices {
            try cancellation.check()
            var d = deliveries[i]
            let file = work.appendingPathComponent("output-\(i)."+d.action.target.ext)
            let actual:AudioSpec
            if let prior {
                guard file.lastPathComponent == prior.files[i] else { throw PreparedWrite.changed }
                actual = try inspect(file)
            } else {
                let input = work.appendingPathComponent("input-\(i)."+d.source.pathExtension)
                // Stage only the data fork. Copying xattrs may implicitly open
                // an unrelated sidecar on exFAT and even fail before rendering.
                guard copyfile(d.source.path,input.path,nil,
                    copyfile_flags_t(COPYFILE_DATA | COPYFILE_EXCL | COPYFILE_NOFOLLOW)) == 0 else {
                    throw Failure(message:"Cannot stage the source audio.")
                }
                temporary.append(input)
                guard try fingerprint(input) == d.hash else { throw Failure(message:"Input changed.") }
                temporary.append(file)
                actual = try d.action.render(input:input,to:file,row:d.row,profile:profile,artist:settings.artist,
                    playlistOrdinal:d.number,total:counts[d.row.group]!,recorded:d.record["action"] as? String == "reuse")
                try fm.removeItem(at:input)
            }
            guard let info = try entryInfo(file),info.st_size > 0,info.st_mode & S_IFMT == S_IFREG else { throw PreparedWrite.changed }
            let hash = try prior?.hashes[i] ?? fingerprint(file)
            hashes.append(hash)
            total = try OutputSpace.sum(total,info.st_size)
            d.staged = file
            d.record["output_audio"] = actual.data
            d.record["sha256"] = hash
            d.record["prepared_sha256"] = hash
            d.record["bytes"] = info.st_size
            deliveries[i] = d
            if prior == nil { response.progress("stage",i+1,deliveries.count,row:d.record) }
        }
        let id:String
        if let prior { id = prior.id }
        else {
            id = try PreparedWrite.register(["selection":selection,"profile":name,"seed":seed,
                "binding":key,"hashes":hashes],settings:settings,work:work,files:deliveries.compactMap(\.staged))
        }
        PreparedWrite.State.ready.report()
        committed = true
        response.payload["file_bytes"] = total
        response.payload["prepared_id"] = id
        response.payload["prepared_reused"] = prior != nil
        response.payload["converted"] = prior == nil ? deliveries.filter { !$0.action.copy }.count : 0
    }

    private func planFolder(_ deliveries:inout [Delivery],prep:Preparation,counts:[Int:Int],ready:Bool) throws {
        // Keep plan rows intact until the choice has been made. Every live exit,
        // including cancellation and failures before the first publish, instead
        // reports only writes and final readbacks observed in this execution.
        if !a.dry {
            for field in ["written","verified","deleted"] { response.payload[field] = 0 }
            response.payload["unconfirmed"] = deliveries.count
        }
        defer {
            if !a.dry {
                response.payload["add"] = nil
                response.payload["empty"] = nil
                response.payload["new"] = response.payload["written"]
                response.payload["existing"] = deliveries.filter { $0.record["state"] as? String == "existing_verified" }.count
                response.payload["items"] = deliveries.map { d -> Object in
                    var row = d.record
                    let state = row["state"] as? String
                    // A refused add is a planning rejection. Preserve the actionable
                    // conflict, never carry that diagnostic across an erase decision.
                    if state == "conflict" && response.payload["phase"] as? String == "blocked" {
                        row["written"] = false
                        row["verified"] = false
                        return row
                    }
                    if state != "saved_verified" && state != "existing_verified" { row["state"] = "unconfirmed" }
                    if row.removeValue(forKey:"conflict") != nil { row["reason"] = nil }
                    row["written"] = row["written"] as? Bool ?? false
                    row["verified"] = state == "saved_verified" || state == "existing_verified"
                    return row
                }
            }
        }
        let path = try a.dry ? (candidate ?? "") : destination()
        guard !path.isEmpty else { throw invalid("Choose an output directory.") }
        let root = try OutputRoot(storageURL(URL(fileURLWithPath:path,isDirectory:true)))
        try root.protectStorage(settings)
        try root.protectOriginals()
        needsChoice = try !root.isEmpty()
        let rows = prep.selection.rows
        response.payload["mode"] = "folder"
        response.payload["phase"] = "destination"
        response.payload["destination"] = root.url.path
        response.payload["destination_device"] = String(root.device)
        response.payload["destination_inode"] = String(root.inode)
        response.payload["requested_destination"] = try root.confirmedRequest(path)
        response.payload["choice_required"] = needsChoice
        let identity:Object = ["plan":plannedToken,"prepared":json(prior?.id),
            "folder":root.url.path.precomposedStringWithCanonicalMapping,"device":Int(root.device),"inode":String(root.inode),
            "volume":(try? root.url.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString) ?? ""]
        let token = try digest(encoded(identity))
        response.payload["plan_id"] = token
        var planned = response.payload["items"] as! [Object]
        var conflict = false
        response.payload["capacity_phase"] = "allocation"
        let volume = try OutputSpace(fd:root.fd)
        var addition = OutputBudget(volume), replacement = OutputBudget(volume)
        for i in deliveries.indices {
            var d = deliveries[i]
            let row = d.row, parts = d.parts, input = d.source, hash = d.hash, action = d.action
            let dest = root.url.appendingPathComponent(parts.joined(separator:"/"))
            let playlist = row.collection.kind == .playlist, number = d.number
            var record = d.record
            guard !overlap(root.url,input) else { throw invalid("Cannot use source as output.") }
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
                        let actual = try inspect(dest)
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
            d.existing = existing
            d.destination = dest
            d.evidence = evidence
            if existing != nil { record["state"] = "existing" }
            d.record = record
            deliveries[i] = d
            planned[record["write_ordinal"] as! Int - 1] = record
            if let bytes = record["bytes"] as? Int64 {
                try replacement.include(size:bytes,parts:parts)
                if existing == nil { try addition.include(size:bytes,parts:parts) }
            }
        }
        response.payload["items"] = planned
        response.payload["allocation_unit"] = volume.unit
        let retained = deliveries.filter { $0.existing != nil }.count
        func option(_ budget:OutputBudget,erase:Bool) throws -> Object {
            let need = try budget.total()
            let balance = OutputSpace.Balance(erase ? volume.total : volume.free,required:need)
            var reason = erase ? (needsChoice ? "" : "output.empty") : (conflict ? "output.conflict":"")
            if ready && reason.isEmpty {
                reason = balance.reason
            }
            var data:Object = ["allowed":reason.isEmpty,"reason":reason,"new":json(!erase && conflict ? nil:rows.count-(erase ? 0:retained)),
                "existing":erase ? 0:retained,"conversions":ready ? 0:response.payload["planned_conversions"]!,
                "required_bytes":json(ready ? need:nil),"allocated_audio_bytes":json(ready ? budget.audio:nil),
                "overhead_bytes":json(ready ? budget.overhead:nil),"shortfall_bytes":json(ready ? balance.shortfall:nil)]
            if erase {
                data["total_bytes"] = json(volume.total)
                data["total_remaining_bytes"] = json(ready ? balance.remaining:nil)
            } else { data["available_bytes"] = json(volume.free) }
            return data
        }
        response.payload["add"] = try option(addition,erase:false)
        response.payload["empty"] = try option(replacement,erase:true)
        if a.dry { return }
        try privateFile(encoded(response.payload),jobs.appendingPathComponent(runID+".plan.json"))
        let chosen = try choose(token,root:root)
        let replacing = chosen == "empty"
        response.payload["operation"] = chosen
        if !replacing && conflict {
            response.payload["phase"] = "blocked"
            throw Failure(message:"Existing output conflicts with this write.",code:"output.conflict")
        }
        let budget = replacing ? replacement:addition
        let bytes = try budget.total()
        response.payload["allocated_audio_bytes"] = budget.audio
        response.payload["overhead_bytes"] = budget.overhead
        response.payload["required_bytes"] = bytes
        try prep.verify(settings)
        response.progress("validate",0,rows.count)
        #if EVALUATION_FIXTURES
        // Deterministic rendezvous for changes after consent and before revalidation.
        if let marker = environment["BB_TEST_VALIDATED_INPUT"] {
            let deadline = now()+15
            while !fm.fileExists(atPath:marker) {
                try cancellation.check()
                guard now() < deadline else { throw invalid("Fixture timed out.") }
                usleep(10000)
            }
        }
        #endif
        for d in deliveries {
            try d.verifySource()
            if !replacing, let existing = d.existing {
                let dir = try root.directory(Array(d.parts.dropLast()),create:false)
                defer { close(dir) }
                guard try fingerprint(d.destination,parent:dir) == existing else { throw Failure(message:"Existing file changed.",code:"output.changed") }
            }
        }
        guard let id = response.payload["prepared_id"] as? String else { throw PreparedWrite.changed }
        let readySet = try PreparedWrite.load(id)
        _ = try readySet.inspect(settings)
        try root.protectOriginals()
        try settings.unchanged()
        try settings.checkDrive("work_dir")
        try root.check()
        try cancellation.check()
        _ = try root.confirmedRequest(path)
        let entered = response.payload[chosen] as! Object
        if let reason = entered["reason"] as? String, !reason.isEmpty {
            response.payload["capacity_phase"] = replacing ? "before_erase":"before_write"
            for k in ["available_bytes","total_bytes","shortfall_bytes","total_remaining_bytes"] { response.payload[k] = entered[k] }
            if reason == "capacity.unknown" { throw OutputSpace.unknown }
            throw Failure(message:"Insufficient capacity. Choose another folder.",code:reason)
        }
        if replacing {
            try root.clear(required:bytes,space:volume)
            #if EVALUATION_FIXTURES
            if environment["BB_TEST_POST_ERASE"] == "1" {
                try privateFile(Data("regenerated".utf8),root.url.appendingPathComponent(".DS_Store"))
            }
            #endif
            for i in deliveries.indices { deliveries[i].existing = nil }
        }
        try root.check()
        try volume.check(fd:root.fd,required:bytes,phase:replacing ? "after_erase":"before_write")
        response.progress("verified",0,rows.count)
        var added = 0
        for i in deliveries.indices {
            try cancellation.check()
            var d = deliveries[i]
            let hash = d.existing ?? (d.record["sha256"] as! String)
            d.record["sha256"] = hash
            if d.record.removeValue(forKey:"conflict") != nil { d.record["reason"] = nil }
            deliveries[i].record["state"] = "unconfirmed"
            if d.existing == nil, let staged = d.staged {
                try root.publish(staged,parts:d.parts,hash:hash,row:d.record)
                added += 1
                response.payload["written"] = added
                d.record["written"] = true
                deliveries[i] = d
                #if EVALUATION_FIXTURES
                if environment["BB_TEST_STOP_WRITE"] == String(added) { throw Failure(message:"Stopped after publish.",code:"output.changed") }
                #endif
            }
            try root.check()
            guard try fingerprint(d.destination) == hash else { throw Failure(message:"Readback failed.",code:"output.unconfirmed") }
            if d.existing == nil {
                let key = String(d.evidence.deletingPathExtension().lastPathComponent.dropFirst(6))
                let bytes = try encoded(["key":key,"output":hash,"run_id":runID])
                try bytes.write(to:d.evidence,options:.atomic)
            }
            d.record["state"] = "unconfirmed"
            deliveries[i] = d
            response.progress("verified",i+1,rows.count,row:d.record)
            response.payload["new"] = added
            response.payload["existing"] = i+1-added
        }
        try root.check()
        #if EVALUATION_FIXTURES
        if response.approvals && environment["BB_TEST_READBACK_SYNC"] == "1" {
            response.send("before_readback",[:])
            guard OrphanPlan.readTerminalLine(from:0) == runID else { throw invalid("Missing fixture acknowledgement.") }
        }
        #endif
        // Only the last readback creates a confirmed job row. Continue past
        // individual failures, without following replaced parent directories.
        var confirmed = 0
        for i in deliveries.indices {
            try cancellation.check()
            try root.check()
            var d = deliveries[i]
            do {
                let parent = try root.directory(Array(d.parts.dropLast()),create:false)
                defer { close(parent) }
                guard try fingerprint(d.destination,parent:parent) == d.record["sha256"] as? String else {
                    throw Failure(message:"Output mismatch.")
                }
            } catch {
                try cancellation.check()
                deliveries[i].record["reason"] = "output.unconfirmed"
                continue
            }
            d.record["state"] = d.existing == nil ? "saved_verified" : "existing_verified"
            try privateFile(encoded(d.record),jobs.appendingPathComponent("\(runID).\(i+1).json"))
            deliveries[i] = d
            confirmed += 1
            response.payload["verified"] = confirmed
            response.payload["unconfirmed"] = rows.count-confirmed
            #if EVALUATION_FIXTURES
            if environment["BB_TEST_STOP_VERIFY"] == String(confirmed) { throw Failure(message:"Stopped after readback.",code:"output.changed") }
            #endif
        }
        try root.check()
        if confirmed != rows.count {
            let missed = deliveries.filter { $0.record["state"] as? String == "unconfirmed" }.map(\.record)
            try privateFile(encoded(["unconfirmed":missed]),jobs.appendingPathComponent(runID+".partial.json"))
            throw Failure(message:"Output changed during transfer. Check unconfirmed tracks before retrying.",code:"output.unconfirmed")
        }
        response.payload["items"] = deliveries.map(\.record)
        if replacing { response.payload["media_state"] = "verified" }
        PreparedWrite.State.inactive.report(complete:true)
        response.payload["cleanup_pending"] = (try? readySet.inspect(settings,retire:true)) ?? 1
    }
}

// Dry-run resolves the nearest existing ancestor without creating any folders.
// Group concurrent reservations by device, including temporary PCM and the new take.
func capacityBudget(settings:Settings,recording:Double,stage:Int64) throws {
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
        needs[dev] = try OutputSpace.sum(needs[dev,default:0],bytes)
    }
    guard recording >= 0,recording < 1e8 else { throw invalid("Invalid recording duration.") }
    let takes = Int64(recording.rounded(.up))*48000*2*4
    try add(settings.work,OutputSpace.sum(stage,takes*2))
    try add(settings.recordings,takes)
    for (dev,bytes) in needs where free[dev,default:0] < bytes {
        throw Failure(message:"Insufficient free space on shared storage.",code:"capacity.insufficient")
    }
    response.payload["reservations_bytes"] = needs.values.sorted()
    response.payload["reservations"] = needs.keys.sorted().map { dev -> Object in
        ["paths":paths[dev] ?? [],"required_bytes":needs[dev] ?? 0,"available_bytes":free[dev] ?? 0]
    }
}
