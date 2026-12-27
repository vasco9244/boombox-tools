import Foundation
import Darwin

typealias Fields = [String: Any]
struct Problem: Error, CustomStringConvertible {
    var description: String
    let code: String
    init(_ detail: String, _ code: String = "config.invalid") { self.code = code; description = "[\(code)] \(detail)" }
}

func json(_ object: Any, pretty: Bool = false) throws -> String {
    let bytes = try JSONSerialization.data(withJSONObject: object, options: pretty ? [.sortedKeys,.prettyPrinted,.withoutEscapingSlashes] : [.sortedKeys,.withoutEscapingSlashes])
    return String(decoding: bytes, as: UTF8.self)
}
func object(_ data: Data) throws -> Fields {
    guard String(data: data, encoding: .utf8) != nil,
          let result = try? JSONSerialization.jsonObject(with: data) as? Fields else { throw Problem("Check UTF-8 JSON syntax.") }
    return result
}
func safeName(_ value: String) -> Bool {
    !value.isEmpty && value == value.trimmingCharacters(in: .whitespacesAndNewlines) &&
        value.rangeOfCharacter(from: .controlCharacters) == nil && value.utf8.count <= 255
}
func requireNewName(_ name:String) throws {
    guard safeName(name), !name.hasPrefix("--") else {
        throw Problem("Names cannot start with --.","config.name")
    }
}
let formats = ["mp3","aac","alac","flac"]
let bitrates = [32,40,48,56,64,80,96,112,128,160,192,224,256,320]
let defaults: Fields = ["format":"mp3", "volume":"SCR-B2", "order":"ascending", "layout":"preserve",
                        "passthrough":[String](), "channels":"preserve", "copy_only":false]
func integer(_ x: Any?) -> Int? {
    guard let n = x as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), let result = x as? Int else { return nil }
    return result
}
func validated(_ input: Fields, draft: Bool = false) throws -> Fields {
    let p = defaults.merging(input) { _, b in b }
    for (key,value) in p {
        let valid: Bool
        switch key {
        case "format": valid = formats.contains(value as? String ?? "")
        case "quality": valid = value as? String == "V0" && p["format"] as? String == "mp3" && p["bitrate"] == nil
        case "bitrate": valid = bitrates.contains(integer(value) ?? -1) && p["format"] as? String == "mp3"
        case "max_bitrate": valid = (8...9999).contains(integer(value) ?? -1)
        case "max_sample_rate": valid = (8000...384000).contains(integer(value) ?? -1)
        case "max_bit_depth": valid = [16,24,32].contains(integer(value) ?? -1)
        case "channels": valid = ["preserve","stereo","exclude"].contains(value as? String ?? "")
        case "volume":
            let v = value as? String ?? ""
            valid = safeName(v) && !v.contains("/") && !v.contains(":") && v != "." && v != ".."
        case "volume_uuid","disk_uuid": valid = UUID(uuidString: value as? String ?? "") != nil
        case "order": valid = ["ascending","descending","shuffle"].contains(value as? String ?? "")
        case "layout": valid = value as? String == (p["order"] as? String == "shuffle" ? "flat" : "preserve")
        case "passthrough":
            guard let a = value as? [String] else { throw Problem("passthrough must be an array of formats.") }
            valid = Set(a).count == a.count && a.allSatisfy(formats.contains)
        case "copy_only": valid = (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } == true
        default: valid = false
        }
        guard valid else { throw Problem("Invalid value, type or combination for \(key).", draft && key == "volume" ? "config.volume" : "config.invalid") }
    }
    if p["copy_only"] as? Bool == true, p["channels"] as? String == "stereo" || p["bitrate"] != nil || p["quality"] != nil {
        throw Problem("copy_only conflicts with stereo mixing or encoding options.")
    }
    if let cap = integer(p["max_bitrate"]), let target = integer(p["bitrate"]), target > cap {
        throw Problem("MP3 target \(target) kbps exceeds \(cap) kbps. Lower bitrate or check max_bitrate.")
    }
    if p["format"] as? String == "aac", p["copy_only"] as? Bool != true,
       let cap = integer(p["max_bitrate"]), cap < 256 {
        throw Problem("New AAC uses 256 kbps. Set max_bitrate to at least 256 or use --copy-only.")
    }
    if p["disk_uuid"] != nil && p["volume_uuid"] == nil { throw Problem("Missing volume_uuid.") }
    if p["format"] as? String == "mp3", p["bitrate"] == nil, p["copy_only"] as? Bool != true {
        return p.merging(["quality":"V0"]) { a,_ in a }
    }
    return p
}

