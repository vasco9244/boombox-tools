import Foundation
import Dispatch
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class ImportCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var interrupted = false
    private var sources: [DispatchSourceSignal] = []
    init() {
        for number in [SIGINT, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { [weak self] in
                guard let self = self else { return }
                self.lock.lock(); self.interrupted = true; self.lock.unlock()
            }
            sources.append(source); source.resume()
        }
    }
    func requested() -> Bool { lock.lock(); defer { lock.unlock() }; return interrupted }
}

struct MusicImportError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

typealias MusicRequest = (String, [String: Any]) throws -> Any

enum MusicImport {
    static func support(in home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/boombox-tools", isDirectory: true)
    }

    // Check every application-owned component before using it as a parent.
    static func privateDirectory(_ directory: URL) throws {
        var info = stat()
        guard (mkdir(directory.path, 0o700) == 0 || errno == EEXIST),
              lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else {
            throw MusicImportError("Cannot secure a workspace at  " + directory.path)
        }
    }

    static func sessions(in root: URL, for task: String) throws -> URL {
        let folder = root.appendingPathComponent(task, isDirectory: true)
        try privateDirectory(folder)
        let sessions = folder.appendingPathComponent("sessions", isDirectory: true)
        try privateDirectory(sessions)
        return sessions
    }

