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
    let a:Arguments, settings:Settings, profile:Profile, name:String, root:OutputRoot, volume:Volume?
    let seed:String, old:[String:String]
    var expected = [Int:String]()
    init(_ args:Arguments,settings:Settings) throws {
        a = args; self.settings = settings
        profile = try settings.profile(a["profile"])
        name = a["profile"] ?? (settings.root["default_profile"] as? String ?? "")
        seed = a["seed"] ?? runID
        guard a["seed"] == nil || (profile.order == "shuffle" && UUID(uuidString:seed) != nil) else { throw invalid("Supply the shuffle seed from your plan.") }
        if let folder = a["output"] {
            guard a["volume"] == nil else { throw invalid("Use one destination.") }
            volume = nil; old = [:]
            root = try OutputRoot(URL(fileURLWithPath:folder,isDirectory:true))
        } else {
            guard let label = a["volume"] else {
                response.payload["media"] = try Volume.list()
                throw Failure(message:"Select a removable volume with --volume or use --output.",code:"media.selection_required")
            }
            let card = try Volume(label)
            if let saved = settings.media[label], saved["uuid"] as? String != card.uuid || saved["capacity"] as? Int != card.size {
                throw Failure(message:"Registered medium replaced.",code:"media.changed")
            }
            if let id = profile.raw["volume_uuid"] as? String, id != card.uuid { throw Failure(message:"Registered volume mismatch.",code:"media.changed") }
            if let disk = profile.raw["disk_uuid"] as? String, disk != card.partition {
                throw Failure(message:"Registered partition mismatch.",code:"media.changed")
            }
            volume = card; root = try OutputRoot(card.url,replacement:true)
            try card.protect(settings)
            old = try card.snapshot()
        }
        for area in [stateDir,cacheDir,settings.work,settings.recordings] where overlap(root.url,area) {
            throw Failure(message:"The destination overlaps managed storage.",code:"storage.protected")
        }
        if volume == nil { try root.protectOriginals() }
    }

    func run(_ prep:Preparation,preview:Bool) throws {
        try root.check()
        try settings.checkDrive("work_dir")
        let flat = profile.order == "shuffle" || profile.layout == "flat"
        let rows = ordered(prep.selection,profile:profile,seed:seed)
        let byOrdinal = Dictionary(uniqueKeysWithValues:zip(prep.selection.rows.map(\.ordinal),prep.items))
        let counts = Dictionary(grouping:rows,by:\.group).mapValues(\.count)
        var numbers = [Int:Int](), owners = [String:Int](), paths = Set<String>()
        var planned = [Object](), deliveries = [Delivery]()
        var audio = [URL:(AudioSpec,String,String)]()
        var failed = false
        var required:Int64 = 0
        let width = max(3,String(rows.count).count)
        for (i,row) in rows.enumerated() {
            try cancellation.check()
            let collection = row.collection
            let playlist = collection.kind == .playlist
            guard !volumeOverlap(row.track.location) else { throw Failure(message:"Cannot replace an input volume.",code:"media.source") }
            numbers[row.group,default:0] += 1
            let number = numbers[row.group]!
            var record = byOrdinal[row.ordinal]!
            record["write_ordinal"] = i+1
            do {
                guard let input = prep.files[row.ordinal] else { record["operation"] = "pending"; planned.append(record); continue }
                if audio[input] == nil {
                    guard let st = try entryInfo(input),st.st_mode & S_IFMT == S_IFREG else { throw invalid("Missing source.") }
                    audio[input] = (try inspect(input),try fingerprint(input),stamp(st))
                }
                let (spec,hash,stamp) = audio[input]!
                let token = hash + ":" + stamp
                if let first = expected[row.ordinal],first != token { throw Failure(message:"Changed source.") }
                expected[row.ordinal] = token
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
                guard !overlap(dest,input) else { throw invalid("Cannot use source as output.") }
                var receipt:Object = ["hash":hash,"key":row.key,"settings":profile.raw,"artist":settings.artist,
                    "track":row.data,"number":number,"count":counts[row.group]!,"path":dest.path,"root":"\(root.device):\(root.inode)"]
                receipt["encoder_quality"] = action.target.quality
                let key = digest(try encoded(receipt))
                let evidence = jobs.appendingPathComponent("check-\(key).json")
                var existing:String?
                record["relative_path"] = relative
                record["operation"] = action.copy ? "copy" : "convert"
                record["constraints"] = action.reasons
                record["input_audio"] = spec.data
                record["output_audio"] = action.target.data
                record["input_sha256"] = hash
                if volume == nil {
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
                            var actual = try found == hash ? spec : inspect(dest)
                            try action.verifyTags(actual,row)
                            actual.quality = action.target.quality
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
                }
                if existing == nil {
                    guard let size = try entryInfo(input)?.st_size else { throw invalid("Source unavailable.") }
                    let seconds = row.bounds.valid ? row.bounds.duration : 0
                    guard seconds < 1e8 else { throw invalid("Invalid duration.") }
                    let estimate = action.copy ? size : Int64(seconds * Double(action.target.kbps > 0 ? action.target.kbps * 125 : action.target.rate * action.target.channels * 4))
                    required += estimate + 65536
                }
                record["state"] = existing == nil ? "planned" : "existing"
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
        response.payload["mode"] = volume == nil ? "folder" : "replace"
        response.payload["volume"] = volume?.data
        response.payload["erase"] = volume == nil ? nil : old.keys.sorted()
        response.payload["destination"] = root.url.path
        response.payload["profile"] = name
        if profile.order == "shuffle" { response.payload["seed"] = seed }
        response.payload["estimated_bytes"] = json(deliveries.count == rows.count ? required : nil)
        guard !failed else { throw Failure(message:"Resolve all unavailable or conflicting outputs.",code:"output.blocked") }
        try capacityBudget(settings:settings,recording:prep.seconds,stage:required,output:volume == nil ? root.url : nil)
        let space = try volume.map { Int64($0.size) } ?? capacity(root.url)
        guard space >= required else { throw Failure(message:"Insufficient destination space.",code:"capacity.insufficient") }
        if preview { return }
        if volume == nil && response.approvals {
            try response.confirmEvent("folder")
            try root.check()
            try prep.verify(settings)
        }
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
                try fm.copyItem(at:d.source,to:input)
                guard try fingerprint(input) == d.hash else { throw Failure(message:"Input changed.") }
                let file = work.appendingPathComponent("output-\(i)."+d.action.target.ext)
                let actual = try d.action.render(input:input,to:file,row:d.row,profile:profile,artist:settings.artist,
                    playlistOrdinal:d.number,total:counts[d.row.group]!,recorded:d.record["action"] as? String == "reuse")
                try fm.removeItem(at:input)
                d.staged = file
                d.record["output_audio"] = actual.data
                d.record["sha256"] = try fingerprint(file)
                let unit = Int64(volume?.allocation ?? 4096)
                guard let size = try entryInfo(file)?.st_size,size > 0 else { throw invalid("Invalid staged output.") }
                bytes += ((size+unit-1)/unit+1)*unit
            } else { d.record["sha256"] = d.existing }
            deliveries[i] = d
            response.progress("stage",i+1,rows.count,row:d.record)
        }
        response.payload["items"] = deliveries.map(\.record)
        if let volume {
            try volume.verify()
            guard try volume.snapshot() == old else { throw Failure(message:"Media contents changed.") }
            let allowed = try capacity(root.url) + old.keys.reduce(Int64(0)) { n,p in
                n + (try entryInfo(root.url.appendingPathComponent(p))?.st_size ?? 0)
            }
            guard allowed >= bytes else { throw Failure(message:"Insufficient usable space.") }
            try settings.unchanged()
            try settings.checkDrive("work_dir")
            try volume.protect(settings)
            response.payload["required_bytes"] = bytes
            if response.approvals { try response.confirmEvent("erase",label:volume.label) }
            else { try volume.confirm(old,profile:name,count:rows.count) }
        } else if try capacity(root.url) < bytes { throw Failure(message:"Insufficient free space.") }
        try prep.verify(settings)
        try privateFile(encoded(response.payload),jobs.appendingPathComponent(runID+".plan.json"))
        try volume?.verify()
        for d in deliveries {
            try d.verifySource()
            if let file = d.staged {
                guard try fingerprint(file) == d.record["sha256"] as? String else { throw Failure(message:"Staged file changed.") }
            } else { guard try fingerprint(d.destination) == d.existing else { throw Failure(message:"Existing file changed.") } }
        }
        if volume == nil { try root.protectOriginals() }
        try cancellation.check()
        defer { response.payload["items"] = deliveries.map(\.record) }
        if let volume {
            try volume.erase(old,root:root) {
                try volume.protect(settings)
                try settings.unchanged()
                try settings.checkDrive("work_dir")
                for d in deliveries {
                    try d.verifySource()
                    guard let file = d.staged,try fingerprint(file) == d.record["sha256"] as? String else {
                        throw Failure(message:"Transfer source changed before erase.",code:"source.changed")
                    }
                }
            }
            response.payload["media_state"] = "erased"
        }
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
            response.payload["new"] = added
            response.payload["existing"] = i+1-added
        }
        try volume?.verify()
        try root.check()
        for d in deliveries {
            guard try fingerprint(d.destination) == d.record["sha256"] as? String else {
                throw Failure(message:"Output changed during transfer.",code:"output.unconfirmed")
            }
        }
        response.payload["items"] = deliveries.map(\.record)
        if volume != nil { response.payload["media_state"] = "verified" }
        try settings.checkDrive("work_dir")
        for d in deliveries {
            if let file = d.staged, try fingerprint(file) == d.record["sha256"] as? String { try fm.removeItem(at:file) }
        }
        guard rmdir(work.path) == 0 else { throw Failure(message:"Check remaining work files.") }
    }
    private func volumeOverlap(_ source:URL?) -> Bool {
        guard let volume,let source else { return false }
        return overlap(volume.url,source) || (try? entryInfo(source.resolvingSymlinksInPath())?.st_dev) == volume.device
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