struct Profiles {
    var standard = ""
    var entries: [String:Fields] = [:]
    var preferences = Preferences()
    var content: Fields {
        var root: Fields = ["schema_version":1, "default_profile":standard, "profiles":entries]
        root["playlist_album_artist"] = preferences.playlist_album_artist
        return root
    }
    init(_ data: Data?) throws {
        guard let data else { return }
        let root = try object(data)
        guard Set(root.keys).isSubset(of:["schema_version","default_profile","profiles","language","playlist_album_artist"]), integer(root["schema_version"]) == 1,
              let name = root["default_profile"] as? String, let profiles = root["profiles"] as? [String:Fields],
              name.isEmpty || profiles[name] != nil else { throw Problem("Check schema_version, default_profile and profiles.") }
        do { preferences = try Preferences.parse(root) } catch { throw Problem(error.localizedDescription) }
        standard = name
        for (k,v) in profiles {
            guard safeName(k), !k.hasPrefix("--") else {
                throw Problem("Invalid profile name \(String(reflecting:k)). Correct the name and any default_profile reference in \(configURL.path) before retrying.","config.name")
            }
            guard v["format"] != nil else { throw Problem("Missing format for profile \(k).") }
            entries[k] = try validated(v)
        }
    }
    func get(_ name: String) throws -> Fields {
        guard let p = entries[name] else { throw Problem("Profile not found. \(name)", "config.missing") }
        return p
    }
}
let environment = ProcessInfo.processInfo.environment
let configURL = personalURL
let configDir = configURL.deletingLastPathComponent()
func readConfig(_ file: URL) throws -> Data? {
    do { return try readPersonalFile(file) }
    catch { throw Problem(error.localizedDescription, (error as? PreferenceError)?.denied == true ? "permission.denied":"config.invalid") }
}
func save(_ db: Profiles, original: Data?) throws {
    let data = Data((try json(db.content, pretty:true) + "\n").utf8)
    guard data.count <= 1048576 else { throw Problem("Configuration too large.") }
    _ = try Profiles(data)
    try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
    let lock = open(configDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard lock >= 0 else { throw Problem("Cannot open settings directory.") }
    defer { close(lock) }
    guard flock(lock, LOCK_EX) == 0, try readConfig(configURL) == original else { throw Problem("Configuration changed. Retry.") }
    try data.write(to:configURL, options:.atomic)
}
func ask(_ title: String, _ fallback: String = "") throws -> String {
    print(title + (fallback.isEmpty ? "" : " [\(fallback)]") + " > ", terminator:"")
    fflush(stdout)
    guard let line = readLine(strippingNewline:false), line.utf8.last == 10 else { throw CancellationError() }
    let input = line.trimmingCharacters(in:.whitespacesAndNewlines)
    return input.isEmpty ? fallback : input
}
func edit(_ initial: Fields) throws -> Fields {
    var p = initial
    func input(_ key:String, _ hint:String) throws -> String {
        let old = p[key].map { String(describing:$0) } ?? "-"
        let s = try ask("\(key) \(hint)",old)
        return s == "-" ? "" : s
    }
    let copy = try ask("Copy only y/n",p["copy_only"] as? Bool == true ? "y":"n")
    guard ["y","n"].contains(copy) else { throw Problem("Enter y or n.") }
    p["copy_only"] = copy == "y"
    if copy == "y" {
        // Keep a valid storage format, never use it as a copy filter.
        p["passthrough"] = [String]()
        if p["channels"] as? String == "stereo" { p["channels"] = "preserve" }
        print("Copy only: MP3, AAC, ALAC and FLAC within the device limits.")
    } else {
        p["format"] = try input("format","mp3 / aac / flac / alac")
        let extra = try ask("Additional copy formats (comma-separated, - to clear)",(p["passthrough"] as? [String])?.joined(separator:",") ?? "")
        p["passthrough"] = extra == "-" ? [] : extra.split(separator:",").map { $0.trimmingCharacters(in:.whitespaces) }
    }
    if p["format"] as? String == "mp3" && copy == "n" {
        let value = try input("bitrate","New MP3 CBR in kbps (- for V0)")
        if !value.isEmpty && Int(value) == nil { throw Problem("bitrate must be an integer.") }
        p["bitrate"] = Int(value)
    } else { p["bitrate"] = nil }
    p["quality"] = nil
    for (key,unit) in [("max_bitrate","Existing MP3 and AAC kbps"),("max_sample_rate","Hz"),("max_bit_depth","bit")] {
        let s = try input(key,"Maximum \(unit) (- clears)")
        if !s.isEmpty && Int(s) == nil { throw Problem("\(key) must be an integer.") }
        p[key] = Int(s)
    }
    p["channels"] = try input("channels",copy == "y" ? "preserve / exclude" : "preserve / stereo / exclude")
    let volume = try input("volume","Volume name")
    if volume != p["volume"] as? String { p["volume_uuid"] = nil; p["disk_uuid"] = nil }
    p["volume"] = volume
    let order = try input("order","ascending / descending / shuffle")
    p["order"] = order
    p["layout"] = order == "shuffle" ? "flat" : "preserve"
    return try validated(p)
}

func configure(_ args:[String]) throws {
    umask(0o077)
    if args == ["--path"] { print(configURL.path); return }
    let original = try readConfig(configURL)
    if args == ["--reset"] {
        guard try ask("Reset profiles, album artist and defaults at \(configURL.path). Audio and media stay intact. Type RESET") == "RESET" else { return }
        if original != nil { try save(Profiles(nil),original:original) }
        return
    }
    var db = try Profiles(original)
    var cmd = args
    if cmd.isEmpty {
        let op = try ask("list / show / new / edit / delete / use / register / preferences / artist / Enter to cancel")
        if op.isEmpty { return }
        guard ["list","show","new","edit","delete","use","register","preferences","artist"].contains(op) else { throw Problem("Unknown operation.") }
        cmd = ["--" + op]
        if op == "artist" {
            let current = db.preferences.playlist_album_artist
            let suggestion = current ?? NSFullUserName()
            let name = try ask("Album artist (suggestion \(suggestion) / nickname allowed / Enter cancels)")
            guard !name.isEmpty, try ask("Write \(name) to audio tags? y/n") == "y" else { return }
            cmd = ["--playlist-album-artist", name]
        } else if op != "list" && op != "preferences" { cmd.append(try ask("Profile name", op == "new" ? "" : db.standard)) }
    }
    if cmd == ["--preferences"] {
        print(try json(["playlist_album_artist":db.preferences.artist,
                        "artist_configured":db.preferences.playlist_album_artist != nil],pretty:true))
        return
    }
    if cmd == ["--clear-playlist-album-artist"] || (cmd.count == 2 && cmd[0] == "--playlist-album-artist") {
        db.preferences.playlist_album_artist = cmd.count == 2 ? cmd[1] : nil
        try save(db,original:original)
        print("INFO Saved \(configURL.path)")
        return
    }
    if cmd == ["--list"] {
        for key in db.entries.keys.sorted() { print(key == db.standard ? "*" : "-",key) }
        if db.entries.isEmpty { print("INFO Not configured") }
        return
    }
    if cmd == ["--show"] {
        print(try json(db.standard.isEmpty ? validated(defaults) : db.get(db.standard), pretty:true))
        return
    }
    guard cmd.count == 2, safeName(cmd[1]) else { throw Problem("Check operation and name.") }
    let name = cmd[1]
    switch cmd[0] {
    case "--show": print(try json(db.get(name), pretty:true)); return
    case "--use": _ = try db.get(name); db.standard = name
    case "--new","--edit":
        if cmd[0] == "--new" { try requireNewName(name) }
        if cmd[0] == "--new", db.entries[name] != nil { throw Problem("Profile already exists.") }
        let p = try edit(cmd[0] == "--new" ? defaults : db.get(name))
        if p["copy_only"] as? Bool == true {
            print("Copy MP3, AAC, ALAC and FLAC within these limits:")
            print(try json(p.filter { !["format","passthrough"].contains($0.key) },pretty:true))
        } else { print(try json(p,pretty:true)) }
        guard try ask("Save? y/n") == "y" else { return }
        db.entries[name] = p
        if db.entries.count == 1 { db.standard = name }
    case "--delete":
        _ = try db.get(name)
        guard try ask("Delete \(name)? y/n") == "y" else { return }
        db.entries[name] = nil
        if db.standard == name { db.standard = "" }
    case "--register":
        var p = try db.get(name)
        let medium = try Medium(p["volume"] as! String)
        print(try json(medium,pretty:true))
        guard try ask("Register this volume without erasing it. Type REGISTER") == "REGISTER" else { return }
        guard try json(Medium(p["volume"] as! String)) == json(medium) else { throw Problem("Media changed.","media.changed") }
        p["volume_uuid"] = medium["uuid"]; p["disk_uuid"] = medium["partition"]
        db.entries[name] = p
    case "--export":
        try Data((json(db.content,pretty:true)+"\n").utf8).write(to: URL(fileURLWithPath:name),options:.withoutOverwriting)
        return
    case "--import":
        guard let raw = try readConfig(URL(fileURLWithPath:name)) else { throw Problem("Cannot read file.") }
        let incoming = try Profiles(raw)
        for (key,var p) in incoming.entries {
            try requireNewName(key)
            guard db.entries[key] == nil else { throw Problem("Profile already exists. \(key)") }
            p["volume_uuid"] = nil; p["disk_uuid"] = nil
            db.entries[key] = p
        }
        if db.standard.isEmpty { db.standard = incoming.standard }
        // A shared device profile must not silently change the owner or language.
    default: throw Problem("Unknown operation. See --help.")
    }
    try save(db,original:original)
    print("INFO Saved \(configURL.path)")
}

func resolve(_ args:[String], card requested:Bool?, database:Profiles? = nil, report: ((Fields,Bool,Bool) -> Void)? = nil) throws -> Fields {
    // Unqualified queries follow convert unless a write-only option is parsed.
    var card = requested ?? false
    let db = try database ?? Profiles(readConfig(configURL))
    var name = db.standard, overrides = Fields(), dry = false, specified = false
    var it = args.makeIterator()
    while let option = it.next() {
        func value() throws -> String {
            guard let s = it.next(), !s.isEmpty, !s.hasPrefix("--") else { throw Problem("Missing value for \(option)") }
            return s
        }
        func set(_ key:String, _ value:Any) throws {
            guard overrides[key] == nil else { throw Problem("Duplicate option \(key)") }
            overrides[key] = value
        }
        switch option {
        case "--profile" where !specified: name = try value(); specified = true
        case "--format": try set("format",value())
        case "--copy-only": try set("copy_only",true)
        case "--passthrough":
            let s = try value()
            try set("passthrough",s == "none" ? [] : s.components(separatedBy:","))
        case "--bitrate","--max-bitrate","--max-bit-depth","--max-sample-rate":
            guard let n = try Int(value()) else { throw Problem("\(option) must be an integer.") }
            try set(String(option.dropFirst(2)).replacingOccurrences(of:"-",with:"_"),n)
        case "--channels": try set("channels",value())
        case "--volume" where requested != false: card = true; try set("volume",value())
        case "--dry-run" where !dry: dry = true
        case "--ascending","--descending","--shuffle":
            guard requested != false else { throw Problem("Option for writing only.") }
            card = true
            try set("order",option == "--ascending" ? "ascending" : (option == "--shuffle" ? "shuffle" : "descending"))
        default: throw Problem("Check argument \(option)")
        }
    }
    var p = try name.isEmpty ? defaults : db.get(name)
    if let f = overrides["format"] as? String, f != p["format"] as? String { p["bitrate"] = nil; p["quality"] = nil }
    if overrides["bitrate"] != nil { p["quality"] = nil }
    // A dry-run after a CBR override receives only the playback ceiling.
    // A stored encoder target does not constrain files already encoded.
    if card, overrides["bitrate"] == nil, let cap = integer(overrides["max_bitrate"]),
       let inherited = integer(p["bitrate"]), inherited > cap {
        p["bitrate"] = nil
    }
    if overrides["copy_only"] != nil { p["quality"] = nil; p["bitrate"] = nil }
    if let order = overrides["order"] as? String { p["layout"] = order == "shuffle" ? "flat" : "preserve" }
    if let volume = overrides["volume"] as? String, volume != p["volume"] as? String {
        p["volume_uuid"] = nil; p["disk_uuid"] = nil
    }
    var result = try validated(p.merging(overrides) { _,v in v })
    report?(overrides,specified,card)
    result["profile"] = name; result["dry_run"] = dry
    return result
}

// diskutil's plist is the identity source. Include the device node generation
// for comparisons within a run, but never persist a transient disk number.
func Medium(_ label:String) throws -> Fields {
    let path = "/Volumes/" + label
    func changed(_ reason:String) -> Problem { Problem("\(label) \(reason)","media.changed") }
    var s = stat()
    guard lstat(path,&s) == 0, s.st_mode & S_IFMT == S_IFDIR,
          let names = try? FileManager.default.contentsOfDirectory(atPath:"/Volumes"),
          names.filter({ $0 == label || ($0.hasPrefix(label+" ") && Int($0.dropFirst(label.count+1)) != nil) }).count == 1 else {
        throw changed("Volume disconnected, linked or ambiguous.")
    }
    let proc = Process(), pipe = Pipe()
    proc.executableURL = URL(fileURLWithPath:"/usr/sbin/diskutil")
    proc.arguments = ["info","-plist",path]; proc.standardOutput = pipe
    try proc.run()
    let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0,
          let d = try PropertyListSerialization.propertyList(from:bytes,format:nil) as? Fields,
          d["MountPoint"] as? String == path, d["VolumeName"] as? String == label,
          let uuid = d["VolumeUUID"] as? String, UUID(uuidString:uuid) != nil,
          let node = d["DeviceNode"] as? String, node.hasPrefix("/dev/disk"),
          let fs = d["FilesystemName"] as? String, let size = integer(d["TotalSize"]), size > 0,
          let bus = d["BusProtocol"] as? String, d["Internal"] as? Bool == false,
          (bus == "Disk Image" || (["USB","Secure Digital","SD"].contains(bus) &&
             (d["Removable"] as? Bool == true || d["RemovableMedia"] as? Bool == true))),
          d["Writable"] as? Bool != false, d["WritableVolume"] as? Bool != false else {
        throw changed("Cannot verify removable destination or UUID.")
    }
    var device = stat()
    guard lstat(node,&device) == 0, device.st_rdev == s.st_dev else { throw changed("Device mismatch") }
    guard let unit = integer(d["VolumeAllocationBlockSize"]), (512...33_554_432).contains(unit),
          unit.nonzeroBitCount == 1 else {
        throw Problem("Cannot determine allocation unit. Check format and connection.","media.capacity")
    }
    var result:Fields = ["allocation":unit,"volume":label,"device":node,"uuid":uuid,"format":fs,"bytes":size,
                        "model":(d["MediaName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? bus,"bus":bus,"dev":Int(s.st_dev),
                        "generation":"\(device.st_ino)-\(device.st_ctimespec.tv_sec)-\(device.st_ctimespec.tv_nsec)"]
    result["partition"] = d["DiskUUID"] as? String
    return result
}

func decide(_ p:Fields, _ probe:Fields, _ ext:String, card:Bool) throws -> String {
    let streams = probe["streams"] as? [Fields] ?? []
    let audio = streams.filter { $0["codec_type"] as? String == "audio" }
    let container = (probe["format"] as? Fields)?["format_name"] as? String ?? ""
    guard !streams.contains(where: {
              $0["codec_type"] as? String == "video" && ($0["disposition"] as? Fields)?["attached_pic"] as? Int != 1
          }), audio.count == 1, let a = audio.first, let kind = a["codec_name"] as? String,
          let sr = Int(a["sample_rate"] as? String ?? ""), sr > 0,
          let ch = integer(a["channels"]), ch > 0,
          let target = p["format"] as? String,
          (ext == "m4a" && container.split(separator:",").contains("m4a") && ["aac","alac"].contains(kind)) ||
          (["flac","mp3"].contains(ext) && kind == ext && kind == container) else {
        throw Problem("Cannot verify input audio format.","audio.invalid")
    }
    let lossy = ["mp3","aac"].contains(kind)
    let depth = Int(a["bits_per_raw_sample"] as? String ?? "") ?? integer(a["bits_per_raw_sample"]) ?? 0
    let bps = Int(a["bit_rate"] as? String ?? "") ?? 0
    let mode = p["channels"] as! String
    let bits = min(depth,integer(p["max_bit_depth"]) ?? depth)
    var rate = min(sr,integer(p["max_sample_rate"]) ?? sr)
    let channels = ch > 2 && mode == "stereo" ? 2 : ch
    let declared = a["time_base"] as? String == "1/\(sr)" ? integer(a["duration_ts"]) ?? 0 : 0
    guard (lossy || depth > 0), declared >= 0, kind != "flac" || a["time_base"] as? String == "1/\(sr)" else {
        throw Problem("Cannot verify audio precision or length.","audio.invalid")
    }
    var pictures = CoverSelection<Int>()
    for stream in streams where stream["codec_type"] as? String != "audio" {
        let comment = ((stream["tags"] as? Fields)?["comment"] as? String ?? "").lowercased()
        let supported = (stream["disposition"] as? Fields)?["attached_pic"] as? Int == 1 &&
            CoverCodec(rawValue: stream["codec_name"] as? String ?? "") != nil
        let index = stream["index"] as? Int ?? -1
        if supported && (comment == "cover (front)" || (ext == "m4a" && comment.isEmpty)) {
            pictures.consider(.front, index)
        } else {
            pictures.consider(supported && comment == "other" ? .other : .unrelated, index)
        }
    }
    let cover = pictures.selected ?? -1
    var kbps = integer(p["bitrate"]) ?? 0
    let copyOnly = p["copy_only"] as? Bool == true
    func line(_ action:String,_ code:String) -> String {
        // A copy-only conversion has no encoder target, even when excluded.
        let out = action == "copy" || (copyOnly && !card) ? kind : target
        let suffix = ["aac","alac"].contains(out) ? "m4a" : out
        return "\(action) \(code) \(kind.uppercased()) \(sr) \(ch) \(depth) \(declared) \(out.uppercased()) \(suffix) \(rate) \(channels) \(bits) \(cover) \(kbps)"
    }
    let cap = integer(p["max_bitrate"])
    var constraint:String?
    if ch > 2 && mode == "exclude" { return line("exclude","audio.channels") }
    if channels != ch { constraint = "audio.downmix" }
    else if rate < sr { constraint = "audio.rate" }
    else if bits < depth { constraint = "audio.depth" }
    else if lossy, let cap, bps == 0 || bps > cap * 1000 { constraint = "audio.bitrate" }
    let allowed = copyOnly || kind == target || (p["passthrough"] as? [String] ?? []).contains(kind)
    if allowed && constraint == nil { return line("copy","audio.compatible") }
    if copyOnly || card { return line("exclude",constraint ?? "audio.format") }
    if lossy && ["alac","flac"].contains(target) { return line("exclude","convert.lossy_to_lossless") }
    // An AAC file already above the ceiling has no lower target to request.
    if kind == "aac" && target == "aac", let cap, bps == 0 || bps > cap * 1000 {
        return line("exclude","audio.bitrate")
    }
    if kind == "mp3" && target == "aac" { return line("exclude","convert.mp3_to_aac") }
    if target == "mp3" && channels > 2 || channels > 8 { return line("exclude","audio.channels") }
    if target == "alac" && ![16,24].contains(bits) { return line("exclude","audio.depth") }
    if target == "mp3" || target == "aac" {
        let rates = target == "mp3" ? [48000,44100,32000,24000,22050,16000,12000,11025,8000] :
            [96000,88200,64000,48000,44100,32000,24000,22050,16000,12000,11025,8000,7350]
        guard let r = rates.first(where: { $0 <= rate }) else { return line("exclude","audio.rate") }
        rate = r
        if target == "mp3" {
            // Re-encoding an out-of-policy MP3 with unconstrained VBR can
            // leave the result above the same player's passthrough ceiling.
            if kind == "mp3", let cap {
                let ceiling = min(cap, rate < 32000 ? 160 : 320, kbps == 0 ? 320 : kbps)
                guard let allowed = bitrates.last(where: { $0 <= ceiling }) else { return line("exclude","audio.bitrate") }
                kbps = allowed
            }
            if rate < 32000 && kbps > 160 { return line("exclude","audio.bitrate") }
        }
    }
    return line("encode",constraint ?? "audio.format")
}

func run(_ args:[String]) throws {
    guard let op = args.first else { throw Problem("Missing arguments.") }
    switch op {
    case "resolve" where args.count >= 2:
        print(try json(resolve(Array(args.dropFirst(2)),card:args[1]=="writesd")))
    case "decide" where args.count == 4:
        let settings = try object(Data(args[1].utf8))
        print(try decide(settings,object(FileHandle.standardInput.readDataToEndOfFile()),args[2].lowercased(),card:args[3]=="writesd"))
    case "medium" where args.count == 2:
        let p = try object(Data(args[1].utf8))
        guard let name = p["volume"] as? String, safeName(name), !name.contains("/") else { throw Problem("volume") }
        let m = try Medium(name)
        if p["profile"] as? String != "" {
            guard let expected = p["volume_uuid"] as? String, expected == m["uuid"] as? String,
                  p["disk_uuid"] == nil || p["disk_uuid"] as? String == m["partition"] as? String else {
                throw Problem("Check the medium and register with boombox-config --register.","media.changed")
            }
        }
        print(try json(m))
    case "invalid" where (2...3).contains(args.count):
        Events.start(args[1],"invalid")
        let message: String
        switch args.dropFirst(2).first {
        case "obsolete": message = "Unsupported option. Check --help."
        case "detail": message = "Specify either --quiet or --verbose once."
        default: message = "Specify --events once, first."
        }
        Events.active?.issue("usage.invalid",message)
        Events.active?.finish(2)
        exit(2)
    case "missing":
        Events.start("record","record")
        throw Problem("Check FFmpeg installation and PATH.","tool.missing")
    case "bridge" where args.count >= 2:
        exit(try eventBridge(args[1],Array(args.dropFirst(2))))
    case "config" where args.dropFirst().first == "--events":
        try configEvents(Array(args.dropFirst(2)))
    case "config": try configure(Array(args.dropFirst()))
    default: throw Problem("Invalid internal operation.")
    }
}
do { try run(Array(CommandLine.arguments.dropFirst())) }
catch is CancellationError { print("ABORT Cancelled.") }
catch where Events.active != nil {
    let code = (error as? Problem)?.code ?? "operation.failed"
    let rc: Int32 = code.hasPrefix("config.") ? 2 : 1
    Events.active?.issue(code,String(describing:error),retryable:code == "media.changed")
    Events.active?.finish(rc)
    exit(rc)
}
catch {
    fputs("ERROR \(error)\n",stderr)
    let action = CommandLine.arguments.dropFirst().first
    if action == "medium", (error as? Problem)?.code == "media.capacity" { exit(3) }
    exit(action == "resolve" ? 2:1)
}