    private struct Identity: Equatable {
        let device: Int64
        let inode: UInt64
    }
    private static func identity(_ url: URL, kind: mode_t) -> Identity? {
        var info = stat()
        guard fstatat(AT_FDCWD, url.path, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & mode_t(S_IFMT) == kind else { return nil }
        return Identity(device: Int64(info.st_dev), inode: UInt64(info.st_ino))
    }
    static func withLock<T>(_ root: URL, _ body: () throws -> T) throws -> T {
        try privateDirectory(root)
        // O_NONBLOCK also prevents a replaced FIFO from blocking before fstat.
        let fd = open(root.appendingPathComponent("import.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw MusicImportError("Cannot open lock.") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_nlink == 1, info.st_uid == geteuid() else {
            throw MusicImportError("Lock is not a regular file.")
        }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw MusicImportError("Another Music import is running.") }
        return try body()
    }

    static func canonical(_ url: URL) -> URL {
        // Resolve the existing prefix consistently even before creating a session.
        var parent = url
        var suffix: [String] = []
        while true {
            if let path = realpath(parent.path, nil) {
                defer { free(path) }
                return suffix.reversed().reduce(URL(fileURLWithPath: String(cString: path))) {
                    $0.appendingPathComponent($1)
                }
            }
            guard errno == ENOENT, parent.path != "/", !parent.lastPathComponent.isEmpty else {
                return url.resolvingSymlinksInPath().standardizedFileURL
            }
            suffix.append(parent.lastPathComponent)
            parent.deleteLastPathComponent()
        }
    }

    static func contains(_ root: URL, _ file: URL) -> Bool {
        let a = canonical(root).pathComponents.map { $0.precomposedStringWithCanonicalMapping }
        let b = canonical(file).pathComponents.map { $0.precomposedStringWithCanonicalMapping }
        return b.count > a.count && Array(b.prefix(a.count)) == a
    }

    static func object(_ value: Any) throws -> [String: Any] {
        guard let dict = value as? [String: Any] else { throw MusicImportError("Invalid Music response.") }
        return dict
    }

    static func verifyTrack(_ track: [String: Any], media: URL) throws -> URL {
        guard let path = track["location"] as? String, !path.isEmpty else { throw MusicImportError("Music has no local destination.") }
        let url = canonical(URL(fileURLWithPath: path))
        guard contains(media, url), (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw MusicImportError("Cannot confirm a location inside the Music media folder.")
        }
        return url
    }

    // The caller owns the shared lock and supplies the waveform verifier.
    // Only this invocation's unchanged private copy and directories are removable.
    static func register(ready: URL, media: URL, group: String, marker: String, playlist: String?, bridge: MusicRequest,
                         verify: (URL, URL) throws -> Void, log: (String) -> Void) throws -> URL {
        let fm = FileManager.default
        guard !group.isEmpty, !group.contains("/"), group != ".", group != ".." else { throw MusicImportError("Invalid import directory name.") }
        let parent = canonical(media).appendingPathComponent(group, isDirectory: true)
        guard contains(media, parent) else { throw MusicImportError("Import directory is outside the media folder.") }
        let createdParent = !fm.fileExists(atPath: parent.path)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        guard let parentID = identity(parent, kind: mode_t(S_IFDIR)) else { throw MusicImportError("Import path is not a real directory.") }
        let folder = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        guard let folderID = identity(folder, kind: mode_t(S_IFDIR)), contains(media, folder) else { throw MusicImportError("Cannot verify import directory.") }
        let target = folder.appendingPathComponent(ready.lastPathComponent)
        var ownedCopy: Identity?
        var attempted = false
        var confirmedReference = false
        func unchangedDirectories() -> Bool {
            identity(parent, kind: mode_t(S_IFDIR)) == parentID && identity(folder, kind: mode_t(S_IFDIR)) == folderID
        }
        func unchangedCopy() -> Bool {
            guard let ownedCopy = ownedCopy else { return false }
            return unchangedDirectories() && identity(target, kind: mode_t(S_IFREG)) == ownedCopy
        }
        // A tag editor can change bytes without replacing the inode. Never
        // discard such a copy, even if Music reports no current reference.
        func discardPrivateCopy() {
            var info = stat()
            guard unchangedCopy(), fm.contentsEqual(atPath: ready.path, andPath: target.path),
                  unchangedDirectories(), lstat(target.path, &info) == 0,
                  info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_nlink == 1,
                  Identity(device: Int64(info.st_dev), inode: UInt64(info.st_ino)) == ownedCopy else {
                log("INFO Cannot verify import copy ownership or changes. Keeping \(target.path)")
                return
            }
            if unlink(target.path) != 0 { log("INFO Cannot clean up import copy \(target.path)") }
        }
        defer {
            if unchangedCopy() {
                if !attempted {
                    discardPrivateCopy()
                } else if !confirmedReference {
                    // A failed reference query never authorizes deletion. Check ownership
                    // again after the external call, which may move or replace the file.
                    do {
                        guard let refs = try bridge("references", ["path": target.path]) as? [[String: Any]] else { throw MusicImportError("Unknown reference state.") }
                        if refs.isEmpty { discardPrivateCopy() }
                    } catch { log("INFO Reference state unknown. Keeping \(target.path) / \(error.localizedDescription)") }
                }
            } else if fm.fileExists(atPath: target.path) {
                log("INFO Cannot confirm ownership. Keeping \(target.path)")
            }
            // rmdir cannot remove any unexpected content. Never follow replacement paths.
            if unchangedDirectories() { _ = rmdir(folder.path) }
            if createdParent && identity(parent, kind: mode_t(S_IFDIR)) == parentID { _ = rmdir(parent.path) }
        }
        try fm.copyItem(at: ready, to: target)
        ownedCopy = identity(target, kind: mode_t(S_IFREG))
        guard unchangedCopy() else { throw MusicImportError("Cannot verify import copy ownership.") }
        let handle = try FileHandle(forWritingTo: target)
        try handle.synchronize(); try handle.close()
        guard fm.contentsEqual(atPath: ready.path, andPath: target.path) else { throw MusicImportError("Import copy content differs.") }
        try verify(ready, target)
        guard unchangedCopy() else { throw MusicImportError("Import copy replaced during verification.") }
        attempted = true
        let track = try object(bridge("add", ["path": target.path, "marker": marker]))
        let first = try verifyTrack(track, media: media)
        if first.path == canonical(target).path { confirmedReference = true }
        try verify(ready, first)
        guard let id = track["id"] as? String, !id.isEmpty else { throw MusicImportError("Missing Music track ID.") }
        #if BOOMBOX_UNIFIED
        // Commit only after verifying the actual registered audio. An optional
        // playlist failure can then be retried without registering twice.
        _ = try bridge("confirmed", ["id":id])
        #endif
        if let playlist = playlist { _ = try bridge("playlist", ["id": id, "name": playlist]) }
        let final = try verifyTrack(object(bridge("status", ["id": id])), media: media)
        if final.path == canonical(target).path { confirmedReference = true }
        try verify(ready, final)
        return final
    }
}
