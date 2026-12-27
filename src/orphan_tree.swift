import AudioToolbox
import Foundation
import Darwin
import UniformTypeIdentifiers

enum OrphanKind: String, Codable { case audio, folder, sidecar, protected }

struct OrphanEntry: Codable, Equatable {
    let path: String
    let device, inode: UInt64
    let size: Int64
    let kind: OrphanKind
    let reason: String?
    let mode: mode_t
    let owner: uid_t
    let group: gid_t
    let flags, generation: UInt32
    let links: nlink_t
    let birth, birthNS, modified, modifiedNS, changed, changedNS: Int

    fileprivate init(_ path: String, _ s: stat, _ kind: OrphanKind, _ reason: String? = nil) {
        self.path = path
        device = UInt64(bitPattern: Int64(s.st_dev))
        inode = s.st_ino
        size = s.st_size
        self.kind = kind
        self.reason = reason
        mode = s.st_mode
        owner = s.st_uid
        group = s.st_gid
        flags = s.st_flags
        generation = s.st_gen
        links = s.st_nlink
        birth = s.st_birthtimespec.tv_sec
        birthNS = s.st_birthtimespec.tv_nsec
        modified = s.st_mtimespec.tv_sec
        modifiedNS = s.st_mtimespec.tv_nsec
        changed = s.st_ctimespec.tv_sec
        changedNS = s.st_ctimespec.tv_nsec
    }

    // Removing one of our files changes the containing directory's size and dates.
    // It does not change its identity, flags or permissions.
    private func sameObject(as other: Self) -> Bool {
        kind == other.kind && path.utf8.elementsEqual(other.path.utf8)
            && device == other.device && inode == other.inode && birth == other.birth
            && birthNS == other.birthNS && generation == other.generation && mode == other.mode
            && flags == other.flags && owner == other.owner && group == other.group
    }

    fileprivate func sameDirectory(as other: Self) -> Bool {
        kind == .folder && sameObject(as: other)
    }

    // Relocating the top-level item can update its ctime. The payload and
    // modification time must still match the last scan immediately before moving.
    fileprivate func sameAfterMove(as other: Self) -> Bool {
        sameObject(as: other) && links == other.links && size == other.size &&
            modified == other.modified && modifiedNS == other.modifiedNS
    }
}

private struct TreeError: LocalizedError {
    let errorDescription: String?
    init(_ reason: String, _ path: String) {
        errorDescription = "\(reason) \(path.debugDescription)"
    }
}

