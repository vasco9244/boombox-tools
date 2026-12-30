import Foundation
import Darwin

private let mediaError = Failure(message:"Check the selected exFAT removable volume, identity and contents.",code:"media.changed")
private let protectedNames:Set<String> = [".trashes",".spotlight-v100",".fseventsd",".temporaryitems",".documentrevisions-v100",".volumeicon.icns",".ds_store",".metadata_never_index",".metadata_never_index_unless_rootfs"]
func folded(_ s:String) -> String {
    s.precomposedStringWithCanonicalMapping.folding(options:[.caseInsensitive,.widthInsensitive],locale:Locale(identifier:"en_US_POSIX"))
}

// Include originals outside the selected rows and playlist-only references.
private func visitLibraryPaths(_ failure:Failure, check:(String)throws->Void) throws {
    #if EVALUATION_FIXTURES
    let root = try fixtureRoot()
    try check(root.path)
    if let data = try readPersonalFile(root.appendingPathComponent("registered.json")) {
        guard let rows = try JSONSerialization.jsonObject(with:data) as? [Object] else { throw failure }
        for row in rows {
            guard let path = row["location"] as? String else { throw failure }
            try check(path)
        }
    }
    for group in try Library().collections {
        for track in group.syntheticTracks ?? [] { if let location = track.location { try check(location.path) } }
    }
    #else
    let snapshot = try OrphanReferences.load()
    try check(snapshot.mediaRoot)
    for reference in snapshot.references {
        if let path = reference.path { try check(path) }
        else if !reference.cloud { throw failure }
    }
    #endif
}

struct Volume {
    let partition:String?
    let url:URL, label:String, uuid:String, device:dev_t, identity:String, size:Int, allocation:Int
    var data:Object { ["volume":label,"uuid":uuid,"capacity":size,"allocation_unit":allocation] }

