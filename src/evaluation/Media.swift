import Foundation
import Darwin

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

// Validate AppleDouble before excluding a user-controlled "._" name.
private func recognizedSidecar(_ parent:Int32, _ name:String, _ original:stat) throws -> Bool {
    guard original.st_nlink == 1, original.st_size >= 38 else { return false }
    let failure = Failure(message:"Cannot verify metadata.",code:"source.unreadable")
    let fd = openat(parent,name,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
    guard fd >= 0 else { throw failure }
    defer { close(fd) }
    var file = stat()
    guard fstat(fd,&file) == 0, stamp(file) == stamp(original) else { throw failure }
    let recognized = try isAppleDouble(fd,file)
    guard fstatat(parent,name,&file,AT_SYMLINK_NOFOLLOW) == 0, stamp(file) == stamp(original),
          file.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec,
          file.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec else { throw failure }
    return recognized
}

func managedSource(_ url:URL?) throws -> Bool {
    guard let url, url.isFileURL else { return false }
    if url.lastPathComponent == ".DS_Store" { return true }
    guard url.lastPathComponent.hasPrefix("._"), url.lastPathComponent.utf8.count > 2,
          let st = try entryInfo(url), st.st_mode & S_IFMT == S_IFREG else { return false }
    let dir = url.deletingLastPathComponent()
    try realDirectory(dir)
    let parent = open(dir.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
    guard parent >= 0 else { throw Failure(message:"Cannot check source folder.") }
    defer { close(parent) }
    return try recognizedSidecar(parent,url.lastPathComponent,st)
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
            if header[5] == 2 && ((id == 8 && length != 16) || (id == 10 && length != 4)) { return false }
            if length > 0 { spans.append(start..<(start+length)) }
        }
        spans.sort { $0.lowerBound < $1.lowerBound }
        return !spans.isEmpty && zip(spans,spans.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound }
    }
}

extension OutputRoot {
    // An auxiliary spelling is never a destination override. Require the
    // original UTF-8 name to address the very directory opened via argv.
    func confirmedRequest(_ argument:String) throws -> String {
        guard let transport = environment["BOOMBOX_OUTPUT_REQUEST_B64"] else { return argument }
        var st = stat()
        guard let bytes = Data(base64Encoded:transport),
              let requested = String(data:bytes,encoding:.utf8), requested == argument,
              requested.hasPrefix("/"), !requested.utf8.contains(0),
              !requested.split(separator:"/").contains(".."),
              requested.withCString({ lstat($0,&st) }) == 0,
              st.st_mode & S_IFMT == S_IFDIR, st.st_dev == device, st.st_ino == inode else { throw changed }
        try check()
        return requested
    }

    func protectStorage(_ settings:Settings) throws {
        guard !["/", "/Volumes", "/Users", "/Applications", "/Library", "/System", "/private", "/private/tmp", "/tmp",home.path, NSHomeDirectory()].contains(url.path),
              ![stateDir,cacheDir,settings.work,settings.recordings].contains(where:{ overlap(url,$0) }) else {
            throw Failure(message:"The destination overlaps managed storage.",code:"storage.protected")
        }
    }

