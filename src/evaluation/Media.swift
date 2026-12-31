import Foundation
import Darwin
import CryptoKit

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
    for group in try Library(filterMetadata:false).collections {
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

struct FolderContents {
    var entries = [String:String]()
    var fingerprints = [String:String]()
    var audio = 0, folders = 0, other = [String:Int]()
    var reclaimable:Int64 = 0
    var files:Int { entries.count - folders }
    // Directory timestamps are volatile, but an unexplained change is not
    // sufficient evidence that only Finder touched the directory.
    var directories = [String:String]()
    var managed = [String:String]()
    var managedCounts = [String:Int]()
    #if EVALUATION_FIXTURES
    func trace(_ phase:String) {
        guard environment["BB_TEST_INVENTORY"] == "1" else { return }
        let row:Object = ["phase":phase,"entries":entries,"hashes":fingerprints,
                          "directories":directories,"managed":managed,"plan_id":response.payload["plan_id"] ?? ""]
        if let bytes = try? encoded(row) { report(String(decoding:bytes,as:UTF8.self)) }
    }
    #endif
    func matches(_ next:Self, includeBytes:Bool) -> Bool {
        guard entries == next.entries, (!includeBytes || fingerprints == next.fingerprints),
              audio == next.audio, other == next.other else { return false }
        let changedParents = Set(Set(managed.keys).union(next.managed.keys)
            .filter { managed[$0] != next.managed[$0] }
            .map { ($0 as NSString).deletingLastPathComponent })
        return directories.allSatisfy { next.directories[$0.key] == $0.value || changedParents.contains($0.key) }
    }
}

// Recognize only bounded, structured metadata. Unrecognized bytes are user data.
// No path resolution or directory-wide exception based on a hidden name.
private func metadataKind(_ parent:Int32, _ name:String, _ original:stat) throws -> String? {
    let finder = name == ".DS_Store"
    guard finder || (name.hasPrefix("._") && name.utf8.count > 2),
          original.st_mode & S_IFMT == S_IFREG, original.st_nlink == 1, original.st_size >= 38 else { return nil }
    let failure = Failure(message:"Cannot verify metadata.",code:"output.changed")
    let fd = openat(parent,name,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
    guard fd >= 0 else { throw failure }
    defer { close(fd) }
    var file = stat()
    guard fstat(fd,&file) == 0, stamp(file) == stamp(original) else { throw failure }
    let kind:String?
    if finder {
        // Finder's Bud1 allocator: mirrored offset, bounded root, block
        // address table padded to 256 entries, and DSDB directory entry.
        func word(_ offset:Int) throws -> Int {
            var n:UInt32 = 0
            guard pread(fd,&n,4,off_t(offset)) == 4 else { throw failure }
            return Int(UInt32(bigEndian:n))
        }
        guard try word(0) == 1, try word(4) == 0x42756431 else { return nil }
        let root = try word(8), length = try word(12)
        guard root >= 32, try word(16) == root, root+4+length <= file.st_size, length >= 1045 else { return nil }
        let count = try word(root+4)
        let toc = root+12+((count+255)/256)*1024
        guard count >= 2, toc+13 <= root+4+length, try word(toc) == 1 else { return nil }
        var key = [UInt8](repeating:0,count:5)
        guard pread(fd,&key,5,off_t(toc+4)) == 5 else { throw failure }
        guard key == [4,68,83,68,66], try word(toc+9) < count else { return nil }
        kind = "DS_Store"
    } else {
        kind = try isAppleDouble(fd,file) ? "AppleDouble" : nil
    }
    guard fstatat(parent,name,&file,AT_SYMLINK_NOFOLLOW) == 0, stamp(file) == stamp(original),
          file.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec,
          file.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec else { throw failure }
    return kind
}

func managedSource(_ url:URL?) throws -> Bool {
    guard let url, url.isFileURL, url.lastPathComponent == ".DS_Store" || url.lastPathComponent.hasPrefix("._"),
          let st = try entryInfo(url), st.st_mode & S_IFMT == S_IFREG else { return false }
    let dir = url.deletingLastPathComponent()
    try realDirectory(dir)
    let parent = open(dir.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
    guard parent >= 0 else { throw Failure(message:"Cannot check source folder.") }
    defer { close(parent) }
    return try metadataKind(parent,url.lastPathComponent,st) != nil
}

private func isAppleDouble(_ fd:Int32, _ file:stat) throws -> Bool {
    var header = [UInt8](repeating:0,count:26)
    guard pread(fd,&header,26,0) == 26 else { throw Failure(message:"Cannot read metadata header.") }
    guard
          header.starts(with:[0,5,0x16,7,0]), header[5] == 1 || header[5] == 2,
          header[6] == 0, header[7] == 0 else { return false }
    let count = Int(header[24]) * 256 + Int(header[25])
    let tableSize = count * 12
    guard count > 0, 26 + tableSize <= file.st_size else { return false }
    var table = [UInt8](repeating:0,count:tableSize)
    guard pread(fd,&table,tableSize,26) == tableSize else { throw Failure(message:"Cannot read metadata descriptors.") }
    return table.withUnsafeBytes { bytes in
        func word(_ at:Int) -> Int {
            Int(UInt32(bigEndian:bytes.loadUnaligned(fromByteOffset:at,as:UInt32.self)))
        }
        var ids = Set<Int>(), spans = [Range<Int>]()
        for i in stride(from:0,to:tableSize,by:12) {
            let id = word(i), start = word(i+4), length = word(i+8)
            // AppleDouble never contains the data fork (ID 1).
            guard id > 1, ids.insert(id).inserted, start >= 26 + tableSize,
                  start + length <= file.st_size, id != 9 || length >= 32 else { return false }
            if length > 0 { spans.append(start..<(start+length)) }
        }
        spans.sort { $0.lowerBound < $1.lowerBound }
        return !spans.isEmpty && zip(spans,spans.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound }
    }
}

extension OutputRoot {
    // Bind a choice to the bytes under this descriptor. Never resolve a link
    // target or reopen an enumerated path relative to the working directory.
    private func contentID(_ parent:Int32, _ name:String, _ observed:stat) throws -> String {
        func stable(_ current:stat) -> Bool {
            stamp(current) == stamp(observed) &&
            observed.st_ctimespec.tv_sec == current.st_ctimespec.tv_sec &&
            observed.st_ctimespec.tv_nsec == current.st_ctimespec.tv_nsec
        }
        var hash = SHA256(), current = stat()
        if observed.st_mode & S_IFMT == S_IFLNK {
            var bytes = [CChar](repeating:0,count:Int(PATH_MAX)+1)
            let n = readlinkat(parent,name,&bytes,Int(PATH_MAX)+1)
            guard n > 0, n <= Int(PATH_MAX) else { throw changed }
            bytes.withUnsafeBytes { hash.update(bufferPointer:UnsafeRawBufferPointer(rebasing:$0[..<n])) }
        } else {
            guard observed.st_mode & S_IFMT == S_IFREG, observed.st_size >= 0 else { throw changed }
            let fd = openat(parent,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
            guard fd >= 0 else { throw changed }
            defer { close(fd) }
            guard fstat(fd,&current) == 0, stable(current) else { throw changed }
            var remaining = current.st_size
            var bytes = [UInt8](repeating:0,count:Int(min(262144,remaining)))
            while remaining > 0 {
                try cancellation.check()
                let count = Int(min(262144,remaining))
                let n = read(fd,&bytes,count)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw changed }
                bytes.withUnsafeBytes { hash.update(bufferPointer:UnsafeRawBufferPointer(rebasing:$0[..<n])) }
                remaining -= Int64(n)
            }
            guard fstat(fd,&current) == 0, stable(current) else { throw changed }
        }
        guard fstatat(parent,name,&current,AT_SYMLINK_NOFOLLOW) == 0, stable(current) else { throw changed }
        return Data(hash.finalize()).base64EncodedString()
    }

    func protectStorage(_ settings:Settings) throws {
        guard !["/", "/Volumes", "/Users", "/Applications", "/Library", "/System", "/private", "/private/tmp", "/tmp",home.path, NSHomeDirectory()].contains(url.path),
              ![stateDir,cacheDir,settings.work,settings.recordings].contains(where:{ overlap(url,$0) }) else {
            throw Failure(message:"The destination overlaps managed storage.",code:"storage.protected")
        }
    }

    // Never descend through a link, cross a mount, or erase system directories.
    // Keep exact relative names and check the original descriptor before unlink.
    func contents(includeBytes:Bool = true) throws -> FolderContents {
        try check()
        var result = FolderContents()
        func walk(_ parts:[String]) throws {
            try cancellation.check()
            let parent = try directory(parts,create:false)
            guard let stream = fdopendir(parent) else { close(parent); throw changed }
            defer { closedir(stream) }
            rewinddir(stream)
            while true {
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 { throw changed }
                    break
                }
                let name = withUnsafeBytes(of:entry.pointee.d_name) { String(bytes:$0.prefix(while:{$0 != 0}),encoding:.utf8) }
                guard let name else { throw changed }
                if name == "." || name == ".." { continue }
                let child = parts+[name], path = child.joined(separator:"/")
                var st = stat()
                guard fstatat(parent,name,&st,AT_SYMLINK_NOFOLLOW) == 0, st.st_dev == device,
                      result.entries[path] == nil, result.managed[path] == nil else { throw changed }
                result.entries[path] = stamp(st)
                switch st.st_mode & S_IFMT {
                case S_IFDIR:
                    // Never attempt to erase OS service trees at a volume root.
                    if parts.isEmpty && protectedNames.contains(folded(name)) &&
                        url.deletingLastPathComponent().path == "/Volumes" { throw changed }
                    result.directories[path] = stamp(st)
                    result.entries[path] = "\(st.st_dev):\(st.st_ino):\(st.st_mode):"
                    result.folders += 1
                    try walk(child)
                case S_IFREG,S_IFLNK:
                    if let kind = try metadataKind(parent,name,st) {
                        result.entries[path] = nil
                        result.managed[path] = try stamp(st) + ":" + contentID(parent,name,st)
                        result.managedCounts[kind,default:0] += 1
                        continue
                    }
                    if includeBytes { result.fingerprints[path] = try contentID(parent,name,st) }
                    let ext = (name as NSString).pathExtension.lowercased()
                    if st.st_mode & S_IFMT == S_IFREG && st.st_nlink == 1 { result.reclaimable += st.st_blocks*512 }
                    if ["m4a","mp3","alac","flac","aac","aiff","aif","wav","ogg","opus"].contains(ext) && !name.hasPrefix("._") {
                        result.audio += 1
                    } else { result.other[ext.isEmpty ? "—":ext.uppercased(),default:0] += 1 }
                default: throw changed
                }
            }
        }
        try walk([])
        try check()
        return result
    }

    func erase(_ before:FolderContents) throws {
        let current = try contents()
        #if EVALUATION_FIXTURES
        current.trace("pre-erase")
        #endif
        guard before.matches(current,includeBytes:true) else { throw changed }
        try cancellation.check()
        let keys = before.entries.keys.sorted { $0.utf8.count > $1.utf8.count }
        var removed = [String](), metadata = [String]()
        defer {
            response.payload["deleted_paths"] = removed
            response.payload["managed_deleted_paths"] = metadata
        }
        // A sidecar may disappear with its companion. Reclassify the current
        // entry before removal, never apply metadata privileges to a new user file.
        for key in current.managed.keys.sorted() + keys {
            let auxiliary = current.managed[key] != nil
            try cancellation.check()
            let parts = key.split(separator:"/").map(String.init)
            guard let name = parts.last else { throw changed }
            let parent = try directory(Array(parts.dropLast()),create:false)
            defer { close(parent) }
            var st = stat()
            if fstatat(parent,name,&st,AT_SYMLINK_NOFOLLOW) != 0 {
                if auxiliary && errno == ENOENT { continue }
                throw changed
            }
            guard st.st_dev == device else { throw changed }
            let folder = st.st_mode & S_IFMT == S_IFDIR
            if auxiliary {
                guard try metadataKind(parent,name,st) != nil else { throw changed }
            } else if folder {
                guard before.entries[key]?.hasPrefix("\(st.st_dev):\(st.st_ino):\(st.st_mode):") == true else { throw changed }
            } else {
                guard before.entries[key] == stamp(st),
                      try contentID(parent,name,st) == before.fingerprints[key] else { throw changed }
            }
            // A slow read must not let a moved ancestor redirect deletion.
            let live = try directory(Array(parts.dropLast()),create:false)
            defer { close(live) }
            var prior = stat(), current = stat()
            guard fstat(parent,&prior) == 0, fstat(live,&current) == 0,
                  prior.st_dev == current.st_dev, prior.st_ino == current.st_ino,
                  fstatat(live,name,&current,AT_SYMLINK_NOFOLLOW) == 0,
                  stamp(current) == stamp(st),
                  current.st_ctimespec.tv_sec == st.st_ctimespec.tv_sec,
                  current.st_ctimespec.tv_nsec == st.st_ctimespec.tv_nsec else { throw changed }
            try cancellation.check()
            response.payload["media_state"] = "erase_started"
            guard unlinkat(parent,name,folder ? AT_REMOVEDIR : 0) == 0 else { throw changed }
            if auxiliary { metadata.append(key); continue }
            removed.append(key)
            response.payload["deleted"] = removed.count
            #if EVALUATION_FIXTURES
            if environment["BB_TEST_INTERRUPT_ERASE"] == String(removed.count) { throw changed }
            #endif
        }
        guard try contents().entries.isEmpty else { throw changed }
        response.payload["media_state"] = "erased"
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
    init(_ url:URL) throws {
        changed =
            Failure(message:"Output folder changed or disconnected. Select the folder again.",code:"output.changed")
        do { try realDirectory(url) }
        catch { throw  Failure(message:"Choose an existing writable output folder.",code:"output.unavailable") }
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