    init(_ name:String) throws {
        guard Preferences.valid(name), ![".",".."].contains(name), !name.contains("/"), !name.contains(":") else { throw mediaError }
        let path = "/Volumes/"+name
        var root = stat(), disk = stat()
        guard lstat(path,&root) == 0, root.st_mode & S_IFMT == S_IFDIR else { throw mediaError }
        let bytes = try ImportProcesses.output(URL(fileURLWithPath:"/usr/sbin/diskutil"),["info","-plist",path])
        guard let d = try PropertyListSerialization.propertyList(from:bytes,format:nil) as? Object,
              d["MountPoint"] as? String == path, d["VolumeName"] as? String == name,
              d["Internal"] as? Bool == false, d["FilesystemType"] as? String == "exfat",
              let bus = d["BusProtocol"] as? String,
              bus == "Disk Image" || (["USB","Secure Digital","SD"].contains(bus) &&
                  (d["RemovableMedia"] as? Bool == true || d["Removable"] as? Bool == true)),
              d["Writable"] as? Bool != false, d["WritableVolume"] as? Bool != false,
              let id = d["VolumeUUID"] as? String, UUID(uuidString:id) != nil,
              let node = d["DeviceNode"] as? String,node.hasPrefix("/dev/disk"),
              lstat(node,&disk) == 0,disk.st_rdev == root.st_dev,
              let bytes = positiveInt(d["TotalSize"]),let unit = positiveInt(d["VolumeAllocationBlockSize"]),
              (512...33554432).contains(unit),unit.nonzeroBitCount == 1, access(path,W_OK) == 0 else { throw mediaError }
        #if EVALUATION_FIXTURES
        guard bus == "Disk Image", name == environment["BOOMBOX_TEST_VOLUME"] else { throw mediaError }
        #endif
        partition = d["DiskUUID"] as? String
        label = name; uuid = id; device = root.st_dev; size = bytes; allocation = unit
        url = URL(fileURLWithPath:path,isDirectory:true)
        identity = "\(id):\(partition ?? ""):\(node):\(disk.st_ino):\(disk.st_ctimespec.tv_sec):\(disk.st_ctimespec.tv_nsec):\(bytes):\(unit)"
    }
    static func list() throws -> [Object] {
        try fm.contentsOfDirectory(atPath:"/Volumes").sorted().compactMap { try? Volume($0).data }
    }
    func verify() throws {
        guard try Volume(label).identity == identity else { throw mediaError }
    }
    // Check unselected originals, including references that only survive in
    // playlists. The subset being written is not an inventory of this drive.
    func protect(_ settings:Settings) throws {
        let unsafe = Failure(message:"The replacement volume contains protected originals, saved files or recovery data.",code:"media.source")
        var seen = Set<String>()
        func check(_ path:String) throws {
            guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw mediaError }
            guard seen.insert(path).inserted else { return }
            try cancellation.check()
            let other = URL(fileURLWithPath:path)
            guard !overlap(url,other) else { throw unsafe }
            var st = stat()
            if stat(path,&st) == 0 {
                guard st.st_dev != device else { throw unsafe }
            } else {
                // A link that no longer resolves cannot establish separation.
                guard errno == ENOENT, try entryInfo(other) == nil else { throw mediaError }
            }
        }
        for dir in [stateDir,cacheDir,settings.work,settings.recordings] { try check(dir.path) }
        if try entryInfo(jobs) != nil {
            try realDirectory(jobs)
            for name in try fm.contentsOfDirectory(atPath:jobs.path) where name.hasSuffix(".json") &&
                UUID(uuidString:String(name.dropLast(5))) != nil {
                guard let bytes = try readPersonalFile(jobs.appendingPathComponent(name)) else { throw mediaError }
                let job = try jsonObject(bytes)
                guard let work = job["work"] as? String, let recordings = job["recordings"] as? String else { throw mediaError }
                try check(recordings)
                if let folder = job["folder"] as? String { try check(folder) }
                if try entryInfo(jobs.appendingPathComponent(String(name.dropLast(5))+".result.json")) == nil {
                    try check(work)
                }
            }
        }
        try visitLibraryPaths(mediaError,check:check)
        try verify()
    }
    func snapshot() throws -> [String:String] {
        var result = [String:String]()
        func walk(_ path:String) throws {
            let parent = path.isEmpty ? url : url.appendingPathComponent(path)
            for name in try fm.contentsOfDirectory(atPath:parent.path) {
                if path.isEmpty && protectedNames.contains(folded(name)) { continue }
                let rel = path.isEmpty ? name : path+"/"+name
                guard let st = try entryInfo(url.appendingPathComponent(rel)),st.st_dev == device,
                      [S_IFDIR,S_IFREG].contains(st.st_mode & S_IFMT) else { throw mediaError }
                result[rel] = stamp(st)
                if st.st_mode & S_IFMT == S_IFDIR { try walk(rel) }
            }
        }
        try walk("")
        return result
    }
    func confirm(_ snapshot:[String:String],profile:String,count:Int) throws {
        guard isatty(0) == 1, isatty(1) == 1, !response.machine else {
            throw Failure(message:"Confirm full replacement in a terminal.",code:"media.approval_required")
        }
        report("Device profile \(clean(profile)) / volume \(label) / \(size) bytes / erase \(snapshot.count) entries / write \(count) tracks")
        for key in snapshot.keys.sorted() { report("ERASE \(clean(key))") }
        report("Type the exact volume name to erase these entries and write. Enter cancels.")
        guard let reply = OrphanPlan.readTerminalLine(from:0),reply.utf8.elementsEqual(label.utf8) else {
            throw Failure(message:"Cancelled. No erase.",exitCode:130)
        }
    }
    func erase(_ before:[String:String],root:OutputRoot,checkInputs:() throws -> Void) throws {
        try verify()
        guard try snapshot() == before else { throw mediaError }
        try root.check()
        try checkInputs()
        try verify()
        guard try snapshot() == before else { throw mediaError }
        try root.check()
        try cancellation.check()
        response.payload["media_state"] = "erase_started"
        for key in before.keys.sorted(by:{ $0.utf8.count > $1.utf8.count }) {
            try cancellation.check()
            let rel = key.split(separator:"/").map(String.init)
            guard let name = rel.last, !protectedNames.contains(folded(rel[0])) else { throw mediaError }
            let parent = try root.directory(Array(rel.dropLast()),create:false)
            defer { close(parent) }
            var st = stat()
            guard fstatat(parent,name,&st,AT_SYMLINK_NOFOLLOW) == 0, st.st_dev == device else { throw mediaError }
            let folder = st.st_mode & S_IFMT == S_IFDIR
            if folder {
                guard before[key]?.hasPrefix("\(st.st_dev):\(st.st_ino):\(st.st_mode):") == true else { throw mediaError }
            } else if before[key] != stamp(st) || st.st_mode & S_IFMT != S_IFREG { throw mediaError }
            guard unlinkat(parent,name,folder ? AT_REMOVEDIR : 0) == 0 else { throw mediaError }
        }
    }
}

func stamp(_ st:stat) -> String {
    "\(st.st_dev):\(st.st_ino):\(st.st_mode):\(st.st_size):\(st.st_mtimespec.tv_sec):\(st.st_mtimespec.tv_nsec)"
}