private func parentOf(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
private func basenameOf(_ path: String) -> String { (path as NSString).lastPathComponent }

private func fileInfo(_ fd: Int32, _ path: String) throws -> stat {
    var s = stat()
    guard fstat(fd, &s) == 0 else { throw TreeError("Cannot verify identity", path) }
    return s
}

private func physicalPath(_ fd: Int32) throws -> String {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard fcntl(fd, F_GETPATH, &buffer) == 0, let path = String(validatingUTF8: buffer),
          path.hasPrefix("/") else { throw TreeError("Cannot verify physical path", "") }
    return path
}

private func openDirectory(_ path: String) throws -> Int32 {
    guard !path.isEmpty, !path.utf8.contains(0) else { throw TreeError("Invalid path", path) }
    // /tmp and /var are macOS's aliases. Do not silently resolve a user-supplied link.
    var path = path
    for alias in ["/tmp", "/var"] where path == alias || path.hasPrefix(alias + "/") {
        path = "/private" + path
    }
    let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard fd >= 0 else { throw TreeError("Link or inaccessible directory", path) }
    return fd
}

private struct MountIdentity: Equatable {
    let fs0, fs1: Int32
    init(_ fd: Int32, _ path: String) throws {
        var fs = statfs()
        guard fstatfs(fd, &fs) == 0 else { throw TreeError("Cannot verify volume", path) }
        fs0 = fs.f_fsid.val.0
        fs1 = fs.f_fsid.val.1
    }
}

private struct MediaLayout {
    let root: String
    let mediaRoot: String
    private static let packages: Set<String> = [
        "movpkg", "musiclibrary", "musiclibrarydb", "app", "bundle", "framework",
        "pkg", "photoslibrary", "photolibrary", "band", "logicx", "rtfd", "workflow"
    ]
    private static let reserved: Set<String> = [
        "automatically add to music", "automatically add to itunes",
        "ミュージックに自動的に追加", "自動的にミュージックに追加",
        "itunes に自動的に追加", "自動的に itunes に追加",
        "downloads", "downloads-music", "album artwork", "cache", "caches",
        "previous music libraries", "previous itunes libraries", "mobile applications",
        "file imports", "youtube imports"
    ]
    private static let containers: Set<String> = [
        "music", "apple music", "movies", "tv shows", "podcasts", "audiobooks", "music videos"
    ]

    private static func key(_ path: String) -> String {
        let name = basenameOf(path).lowercased()
        return name.hasSuffix(".localized") ? String(name.dropLast(10)) : name
    }

    private func mediaLevel(_ path: String) -> Bool {
        path == mediaRoot || (parentOf(path) == mediaRoot &&
            ["media", "itunes media", "itunes music"].contains(Self.key(path)))
    }

    func inScope(_ path: String) -> Bool {
        path == root || path == mediaRoot || path.utf8.starts(with: (root + "/").utf8)
            || path.utf8.starts(with: (mediaRoot + "/").utf8)
    }

    func barrier(_ path: String) -> String? {
        let name = Self.key(path)
        let ext = (path as NSString).pathExtension.lowercased()
        if Self.packages.contains(ext) { return "Streaming package, database or bundle" }
        if !ext.isEmpty, let type = UTType(filenameExtension: ext),
           type.conforms(to: .package) || type.conforms(to: .bundle) { return "Package" }
        if mediaLevel(parentOf(path)), Self.reserved.contains(name) { return "Managed or watched by Music" }
        if inScope(path), basenameOf(path).hasPrefix(".") { return "Hidden area" }
        return nil
    }

    func container(_ path: String) -> String? {
        if mediaLevel(path) || (mediaLevel(parentOf(path)) && Self.containers.contains(Self.key(path))) {
            return "Managed media directory"
        }
        return nil
    }
}

private struct TreeScanner {
    let device: dev_t
    let layout: MediaLayout
    var entries: [String: OrphanEntry] = [:]
    fileprivate static let unsafeFlags = UInt32(UF_IMMUTABLE | UF_APPEND | UF_HIDDEN | SF_DATALESS | SF_IMMUTABLE | SF_APPEND | SF_NOUNLINK)

    // AudioToolbox reads the already verified descriptor. Never reopen a
    // pathname or follow an alias. Probe a packet, not the whole music library.
    private static func audio(_ fd: Int32, _ ext: String, _ size: Int64) -> Bool {
        guard size > 0 else { return false }
        let types: [AudioFileTypeID]
        switch ext {
        case "m4a", "m4p": types = [kAudioFileM4AType, kAudioFileMPEG4Type]
        case "mp3": types = [kAudioFileMP3Type]
        case "aac": types = [kAudioFileAAC_ADTSType]
        case "aif", "aiff": types = [kAudioFileAIFFType, kAudioFileAIFCType]
        case "wav": types = [kAudioFileWAVEType, kAudioFileRF64Type]
        default: return false
        }
        struct Source { let fd: Int32, size: Int64 }
        var source = Source(fd: fd, size: size)
        return withUnsafeMutablePointer(to: &source) { context in
            var file: AudioFileID?
            let status = AudioFileOpenWithCallbacks(context, { context, offset, count, buffer, actual in
                let fd = context.assumingMemoryBound(to: Source.self).pointee.fd
                let n = pread(fd, buffer, Int(count), offset)
                guard n >= 0 else { actual.pointee = 0; return kAudioFileUnspecifiedError }
                actual.pointee = UInt32(n)
                return noErr
            }, nil, { $0.assumingMemoryBound(to: Source.self).pointee.size }, nil, types[0], &file)
            guard status == noErr, let file else { return false }
            defer { AudioFileClose(file) }
            var type = AudioFileTypeID(), bytes = UInt64()
            var length = UInt32(MemoryLayout.size(ofValue: type))
            guard AudioFileGetProperty(file, kAudioFilePropertyFileFormat, &length, &type) == noErr,
                  types.contains(type) else { return false }
            length = UInt32(MemoryLayout.size(ofValue: bytes))
            guard AudioFileGetProperty(file, kAudioFilePropertyAudioDataByteCount, &length, &bytes) == noErr,
                  bytes > 0, bytes <= UInt64(size) else { return false }
            var buffer = [UInt8](repeating: 0, count: 65536)
            var packet = AudioStreamPacketDescription(), count: UInt32 = 1
            length = UInt32(buffer.count)
            return AudioFileReadPacketData(file, false, &length, &packet, 0, &count, &buffer) == noErr
                && count == 1 && length > 0
        }
    }

    // Only positively identified sidecars may accompany an approved directory.
    // Unknown extensions, unreadable data and binary media renamed to .txt stay put.
    private static func sidecar(_ fd: Int32, _ ext: String, _ size: Int64) -> Bool {
        let memo = ["txt", "md", "markdown", "nfo"].contains(ext)
        if memo && size > 4 * 1024 * 1024 { return false }
        let n = memo ? Int(size) : Int(min(16, size))
        var bytes = [UInt8](repeating: 0, count: n)
        guard n == 0 || read(fd, &bytes, n) == n else { return false }
        if memo {
            guard let text = String(bytes: bytes, encoding: .utf8) else { return false }
            return text.unicodeScalars.allSatisfy { $0.value >= 32 || [9,10,13].contains($0.value) }
        }
        switch ext {
        case "jpg", "jpeg": return bytes.starts(with: [0xff, 0xd8, 0xff])
        case "png": return bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
        case "gif": return bytes.starts(with: "GIF87a".utf8) || bytes.starts(with: "GIF89a".utf8)
        case "webp": return bytes.starts(with: "RIFF".utf8) && bytes.dropFirst(8).starts(with: "WEBP".utf8)
        case "pdf": return bytes.starts(with: "%PDF-".utf8)
        default: return false
        }
    }

    fileprivate static func finderProtected(_ fd: Int32) -> Bool {
        var info = [UInt8](repeating: 0, count: 32)
        let count = fgetxattr(fd, "com.apple.FinderInfo", &info, 32, 0, 0)
        if count < 0 { return errno != ENOATTR && errno != ENOTSUP }
        // Alias, invisible or custom package bit.
        return count != 32 || (info[8] & 0xe0) != 0
    }

    mutating func visit(_ parent: Int32, _ path: String, _ name: String) throws {
        var s = stat()
        guard fstatat(parent, name, &s, AT_SYMLINK_NOFOLLOW) == 0, s.st_size >= 0,
              entries[path] == nil else { throw TreeError("Contents changed or identity unknown", path) }
        func protected(_ reason: String) -> OrphanEntry { OrphanEntry(path, s, .protected, reason) }
        let type = s.st_mode & S_IFMT
        if s.st_dev != device { entries[path] = protected("Different volume"); return }
        if type != S_IFDIR && type != S_IFREG { entries[path] = protected("Link or special file"); return }
        let ds = name == ".DS_Store" && type == S_IFREG
        if (!ds && name.hasPrefix(".")) || (s.st_flags & Self.unsafeFlags) != 0 {
            entries[path] = protected("Hidden, protected or unavailable"); return
        }
        if type == S_IFDIR, let reason = layout.barrier(path) {
            entries[path] = protected(reason); return
        }
        if type == S_IFREG && s.st_nlink != 1 { entries[path] = protected("Hard link"); return }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (type == S_IFDIR ? O_DIRECTORY : 0))
        guard fd >= 0 else { entries[path] = protected("Unreadable"); return }
        defer { close(fd) }
        let observed = OrphanEntry(path, s, .protected)
        guard try OrphanEntry(path, fileInfo(fd, path), .protected) == observed else {
            throw TreeError("Identity changed", path)
        }
        if Self.finderProtected(fd) { entries[path] = protected("Finder metadata or unknown attributes"); return }
        if type == S_IFDIR {
            entries[path] = OrphanEntry(path, s, .folder, layout.container(path))
            try enumerate(fd, path)
        } else {
            let ext = (name as NSString).pathExtension.lowercased()
            if Self.audio(fd, ext, s.st_size) {
                entries[path] = OrphanEntry(path, s, .audio)
            } else if ds || Self.sidecar(fd, ext, s.st_size) {
                entries[path] = OrphanEntry(path, s, .sidecar)
            } else {
                entries[path] = protected("Unsupported, video or unverifiable audio")
            }
        }
        guard try OrphanEntry(path, fileInfo(fd, path), .protected) == observed else {
            throw TreeError("Item changed during scan", path)
        }
    }

    mutating func enumerate(_ fd: Int32, _ path: String) throws {
        // Work relative to the open parent. A replaced ancestor cannot redirect traversal.
        let copy = dup(fd)
        guard copy >= 0 else { throw TreeError("Cannot continue scan", path) }
        guard let dir = fdopendir(copy) else { close(copy); throw TreeError("Cannot open contents", path) }
        defer { closedir(dir) }
        while true {
            errno = 0
            guard let item = readdir(dir) else {
                if errno != 0 { throw TreeError("Cannot read contents", path) }
                return
            }
            let count = Int(item.pointee.d_namlen)
            let name = withUnsafeBytes(of: &item.pointee.d_name) {
                String(bytes: $0.prefix(count), encoding: .utf8)
            }
            guard let name, !name.isEmpty, !name.contains("/") else { throw TreeError("Invalid entry name", path) }
            if name == "." || name == ".." { continue }
            try visit(fd, path + "/" + name, name)
        }
    }
}

