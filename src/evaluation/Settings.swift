import Darwin
import Foundation
import CryptoKit

func digest(_ data:Data) -> String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }
func fingerprint(_ url:URL, parent:Int32 = AT_FDCWD) throws -> String {
    let path = parent == AT_FDCWD ? url.path : url.lastPathComponent
    var hash = SHA256()
    let fd = openat(parent,path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw Failure(message:"Cannot open \(url.path)") }
    let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    defer { try? handle.close() }
    var before = stat(), after = stat()
    guard fstat(fd,&before) == 0, before.st_mode & S_IFMT == S_IFREG else { throw Failure(message:"Not a regular file.") }
    while let bytes = try handle.read(upToCount:262144), !bytes.isEmpty {
        try cancellation.check()
        hash.update(data:bytes)
    }
    guard fstatat(parent,path,&after,AT_SYMLINK_NOFOLLOW) == 0, before.st_dev == after.st_dev, before.st_ino == after.st_ino,
          before.st_size == after.st_size, before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
          before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
          before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw Failure(message:"File changed.") }
    return hash.finalize().map { String(format:"%02x",$0) }.joined()
}

// Fold only Darwin's own aliases. Never resolve an arbitrary user link as
// a way of accepting it. Directory and volume checks still run separately.
func storageURL(_ url:URL) -> URL {
    var parts = url.path.split(separator:"/").filter { $0 != "." }
    if let root = parts.first, (root == "tmp" || root == "var"),
       (try? fm.destinationOfSymbolicLink(atPath:"/"+root)) == "private/"+root {
        parts.insert("private",at:0)
    }
    return URL(fileURLWithPath:"/"+parts.joined(separator:"/"),isDirectory:true)
}

func realDirectory(_ dir:URL, create:Bool = false) throws {
    try checkOutputVolume(dir)
    var st = stat()
    if lstat(dir.path,&st) != 0 {
        guard errno == ENOENT, create, dir.path != "/" else { throw Failure(message:"Directory unavailable: \(dir.path)") }
        try realDirectory(dir.deletingLastPathComponent(),create:true)
        try MusicImport.privateDirectory(dir)
    }
    guard lstat(dir.path,&st) == 0, st.st_mode & S_IFMT == S_IFDIR,
          !dir.pathComponents.contains(".."), storageURL(dir).path == storageURL(dir.resolvingSymlinksInPath()).path else {
        throw Failure(message:"Directory changed or linked: \(dir.path)")
    }
}