    // The preview looks at most as far as the first real entry. Do not share
    // a directory cursor with the descriptor retained for the whole job.
    private func visit(_ parent:Int32, _ body:(String)throws->Bool) throws {
        let scan = openat(parent,".",O_RDONLY|O_DIRECTORY|O_CLOEXEC)
        guard scan >= 0 else { throw unreadable }
        guard let stream = fdopendir(scan) else { close(scan); throw unreadable }
        defer { closedir(stream) }
        while true {
            try cancellation.check()
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw unreadable }
                return
            }
            let name = withUnsafeBytes(of:entry.pointee.d_name) {
                String(bytes:$0.prefix(while:{$0 != 0}),encoding:.utf8)
            }
            guard let name else { throw unreadable }
            if name == "." || name == ".." { continue }
            if try !body(name) { return }
        }
    }

    private var unreadable:Failure {
        Failure(message:"Cannot inspect this output folder.",code:"output.unreadable")
    }

    func isEmpty() throws -> Bool {
        try check()
        var empty = true
        try visit(fd) { _ in empty = false; return false }
        try check()
        return empty
    }

    // Preflight the mount boundary and available space after staging, then
    // traverse live names for removal. Neither pass opens file data.
    func clear(required:Int64, space:OutputSpace) throws {
        var removed = [String]()
        defer { response.payload["deleted_paths"] = removed }
        let failed = Failure(message:"Could not empty the selected folder. Check access and retry.",code:"output.erase_failed")
        let boundary = Failure(message:"Select a subfolder away from system directories and other mounts.",code:"storage.protected")

        func walk(_ parent:Int32, _ parts:[String], remove:Bool) throws {
            try visit(parent) { name in
                var st = stat()
                guard fstatat(parent,name,&st,AT_SYMLINK_NOFOLLOW) == 0 else {
                    if errno == ENOENT { return true }
                    throw failed
                }
                guard st.st_dev == device else { throw boundary }
                let dir = st.st_mode & S_IFMT == S_IFDIR
                if dir {
                    if parts.isEmpty && url.deletingLastPathComponent().path == "/Volumes" &&
                        protectedNames.contains(folded(name)) { throw boundary }
                    let child = openat(parent,name,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW)
                    guard child >= 0 else {
                        if errno == ENOENT { return true }
                        throw failed
                    }
                    defer { close(child) }
                    var opened = stat()
                    guard fstat(child,&opened) == 0, opened.st_dev == device else { throw boundary }
                    try walk(child,parts+[name],remove:remove)
                }
                guard remove else { return true }
                // A moved ancestor must never turn an open descriptor into
                // authority to remove entries outside the approved root.
                let live = try directory(parts,create:false)
                defer { close(live) }
                var a = stat(), b = stat()
                guard fstat(parent,&a) == 0, fstat(live,&b) == 0,
                      a.st_dev == b.st_dev, a.st_ino == b.st_ino else { throw changed }
                try cancellation.check()
                guard unlinkat(live,name,dir ? AT_REMOVEDIR : 0) == 0 else {
                    if errno == ENOENT { return true }
                    throw failed
                }
                response.payload["media_state"] = "erase_started"
                removed.append((parts+[name]).joined(separator:"/"))
                response.payload["deleted"] = removed.count
                #if EVALUATION_FIXTURES
                if environment["BB_TEST_INTERRUPT_ERASE"] == String(removed.count) { throw changed }
                #endif
                return true
            }
        }
        try check()
        try walk(fd,[],remove:false)
        try space.check(fd:fd,required:required,phase:"before_erase")
        try check()
        try walk(fd,[],remove:true)
        try check()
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
        try realDirectory(staged.deletingLastPathComponent())
        let source = open(staged.path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard source >= 0 else {
            throw errno == ENOENT || errno == ELOOP ? PreparedWrite.changed : PreparedWrite.unreadable
        }
        let input = FileHandle(fileDescriptor:source,closeOnDealloc:true)
        defer { try? input.close() }
        var start = stat()
        guard fstat(source,&start) == 0, start.st_mode & S_IFMT == S_IFREG, start.st_nlink == 1 else { throw PreparedWrite.changed }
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
        var sent:Int64 = 0
        let since = now(), total = start.st_size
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
        guard let end = try entryInfo(staged), stamp(start) == stamp(end), try fingerprint(temp,parent:p) == hash else { throw PreparedWrite.changed }
        guard !atomic || renameatx_np(p,partial,p,parts.last!,UInt32(RENAME_EXCL)) == 0 else {
            throw Failure(message:"Unconfirmed file preserved at \(temp.path)",code:"output.unconfirmed")
        }
    }
}
func checkName(_ part:String) throws {
    guard !part.isEmpty, !part.hasPrefix("."),!protectedNames.contains(folded(part)),part.utf8.count <= 255,
          part.utf16.count <= 255,!part.contains("/"),part != ".." else { throw invalid("Unsafe destination name.") }
}