struct OrphanTree {
    let root: String
    let entries: [String: OrphanEntry]
    private let children: [String: [String]]
    private let ancestors: [OrphanEntry]
    private let volume: MountIdentity
    private let layout: MediaLayout

    static func referenceIdentity(_ path: String) throws -> (device: UInt64, inode: UInt64)? {
        var s = stat()
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw TreeError("Invalid reference path", path) }
        // Music may address the same object through a hard link or a symlink.
        if fstatat(AT_FDCWD, path, &s, 0) == 0 { return (UInt64(bitPattern: Int64(s.st_dev)), s.st_ino) }
        if errno == ENOENT || errno == ENOTDIR { return nil }
        throw TreeError("Cannot verify target", path)
    }

    private static func ancestry(_ path: String, _ layout: MediaLayout) throws -> [OrphanEntry] {
        var result: [OrphanEntry] = []
        var parent = path
        while parent != "/" {
            var s = stat()
            guard lstat(parent, &s) == 0, s.st_mode & S_IFMT == S_IFDIR,
                  layout.barrier(parent) == nil, ![".trash", ".trashes"].contains(basenameOf(parent).lowercased())
            else { throw TreeError("Linked or managed ancestor", parent) }
            // Selecting a protected folder or one of its children as the root
            // must not bypass the flags checked during normal descent.
            if layout.inScope(parent) {
                let fd = try openDirectory(parent)
                defer { close(fd) }
                let opened = try fileInfo(fd, parent)
                guard opened.st_ino == s.st_ino, opened.st_dev == s.st_dev,
                      opened.st_flags & TreeScanner.unsafeFlags == 0, !TreeScanner.finderProtected(fd)
                else { throw TreeError("Hidden or protected ancestor", parent) }
            }
            result.append(OrphanEntry(parent, s, .folder))
            parent = parentOf(parent)
        }
        return result
    }

    static func scan(_ path: String, mediaRoot: String? = nil) throws -> Self {
        let fd = try openDirectory(path)
        defer { close(fd) }
        let root = try physicalPath(fd)
        guard root != "/" else { throw TreeError("Cannot scan a filesystem root", root) }
        var media = root
        if let mediaRoot {
            let mediaFD = try openDirectory(mediaRoot)
            defer { close(mediaFD) }
            media = try physicalPath(mediaFD)
        }
        let layout = MediaLayout(root: root, mediaRoot: media)
        let ancestors = try ancestry(root, layout)
        let volume = try MountIdentity(fd, root)
        let first = try fileInfo(fd, root)
        let entry = OrphanEntry(root, first, .folder)
        var scanner = TreeScanner(device: first.st_dev, layout: layout, entries: [root: entry])
        try scanner.enumerate(fd, root)
        guard try OrphanEntry(root, fileInfo(fd, root), .folder) == entry else {
            throw TreeError("Root changed during scan", root)
        }
        // Avoid filtering the entire media tree for each selected folder.
        let children = Dictionary(grouping: scanner.entries.keys.lazy.filter { $0 != root }, by: parentOf)
        let tree = Self(root: root, entries: scanner.entries, children: children,
                        ancestors: ancestors, volume: volume, layout: layout)
        try tree.verifyPath(root)
        return tree
    }

    // Recheck every component including those above the chosen media root. Dates
    // of ancestors outside the selected subtree can change due to sibling moves.
    private func verifyPath(_ directory: String) throws {
        let fd = try openDirectory(directory)
        defer { close(fd) }
        let chain = try Self.ancestry(directory, layout)
        guard try physicalPath(fd).utf8.elementsEqual(directory.utf8),
              try MountIdentity(fd, directory) == volume, chain.contains(where: { $0.path == root }) else {
            throw TreeError("Parent, volume or root boundary changed", directory)
        }
        for entry in chain {
            let old = entries[entry.path] ?? ancestors.first { $0.path == entry.path }
            guard let old, old.sameDirectory(as: entry) else {
                throw TreeError("Ancestor identity changed", entry.path)
            }
        }
    }

    func validateRoot() throws { try verifyPath(root) }

    @discardableResult
    func validate(_ path: String, moved: Set<String>) throws -> [String: OrphanEntry] {
        guard let original = entries[path], path.utf8.elementsEqual(original.path.utf8),
              path.utf8.starts(with: (root + "/").utf8), original.reason == nil,
              original.kind == .audio || original.kind == .folder else {
            throw TreeError("Not eligible to move", path)
        }
        let parent = parentOf(path)
        try verifyPath(parent)
        let fd = try openDirectory(parent)
        defer { close(fd) }
        var scanner = TreeScanner(device: try fileInfo(fd, parent).st_dev, layout: layout)
        try scanner.visit(fd, path, basenameOf(path))
        var expected = [path: original]
        var changedParents = Set<String>()
        if original.kind == .folder {
            var descendants = children[path] ?? []
            while let child = descendants.popLast() {
                guard let item = entries[child] else { throw TreeError("Missing inventory", child) }
                if let nested = children[child] { descendants.append(contentsOf: nested) }
                if item.kind == .audio && moved.contains(child) {
                    changedParents.insert(parentOf(child))
                } else {
                    guard item.reason == nil && (item.kind == .folder || item.kind == .sidecar) else {
                        throw TreeError("Contains protected or unmoved audio", child)
                    }
                    expected[child] = item
                }
            }
        }
        guard expected.count == scanner.entries.count else { throw TreeError("Item count changed", path) }
        for (key, before) in expected {
            guard let after = scanner.entries[key], before.path.utf8.elementsEqual(after.path.utf8),
                  changedParents.contains(key) ? before.sameDirectory(as: after) : before == after else {
                throw TreeError("Identity or contents changed", key)
            }
        }
        try verifyPath(parent)
        return scanner.entries
    }

    // The returned URL can have a different name. Open only that item, verify
    // its identity before descending, and use the original names as comparison keys.
    func verifyMove(_ path: String, destination: URL, before: [String: OrphanEntry]) throws {
        let error = TreeError("Identity or contents differ after move", path)
        var s = stat()
        guard let item = before[path], destination.isFileURL,
              lstat(path, &s) == -1, errno == ENOENT,
              lstat(destination.path, &s) == 0,
              item.sameAfterMove(as: OrphanEntry(path, s, item.kind)) else { throw error }
        guard item.kind == .folder else { return }
        let fd = try openDirectory(destination.path)
        defer { close(fd) }
        let opened = try fileInfo(fd, path)
        let top = OrphanEntry(path, opened, .folder)
        guard item.sameAfterMove(as: top), try MountIdentity(fd, path) == volume else { throw error }
        var scanner = TreeScanner(device: opened.st_dev, layout: layout)
        try scanner.enumerate(fd, path)
        guard scanner.entries.count + 1 == before.count,
              scanner.entries.allSatisfy({ key, entry in
                  before[key] == entry && before[key]?.path.utf8.elementsEqual(entry.path.utf8) == true
              }),
              try OrphanEntry(path, fileInfo(fd, path), .folder) == top,
              lstat(destination.path, &s) == 0, OrphanEntry(path, s, .folder) == top else { throw error }
    }
}