func overlap(_ a:URL, _ b:URL) -> Bool {
    let paths = [a,b].map { MusicImport.canonical($0).path.precomposedStringWithCanonicalMapping.lowercased().split(separator:"/") }
    return paths[0].starts(with:paths[1]) || paths[1].starts(with:paths[0])
}
func privateFile(_ bytes:Data, _ url:URL) throws {
    try realDirectory(url.deletingLastPathComponent(),create:true)
    try bytes.write(to:url,options:.withoutOverwriting)
}
let environment = ProcessInfo.processInfo.environment
let home = URL(fileURLWithPath: environment["HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory())
let stateDir = storageURL(personalURL.deletingLastPathComponent())
let cacheDir = storageURL(environment["XDG_CACHE_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath:$0) : nil } ??
    home.appendingPathComponent(".cache")).appendingPathComponent("boombox-tools")
let jobs = stateDir.appendingPathComponent("jobs")
func jsonObject(_ data:Data) throws -> Object { try MusicImport.object(JSONSerialization.jsonObject(with:data)) }
func positiveInt(_ value:Any?) -> Int? {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), let i = value as? Int, i > 0 else { return nil }
    return i
}
// Only used to positively identify an obsolete file. Never used by the encoder.
private struct OldProfile {
    let formats:[String], preferred:String, layout:String, order:String, raw:Object
    static let codecs = ["mp3","aac","alac","flac"]
    static let limits:Set<String> = ["max_sample_rate","max_bit_depth","max_channels","max_bitrate"]
    func limit(_ name:String, for codec:String) -> Int? {
        (raw["limits"] as? [String:Object])?[codec]?[name] as? Int ?? raw[name] as? Int
    }
    private static func validateMedia(_ p:Object) throws {
        if let label = p["volume"] {
            guard let value = label as? String, Preferences.valid(value),
                  ![".",".."].contains(value), !value.contains("/"), !value.contains(":") else {
                throw invalid("Invalid volume label.")
            }
        }
        for key in ["volume_uuid","disk_uuid"] where p[key] != nil {
            guard let value = p[key] as? String, UUID(uuidString:value) != nil else {
                throw invalid("Invalid \(key).")
            }
        }
        guard p["disk_uuid"] == nil || p["volume_uuid"] != nil else { throw invalid("Missing volume_uuid.") }
    }
    private static func validateLimits(_ c:Object) throws {
        for k in Self.limits where c[k] != nil {
            let error = invalid("Invalid limit for \(k).")
            guard let v = positiveInt(c[k]) else { throw error }
            switch k {
            case "max_sample_rate": guard (8000...384000).contains(v) else { throw error }
            case "max_bit_depth": guard [16,24,32].contains(v) else { throw error }
            case "max_channels": guard (1...32).contains(v) else { throw error }
            default: guard (8...9999).contains(v) else { throw error }
            }
        }
    }
    // Validate the complete v1 input before any v2 fields can hide invalid values.
    static func validateLegacy(_ p:Object) throws -> String {
        let keys:Set<String> = ["format","quality","bitrate","max_bitrate","max_sample_rate","max_bit_depth",
            "volume","volume_uuid","disk_uuid","channels","order","layout","passthrough","copy_only"]
        guard Set(p.keys).isSubset(of:keys) else { throw invalid("Unknown legacy profile field.") }
        guard let codec = p["format"] as? String, codecs.contains(codec) else { throw invalid("Invalid legacy format.") }
        try validateMedia(p)
        try validateLimits(p)
        guard let order = (p["order"] ?? "ascending") as? String, ["ascending","descending","shuffle"].contains(order),
              (p["layout"] ?? "preserve") as? String == (order == "shuffle" ? "flat" : "preserve") else {
            throw invalid("Check legacy order and layout.")
        }
        guard let channels = (p["channels"] ?? "preserve") as? String,
              ["stereo","exclude","preserve"].contains(channels) else { throw invalid("Invalid legacy channels.") }
        guard let pass = (p["passthrough"] ?? [String]()) as? [String],
              Set(pass).count == pass.count, Set(pass).isSubset(of:codecs) else { throw invalid("Invalid legacy passthrough.") }
        guard let only = (p["copy_only"] ?? false) as? NSNumber, CFGetTypeID(only) == CFBooleanGetTypeID() else {
            throw invalid("Expected a boolean for copy_only.")
        }
        if only.boolValue && (channels == "stereo" || p["bitrate"] != nil || p["quality"] != nil) {
            throw invalid("copy_only conflicts with stereo mixing or encoding options.")
        }
        if let q = p["quality"], codec != "mp3" || q as? String != "V0" || p["bitrate"] != nil {
            throw invalid("Legacy quality requires MP3 V0 without a fixed bitrate.")
        }
        if let value = p["bitrate"] {
            guard codec == "mp3", let n = positiveInt(value),
                  [32,40,48,56,64,80,96,112,128,160,192,224,256,320].contains(n) else {
                throw invalid("Expected a supported legacy MP3 bitrate.")
            }
        }
        if let cap = positiveInt(p["max_bitrate"]),
           (positiveInt(p["bitrate"]) ?? 0) > cap || (codec == "aac" && !only.boolValue && cap < 256) {
            throw invalid("Legacy encoder bitrate exceeds max_bitrate.")
        }
        return codec
    }
    init(_ p:Object, allowPending:Bool = false) throws {
        let error = invalid("Check supported formats, preferred encoder, limits, layout and order.")
        let keys:Set<String> = ["formats","preferred","layout","order","limits","bitrate","quality","volume","volume_uuid","disk_uuid","needs_review"]
        guard Set(p.keys).isSubset(of:keys.union(Self.limits)), let f = p["formats"] as? [String],
              Set(f).count == f.count, Set(f).isSubset(of:Self.codecs),
              (p["limits"] == nil || p["limits"] is [String:Object]) else { throw error }
        try Self.validateMedia(p)
        formats = f
        raw = p
        preferred = p["preferred"] as? String ?? (f.count == 1 ? f[0] : "")
        layout = p["layout"] as? String ?? "album"
        order = p["order"] as? String ?? "ascending"
        guard ["flat","artist","album"].contains(layout), ["ascending","descending","shuffle"].contains(order),
              p["layout"] == nil || p["layout"] is String, p["order"] == nil || p["order"] is String,
              p["preferred"] == nil || p["preferred"] is String,
              (f.contains(preferred) && p["needs_review"] == nil) || (allowPending && p["needs_review"] as? Bool == true) else { throw error }
        let specific = p["limits"] as? [String:Object] ?? [:]
        guard specific.allSatisfy({ f.contains($0.key) && Set($0.value.keys).isSubset(of:Self.limits) }) else { throw error }
        for c in [p] + Array(specific.values) {
            try Self.validateLimits(c)
        }
        if let rate = p["bitrate"], !(32...320).contains(positiveInt(rate) ?? 0) { throw error }
        if let quality = p["quality"] {
            guard preferred == "mp3", quality as? String == "V0", p["bitrate"] == nil else { throw error }
            if (limit("max_bitrate",for:"mp3") ?? 320) < 320 && p["needs_review"] == nil {
                throw invalid("V0 cannot guarantee a lower MP3 ceiling. Review the profile or choose a fixed bitrate.")
            }
        }
    }
}


private func obsolete(_ bytes:Data) throws -> Object {
        let r = try jsonObject(bytes)
        guard let schema = positiveInt(r["schema_version"]), [1,2].contains(schema),
              var entries = r["profiles"] as? [String:Object], let name = r["default_profile"] as? String,
              name.isEmpty || entries[name] != nil else { throw invalid("Invalid configuration.") }
        let legacy = schema == 1
        var fields:Set<String> = ["schema_version","default_profile","profiles","playlist_album_artist","language"]
        if !legacy { fields.insert("media") }
        guard r["media"] == nil || r["media"] is [String:Object] else { throw invalid("Invalid media registrations.") }
        let media = r["media"] as? [String:Object] ?? [:]
        for (label,info) in media {
            guard label == info["volume"] as? String,Preferences.valid(label),
                  UUID(uuidString:info["uuid"] as? String ?? "") != nil,
                  positiveInt(info["capacity"]) != nil else { throw invalid("Invalid registered media.") }
        }
        for k in ["work_dir","recording_cache_dir"] where !legacy {
            fields.formUnion([k,k+"_uuid"])
            if r[k] != nil || r[k+"_uuid"] != nil {
                guard let path = r[k] as? String, path.hasPrefix("/"), path != "/",
                      let uuid = r[k+"_uuid"] as? String, UUID(uuidString:uuid) != nil else { throw invalid("Invalid storage settings.") }
            }
        }
        guard Set(r.keys).isSubset(of:fields) else { throw invalid("Unknown configuration field.") }
        _ = try Preferences.parse(r)
        for (key,var p) in entries {
            guard Preferences.valid(key), !key.hasPrefix("--") else { throw invalid("Invalid profile name.") }
            if legacy {
                let target = try OldProfile.validateLegacy(p)
                p["format"] = nil
                var f = p.removeValue(forKey:"passthrough") as? [String] ?? []
                if p.removeValue(forKey:"copy_only") as? Bool == true { p["needs_review"] = true }
                else {
                    if !f.contains(target) { f.insert(target,at:0) }
                    if target == "mp3", p["bitrate"] == nil {
                        // v1 defaults to V0. Do not silently replace it with CBR.
                        p["quality"] = "V0"
                        if (positiveInt(p["max_bitrate"]) ?? 320) < 320 { p["needs_review"] = true }
                        // A single format implies its own encoder.
                        if f.count > 1 { p["preferred"] = target }
                    } else { p["preferred"] = target }
                }
                p["formats"] = f
                if let channels = p.removeValue(forKey:"channels") {
                    if channels as? String == "stereo" { p["max_channels"] = 2 }
                    if channels as? String == "exclude" { p["needs_review"] = true }
                }
                if p["layout"] as? String == "preserve" { p["layout"] = "album" }
                entries[key] = p
            }
            _ = try OldProfile(p,allowPending:true)
        }

        return r
}

struct Profile {
    let formats:[String], preferred:String, layout:String, order:String, raw:Object
    static let codecs = ["mp3","aac","alac","flac"]
    init(_ p:Object) throws {
        guard Set(p.keys).isSubset(of:["formats","preferred","layout","order"]),
              let f = p["formats"] as? [String], !f.isEmpty, Set(f).count == f.count,
              Set(f).isSubset(of:Self.codecs) else { throw invalid("Choose one or more supported formats (mp3, aac, alac, flac). Remove retired limits and quality fields.") }
        guard let preferred = (p["preferred"] ?? (f.count == 1 ? f[0] : "")) as? String, f.contains(preferred)
        else { throw invalid("Select one conversion target from the supported formats.") }
        guard let order = (p["order"] ?? "ascending") as? String, ["ascending","descending","shuffle"].contains(order),
              let layout = (p["layout"] ?? "album") as? String, ["album","artist","flat"].contains(layout)
        else { throw invalid("Check layout and order.") }
        self.layout = order == "shuffle" ? "flat" : layout
        self.order = order; formats = f; self.preferred = preferred
        raw = ["formats":f,"preferred":preferred,"layout":self.layout,"order":order]
    }
}

private let currentURL = stateDir.appendingPathComponent("settings.json")
private let storageKeys = ["work_dir","recording_cache_dir"]
private let globals = ["playlist_album_artist"] + storageKeys + storageKeys.map { $0+"_uuid" }
struct Settings {
    let original: Data?
    let root:Object
    let profiles:[String:Object]
    let old:Data?
    var artist:String { root["playlist_album_artist"] as? String ?? "Various Artists" }
    var work:URL { directory("work_dir","work") }
    var recordings:URL { directory("recording_cache_dir","recordings") }
    func directory(_ key:String,_ suffix:String) -> URL {
        if let path = root[key] as? String { return storageURL(URL(fileURLWithPath:path)) }
        return cacheDir.appendingPathComponent(suffix)
    }
    func checkDrive(_ key:String) throws {
        if let path = root[key] as? String {
            let dir = storageURL(URL(fileURLWithPath:path))
            try realDirectory(dir)
            guard let id = try dir.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString,
                  id == root[key + "_uuid"] as? String else { throw Failure(message:"Reconnect the configured volume.",code:"volume.changed") }
        }
    }
    func profile(_ name:String?) throws -> Profile {
        guard let key = name ?? root["default_profile"] as? String, let p = profiles[key] else {
            throw Failure(message:"Choose a device profile.",code:"profile.required")
        }
        return try Profile(p)
    }

    static let empty:Object = ["schema_version":3,"profiles":[String:Object](),"default_profile":""]
    init(data:Data? = nil) throws {
        if try entryInfo(stateDir) != nil { try realDirectory(stateDir) }
        original = try data ?? readPersonalFile(currentURL)
        old = data == nil ? try? readPersonalFile(personalURL) : nil
        if let bytes = original {
            guard bytes.count <= 1_048_576, !bytes.contains(0), String(data:bytes,encoding:.utf8) != nil
            else { throw invalid("Configuration must be UTF-8 JSON of at most 1 MiB.") }
        }
        var r = try original.map(jsonObject) ?? Self.empty
        if original == nil, let old, let previous = try? obsolete(old) {
            for k in globals { r[k] = previous[k] }
        }
        let allowed = Set(globals+["profiles","default_profile","schema_version","output"])
        guard Set(r.keys).isSubset(of:allowed), positiveInt(r["schema_version"]) == 3,
              var entries = r["profiles"] as? [String:Object], let name = r["default_profile"] as? String,
              name.isEmpty || entries[name] != nil else { throw invalid("Invalid current settings.") }
        if let output = r["output"] {
            guard let path = output as? String, path.hasPrefix("/"), path != "/", !path.utf8.contains(0)
            else { throw invalid("Choose an absolute output folder.") }
        }
        for k in storageKeys where r[k] != nil || r[k+"_uuid"] != nil {
            guard let path = r[k] as? String,path.hasPrefix("/"),path != "/",
                  let uuid = r[k+"_uuid"] as? String, UUID(uuidString:uuid) != nil else { throw invalid("Invalid storage settings.") }
        }
        _ = try Preferences.parse(r)
        for (key,p) in entries {
            guard Preferences.valid(key), !key.hasPrefix("--") else { throw invalid("Invalid profile name.") }
            entries[key] = try Profile(p).raw
        }
        r["profiles"] = entries
        profiles = entries
        root = r
        guard !overlap(work,cacheDir.appendingPathComponent("cache.sqlite3")),
              !overlap(recordings,cacheDir.appendingPathComponent("cache.sqlite3")),
              !overlap(work,recordings), !overlap(work,stateDir), !overlap(recordings,stateDir) else { throw invalid("Storage areas must be separate.") }
    }
    // A different target player does not change what is recorded.
    func storageID() throws -> String {
        let paths:Object = ["settings":stateDir.path,"cache":cacheDir.path,"work":work.path,"recordings":recordings.path,
                            "work_volume":json(root["work_dir_uuid"]),"recording_volume":json(root["recording_cache_dir_uuid"])]
        return digest(try encoded(paths))
    }
    func unchanged() throws {
        guard try readPersonalFile(currentURL) == original,
              original != nil || (try? readPersonalFile(personalURL)) == old else { throw Failure(message:"Configuration changed. Plan again.", code:"config.changed") }
    }
    private func serialized(_ settings:Object) throws -> Data {
        let bytes = try encoded(settings)
        guard bytes.count <= 1_048_576 else {
            throw invalid("Configuration would exceed 1 MiB. Reduce the number or size of profiles.")
        }
        return bytes
    }
    func configure(_ args:[String]) throws {
        var result = root, items = profiles
        switch (args.first ?? "show",args.count) {
        case ("show",0...1):
            response.payload = ["configuration":root,"configuration_path":currentURL.path,"work":work.path,"recordings":recordings.path,"jobs":jobs.path]
            return
        case ("staging",2):
            try PreparedWrite.lifecycle(self,mode:args[1])
            return
        case ("jobs",1):
            var history = [Object]()
            if try entryInfo(jobs) != nil {
                try realDirectory(jobs)
                let files = try fm.contentsOfDirectory(at:jobs,includingPropertiesForKeys:nil)
                let storage = try storageID()
                var counts = [String:Int]()
                for file in files {
                    let parts = file.lastPathComponent.split(separator:".")
                    if parts.count == 3, Int(parts[1]) != nil,parts[2] == "json" { counts[String(parts[0]),default:0] += 1 }
                }
                for file in files
                    where file.pathExtension == "json" && UUID(uuidString:file.deletingPathExtension().lastPathComponent) != nil {
                    try cancellation.check()
                    guard let bytes = try readPersonalFile(file),let st = try entryInfo(file) else { throw invalid("Unavailable job.") }
                    let job = try jsonObject(bytes)
                    let id = file.deletingPathExtension().lastPathComponent
                    var item = job.filter { ["command","selection_id","prepared_id","phase","folder","profile","volume","seed","written","verified","deleted","unconfirmed","unconfirmed_paths","items","operation","media_state"].contains($0.key) }
                    item["job_id"] = id
                    item["storage_matches"] = job["settings"] as? String == storage
                    if item["command"] as? String == "write" {
                        item["confirmed"] = counts[id,default:0]
                        if let data = try readPersonalFile(jobs.appendingPathComponent(id+".partial.json")),
                           let missed = try jsonObject(data)["unconfirmed"] as? [Object] {
                            item["unconfirmed"] = missed.count
                            item["unconfirmed_paths"] = missed.compactMap { $0["relative_path"] as? String }
                        }
                    }
                    item["date"] = Int(st.st_mtimespec.tv_sec)
                    item["finished"] = try entryInfo(jobs.appendingPathComponent(id+".result.json")) != nil
                    history.append(item)
                }
            }
            response.payload["jobs"] = history.sorted { ($0["date"] as? Int ?? 0) > ($1["date"] as? Int ?? 0) }
            return
        case ("output",2):
            let target = try OutputRoot(storageURL(URL(fileURLWithPath:args[1])))
            _ = try target.confirmedRequest(args[1])
            try target.protectStorage(self)
            result["output"] = target.url.path
        case ("export",2):
            try privateFile(serialized(root),URL(fileURLWithPath:args[1]))
            return
        case ("import",2):
            guard let input = try readPersonalFile(URL(fileURLWithPath:args[1])) else { throw invalid("Missing configuration file.") }
            result = try Settings(data:input).root
        case ("reset",1): result = Self.empty
        case ("profile",3...6):
            var p:Object
            if args.count == 3 && args[2].hasPrefix("{") {
                p = try jsonObject(Data(args[2].utf8))
            } else {
                let f = args[2].split(separator:",",omittingEmptySubsequences:false).map { $0.lowercased() }
                p = ["formats":f]
                let previous = profiles[args[1]]
                if args.count > 3 && args[3] != "-" { p["preferred"] = args[3].lowercased() }
                else if f.count > 1 { p["preferred"] = previous?["preferred"] }
                p["layout"] = args.count > 4 ? args[4] : previous?["layout"]
                p["order"] = args.count > 5 ? args[5] : previous?["order"]
            }
            if items.isEmpty { result["default_profile"] = args[1] }
            items[args[1]] = try Profile(p).raw
            result["profiles"] = items
        case ("remove",2):
            guard items.removeValue(forKey:args[1]) != nil else { throw invalid("Unknown profile.") }
            result["profiles"] = items
            if result["default_profile"] as? String == args[1] { result["default_profile"] = "" }
        case ("default",2): result["default_profile"] = args[1]
        case ("set",3):
            let k = args[1]
            guard ["playlist_album_artist","recording_cache_dir","work_dir"].contains(k) else { throw invalid("Unknown setting.") }
            if args[2] == "unset" { result[k] = nil; result[k+"_uuid"] = nil }
            else if k == "playlist_album_artist" { result[k] = args[2] }
            else {
                let dir = storageURL(URL(fileURLWithPath:args[2]))
                try realDirectory(dir)
                guard let id = try dir.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString else { throw invalid("Volume identity unavailable.") }
                result[k] = dir.path; result[k+"_uuid"] = id
            }
        default: throw invalid(Operation.config.usage)
        }
        let normalized = try Settings(data:serialized(result))
        result = normalized.root
        let bytes = try serialized(result)
        let validated = try Settings(data:bytes)
        for k in ["work_dir","recording_cache_dir"] where result[k] as? String != root[k] as? String { try validated.checkDrive(k) }
        if let path = result["output"] as? String, path != root["output"] as? String || args.first == "import" {
            try OutputRoot(URL(fileURLWithPath:path)).protectStorage(validated)
        }
        try realDirectory(stateDir,create:true)
        try MusicImport.withLock(stateDir) {
            try unchanged()
            try bytes.write(to:currentURL,options:.atomic)
            guard try readPersonalFile(currentURL) == bytes else { throw Failure(message:"Cannot verify settings.") }
            try PreparedWrite.reconcile(self,mode:"settings",updated:validated)
            // Never follow, truncate or remove an unknown file, or a link.
            if let old, let previous = try? obsolete(old), previous["language"] == nil,
               let st = try? entryInfo(personalURL), st.st_nlink == 1, st.st_uid == getuid(),
               (try? readPersonalFile(personalURL)) == old {
                if unlink(personalURL.path) != 0 { report("Previous settings retained.") }
            }
        }
        response.payload.merge(["configuration":result,"configuration_path":currentURL.path,"work":validated.work.path,"recordings":validated.recordings.path]) { _,new in new }
    }
}
