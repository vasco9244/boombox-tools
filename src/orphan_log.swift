import Foundation
import Darwin

struct OrphanDiagnosticLog {
    // Never follow an existing link, including links in an intermediate directory.
    // Create missing components relative to their already opened parent.
    private static func openDirectory(_ url: URL) throws -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        let fd = open(url.path, flags)
        if fd >= 0 { return fd }
        guard errno == ENOENT, url.path != "/" else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let parent = try openDirectory(url.deletingLastPathComponent())
        defer { close(parent) }
        if mkdirat(parent, url.lastPathComponent, 0o700) != 0 && errno != EEXIST {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        let child = openat(parent, url.lastPathComponent, flags)
        guard child >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return child
    }

    static func save(directory: URL, root: String, mediaRoot: String?, lines: [String],
                     completed: Bool = true, runID: UUID = UUID(),
                     write: (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }) throws -> URL {
        let file = directory.appendingPathComponent("diagnosis-\(runID.uuidString).log")
        do {
            // Check both the selected subtree and the full Music media folder
            // before creating even a parent of the diagnostic file.
            let path = MusicImport.canonical(directory).pathComponents.map { $0.lowercased() }
            for source in [root, mediaRoot].compactMap({ $0 }) where !source.isEmpty {
                let media = MusicImport.canonical(URL(fileURLWithPath: source)).pathComponents.map { $0.lowercased() }
                guard !path.starts(with: media) else { throw OrphanError("Cannot save inside the target or media folder.") }
            }
            let folder = try openDirectory(directory)
            defer { close(folder) }
            var info = stat()
            guard fstat(folder, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700 else {
                throw OrphanError("Owner-only directory (0700) required.")
            }

            let fd = openat(folder, file.lastPathComponent, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var original = stat()
            guard fstat(fd, &original) == 0, original.st_mode & S_IFMT == S_IFREG,
                  original.st_uid == geteuid(), original.st_mode & 0o777 == 0o600, original.st_nlink == 1 else {
                throw OrphanError("Cannot verify owner-only regular file.")
            }
            let header = "INFO Scan \(ISO8601DateFormatter().string(from: Date())) / run \(runID.uuidString)"
            var data = Data((header + "\n").utf8)
            for line in lines { data.append(contentsOf: line.utf8); data.append(10) }
            data.append(contentsOf: (completed ? "END Scan complete\n" : "END Scan incomplete\n").utf8)
            try write(stream, data)
            try stream.synchronize()
            try stream.close()

            // Verify the bytes through the path that will be shown to the user.
            let check = open(file.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard check >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            let reader = FileHandle(fileDescriptor: check, closeOnDealloc: true)
            var final = stat()
            guard fstat(check, &final) == 0, final.st_dev == original.st_dev, final.st_ino == original.st_ino,
                  final.st_uid == original.st_uid, final.st_mode == original.st_mode, final.st_nlink == 1,
                  final.st_size == data.count, try reader.readToEnd() == data else {
                throw OrphanError("Saved file identity or content differs.")
            }
            try reader.close()
            return file
        } catch {
            throw OrphanError("Diagnostic log failed (\(file.path)) \(error.localizedDescription)")
        }
    }
}