// Retain the original mount and open descendants relative to its descriptor.
// exFAT does not implement RENAME_EXCL. Use O_EXCL on the final name
// there. Incomplete files remain unverified and must never be overwritten.
final class OutputRoot {
    let url:URL, fd:Int32, device:dev_t, inode:ino_t
    private let changed:Failure
    init(_ url:URL, replacement:Bool = false) throws {
        changed = replacement ? mediaError :
            Failure(message:"Output folder changed or disconnected. Select the folder again.",code:"output.changed")
        do { try realDirectory(url) }
        catch { throw replacement ? mediaError : Failure(message:"Choose an existing writable output folder.",code:"output.unavailable") }
        var st = stat()
        let opened = open(url.path,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW)
        guard opened >= 0, fstat(opened,&st) == 0, access(url.path,W_OK | X_OK) == 0 else {
            if opened >= 0 { close(opened) }
            throw Failure(message:"Choose an existing writable output directory.",code:"output.unavailable")
        }
        self.url = url; fd = opened; device = st.st_dev; inode = st.st_ino
    }
    deinit { close(fd) }
    func check() throws {
        do {
            try realDirectory(url)
            guard let st = try entryInfo(url), st.st_dev == device, st.st_ino == inode else { throw changed }
        } catch { throw changed }
    }
    func protectOriginals() throws {
        try check()
        let unsafe = Failure(message:"Choose an output folder separate from Music originals.",code:"storage.protected")
        var seen = Set<String>()
        try visitLibraryPaths(unsafe) { path in
            guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw unsafe }
            guard seen.insert(path).inserted else { return }
            try cancellation.check()
            if overlap(url,URL(fileURLWithPath:path)) { throw unsafe }
        }
        try check()
    }
    func directory(_ parts:[String],create:Bool) throws -> Int32 {
        try check()
        var p = dup(fd)
        guard p >= 0 else { throw changed }
        for name in parts {
            if create && mkdirat(p,name,0o700) != 0 && errno != EEXIST { close(p); throw changed }
            let next = openat(p,name,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW)
            close(p)
            var st = stat()
            guard next >= 0, fstat(next,&st) == 0, st.st_dev == device else {
                if next >= 0 { close(next) }
                throw changed
            }
            p = next
        }
        return p
    }
    func publish(_ staged:URL,parts:[String],hash:String,row:Object) throws {
        let p = try directory(Array(parts.dropLast()),create:true)
        defer { close(p) }
        var fs = statfs()
        guard fstatfs(p,&fs) == 0 else { throw changed }
        let atomic = withUnsafeBytes(of:&fs.f_fstypename) { String(decoding:$0.prefix(while:{$0 != 0}),as:UTF8.self) == "apfs" }
        let partial = atomic ? ".boombox-\(UUID().uuidString).partial" : parts.last!
        let fd = openat(p,partial,O_EXCL|O_CREAT|O_WRONLY|O_CLOEXEC|O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw changed }
        let out = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? out.close() }
        let input = try FileHandle(forReadingFrom:staged)
        defer { try? input.close() }
        var sent:Int64 = 0
        let since = now(), total = try entryInfo(staged)?.st_size ?? 0
        var next = since
        while let chunk = try input.read(upToCount:262144),!chunk.isEmpty {
            try cancellation.check()
            try out.write(contentsOf:chunk)
            sent += Int64(chunk.count)
            if response.events && total > 0 && (now() >= next || sent == total) {
                let elapsed = now()-since
                response.send("progress",["stage":"transfer","completed":sent,"total":total,
                    "unit":"bytes","id":json(row["id"]),"ordinal":json(row["ordinal"]),"title":json(row["title"]),
                    "elapsed_seconds":elapsed,"remaining_seconds":elapsed*Double(total-sent)/Double(sent)])
                next = now()+0.25
            }
        }
        try out.synchronize()
        try out.close()
        let target = url.appendingPathComponent(parts.joined(separator:"/"))
        let temp = target.deletingLastPathComponent().appendingPathComponent(partial)
        try check()
        guard try fingerprint(temp) == hash,!atomic || renameatx_np(p,partial,p,parts.last!,UInt32(RENAME_EXCL)) == 0 else {
            throw Failure(message:"Unconfirmed file preserved at \(temp.path)",code:"output.unconfirmed")
        }
    }
}
func checkName(_ part:String) throws {
    guard !part.isEmpty, !part.hasPrefix("."),!protectedNames.contains(folded(part)),part.utf8.count <= 255,
          part.utf16.count <= 255,!part.contains("/"),part != ".." else { throw invalid("Unsafe destination name.") }
}
