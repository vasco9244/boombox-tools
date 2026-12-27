import Foundation
import CryptoKit
import Darwin

// ITLibrary uses milliseconds. Music returns seconds, and may represent
// the end of an untrimmed track as either zero or the full duration.
struct PlaybackBounds: Codable, Equatable, CustomStringConvertible {
    let start, end, total: Double
    var duration: Double { end - start }
    var valid: Bool {
        start.isFinite && end.isFinite && total.isFinite && start >= 0 && start < end && end <= total
    }
    var description: String {
        String(format: "Start %.3f s, end %.3f s, duration %.3f s", start, end, total)
    }

    init(start: Double = 0, stop: Double = 0, total: Double) {
        func seconds(_ value: Double) -> Double {
            value < 0 ? value : (value * 1000).rounded() / 1000
        }
        self.start = seconds(start)
        self.end = seconds(stop == 0 ? total : stop)
        self.total = seconds(total)
    }

    init(_ track: Track) {
        self.init(start: track.startTime, stop: track.stopTime, total: track.totalTime)
    }
}

// A numbered publication is evidence. A proposed filename or a directory entry is not.
// Export and record checkpoint their own completed files, then reconcile once per run.
final class PlaylistOutput {
    private struct Input: Encodable {
        let id, title: String
        // Include playback bounds in the signature to prevent reusing a
        // completed file when the requested section of a song has changed.
        let range: PlaybackBounds
        let protected, song: Bool
        let source: String?
    }
    private struct Signature: Encodable {
        let playlistID: String
        let occurrences: [Input]
    }
    private struct Stamp: Codable, Equatable {
        let inode: ino_t
        let size: off_t
        let seconds, nanos: Int
        let hash: String

        init(_ info: stat, _ hash: String) {
            inode = info.st_ino; size = info.st_size
            seconds = info.st_mtimespec.tv_sec; nanos = info.st_mtimespec.tv_nsec
            self.hash = hash
        }
    }
    struct Entry: Codable, Equatable {
        let filename, sha256: String
    }
    // nil means a new job. Never pass the proposed names as saved evidence.
    typealias Validation = (_ saved: Compilation?, _ completed: [String: Entry]) throws -> Void
    private struct PreparedCopy: Codable {
        let filename: String
        let stamp: Stamp
        var entry: Entry { Entry(filename: filename, sha256: stamp.hash) }
    }
    private struct Copies: Codable {
        let signature: String
        let compilation: Compilation?
        var pending: [String: PreparedCopy] = [:]
    }
    private struct State: Codable {
        let format: Int
        let playlistID, signature: String
        var completed: [String: Entry] = [:]
        let compilation: Compilation
        var checksum: String?
        func digest() throws -> String {
            var copy = self
            copy.checksum = nil
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return PlaylistOutput.hex(SHA256.hash(data:try encoder.encode(copy)))
        }
    }

    let signature: String
    private let directory, stateURL, lockURL, copiesURL: URL
    let id: String
    private(set) var compilation: Compilation
    private let stems: [String]
    private var omissions: [String: String] = [:]
    private var checkpointError: Error?
    private var checkpointed = false
    private var publishedCopies: [String: Entry] = [:]

    init(id: String, name: String, tracks: [Track], output: URL) throws {
        guard id.utf8.count <= 64, id.range(of: #"^[0-9A-Za-z]+$"#, options: .regularExpression) != nil,
              !id.contains(where: \.isNewline) else { throw Failure(message: "Invalid playlist ID.") }
        self.id = id; compilation = try Compilation(album:name,artist:Preferences.current().artist,count:tracks.count)
        directory = output.resolvingSymlinksInPath().standardizedFileURL
        let base = "playlist-" + id
        stateURL = directory.appendingPathComponent("." + base + ".json")
        lockURL = directory.appendingPathComponent(".playlist.lock")
        copiesURL = directory.appendingPathComponent("." + base + ".copies.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let plan = Signature(playlistID: id, occurrences: tracks.map {
            Input(id: $0.id, title: $0.title, range: PlaybackBounds($0),
                  protected: $0.protected, song: $0.song, source: $0.location?.absoluteString)
        })
        signature = Self.hex(SHA256.hash(data: try encoder.encode(plan)))
        let width = max(3, String(tracks.count).count)
        stems = tracks.enumerated().map { index, track in
            String(format: "%0*d", width, index + 1) + " " + safeTitle(track.title)
        }
    }

    // Check the whole shared playlist, including other production steps.
    // No publishing, repair or journal cleanup.
    private func preflight(_ state: State, saved: Bool, validate: Validation?) throws {
        let (copies, _) = try readCopies()
        var completed = state.completed
        var checkedPending = Set<String>()
        for (number, pending) in copies.pending {
            let file = directory.appendingPathComponent(pending.filename)
            guard let stamp = try read(file)?.stamp else { continue } // not published
            try checkPending(pending, number: number, stamp: stamp, prior: completed[number])
            checkedPending.insert(number)
            completed[number] = pending.entry
        }
        for (number, entry) in completed {
            try cancellation.check()
            let file = directory.appendingPathComponent(entry.filename)
            if validate != nil {
                guard let stamp = try read(file)?.stamp, stamp.size > 0, stamp.hash == entry.sha256 else {
                    throw Failure(message: "Completed recording missing or changed. \(entry.filename)")
                }
            }
            // Pending copies have already passed checkPending above.
            if !checkedPending.contains(number), let attrs = try info(file), attrs.st_size > 0,
               let ordinal = Int(number) {
                do { try compilation.verifyCompleted(file, ordinal: ordinal) }
                catch { throw Failure(message: "Cannot verify playlist tags for \(clean(file.lastPathComponent)). Use a different empty output folder. \(error.localizedDescription)") }
            }
        }
        try validate?(saved ? state.compilation : nil, completed)
    }

    private func inspect(validate: Validation? = nil) throws {
        try checkOutputVolume(directory)
        var folder = stat()
        if lstat(directory.path, &folder) != 0 {
            guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try validate?(nil, [:])
            return
        }
        try withState { state, identity in
            try preflight(state, saved: identity != nil, validate: validate)
        }
    }

    // A journal can identify old output names even after a title edit.
    // It cannot establish completion or supply missing compilation settings.
    private func priorStems(in contents: [String]) throws -> Set<String> {
        struct Song: Decodable { let ordinal: Int; let title: String }
        struct Session: Decodable {
            let playlistID: String
            let sourceKind: String?
            let tracks: [Song]
        }
        struct Order: Decodable {
            let playlist_id: String?
            let persistent_id, number, title: String
        }
        var names = Set<String>()
        for name in contents where name.hasSuffix(".json") {
            let recording = name.hasPrefix("record-session-")
            let prefix = recording ? "record-session-" : "playlist-order-"
            guard name.hasPrefix(prefix),
                  UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(5))) != nil else { continue }
            try cancellation.check()
            guard let file = try read(directory.appendingPathComponent(name), keepBytes: true) else {
                throw Failure(message: "File changed during read. \(name)")
            }
            if recording {
                let session = try JSONDecoder().decode(Session.self, from: file.bytes)
                guard session.playlistID == id else { continue }
                guard let kind = session.sourceKind.flatMap(CollectionKind.init(rawValue:)) else {
                    throw Failure(message: "Missing or invalid recording source kind. Use a different empty output folder.")
                }
                guard kind == .playlist else { continue }
                let width = max(3, String(session.tracks.count).count)
                for song in session.tracks {
                    names.insert(String(format: "%0*d ", width, song.ordinal) + safeTitle(song.title).lowercased())
                }
            } else {
                let order = try JSONDecoder().decode([Order].self, from: file.bytes)
                guard let owner = order.first?.playlist_id, order.allSatisfy({ $0.playlist_id == owner }) else {
                    throw Failure(message: "Cannot identify the playlist in the order log. Use a different empty output folder.")
                }
                guard owner == id else { continue }
                for row in order {
                    names.insert(row.number + " " + safeTitle(row.title).lowercased())
                }
            }
        }
        return names
    }

    // Check all occurrences, including the exporter's tracks and other ranges.
    // A valid but older (even empty) checkpoint cannot account for later files.
    func checkUnclaimedAudio(_ completed: [String: Entry], accountedFor recovered: Set<String> = [],
                             firstExportDestinations: Set<String>? = nil) throws {
        var folder = stat()
        if lstat(directory.path, &folder) != 0 {
            if errno == ENOENT { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        // Only a first export can treat new destination names as per-item
        // collisions. On continuation, only verified recordings may augment
        // the checkpoint, never the filenames proposed for a new export.
        let known = Set(completed.values.map(\.filename)).union(recovered)
        let names = Set(stems.map { $0.lowercased() })
        let audio: Set<String> = ["m4a","mp4","mp3","aac","wav","aif","aiff","aifc","caf","flac","alac"]
        let contents = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let unknown = contents.filter {
            !known.contains($0) && audio.contains(($0 as NSString).pathExtension.lowercased())
        }
        let prior = try priorStems(in: contents)
        if firstExportDestinations != nil && prior.isEmpty { return }
        for name in unknown {
            let stem = (name as NSString).deletingPathExtension.lowercased()
            if prior.contains(stem) || (names.contains(stem) && firstExportDestinations?.contains(name) != true) {
                throw Failure(message: "Audio file has no matching completion record: \(clean(name)). Restore the original .playlist-\(id).json or choose another empty folder.")
            }
        }
    }

    func preview(validate: Validation? = nil) throws {
        try inspect(validate: validate)
        report("INFO Planned compilation \(clean(compilation.album)) / \(clean(compilation.artist)) / tracks \(compilation.count)")
    }
    // The directory lock serializes the initial choice of name and artist,
    // including concurrent exporters and recorders for different playlist IDs.
    func begin(validate: Validation? = nil) throws {
        try checkOutputVolume(directory)
        // A partially restored folder may also be missing the lock. Reject
        // known conflicts without creating it. Only the locked read can
        // decide which compilation to use.
        if try info(lockURL) == nil {
            let proposed = compilation
            try inspect(validate: validate)
            compilation = proposed
        }
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        try locked { state, identity in
            try preflight(state, saved: identity != nil, validate: validate)
            if identity == nil {
                try save(state,&identity)
            }
            checkpointed = true
        }
    }
    func omit(_ number: String, reason: String) { omissions[number] = clean(reason) }

    private static func hex(_ hash: SHA256.Digest) -> String {
        hash.map { String(format: "%02x", $0) }.joined()
    }

    private func info(_ url: URL) throws -> stat? {
        var result = stat()
        if lstat(url.path, &result) == 0 {
            guard (result.st_mode & S_IFMT) == S_IFREG, result.st_nlink == 1 else {
                throw Failure(message: "Keeping link or special file \(url.lastPathComponent)")
            }
            return result
        }
        if errno == ENOENT { return nil }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    // ENOENT is the only absence. Keep the descriptor pinned through the digest
    // and check for concurrent replacement or edits before accepting the bytes.
    private func read(_ url: URL, keepBytes: Bool = false) throws -> (stamp: Stamp, bytes: Data)? {
        guard let original = try info(url) else { return nil }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var current = stat()
        guard fstat(fd, &current) == 0, current.st_dev == original.st_dev,
              Stamp(current, "") == Stamp(original, ""), current.st_mode & S_IFMT == S_IFREG,
              current.st_nlink == 1 else { throw Failure(message: "File changed during read.") }
        var bytes = Data(), hash = SHA256(), length: Int64 = 0
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hash.update(data: chunk); length += Int64(chunk.count)
            if keepBytes {
                guard length <= 64 * 1024 * 1024 else { throw Failure(message: "Playlist state is too large.") }
                bytes.append(chunk)
            }
        }
        guard let final = try info(url), final.st_dev == original.st_dev, length == original.st_size,
              Stamp(final, "") == Stamp(original, "") else {
            throw Failure(message: "File changed during read. \(url.lastPathComponent)")
        }
        return (Stamp(final, Self.hex(hash.finalize())), bytes)
    }

    private func exclusive(_ action: () throws -> Void) throws {
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw Failure(message: "Cannot open playlist lock \(lockURL.path)") }
        defer { close(fd) }
        let deadline = ProcessInfo.processInfo.systemUptime + 60
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, ProcessInfo.processInfo.systemUptime < deadline else {
                throw Failure(message: "Playlist busy. Retry after the other process finishes.")
            }
            try cancellation.check()
            Thread.sleep(forTimeInterval: 0.05)
        }
        var held = stat()
        guard fstat(fd, &held) == 0, held.st_mode & S_IFMT == S_IFREG, held.st_nlink == 1,
              let lock = try info(lockURL),
              held.st_dev == lock.st_dev, held.st_ino == lock.st_ino else {
            throw Failure(message: "Playlist lock failed.")
        }
        try action()
    }

    private func locked(_ action: (inout State, inout Stamp?) throws -> Void) throws {
        try exclusive {
            try withState(action)
        }
    }

    private func withState(_ action: (inout State, inout Stamp?) throws -> Void) throws {
        let existing = try read(stateURL, keepBytes: true)
        if existing == nil && checkpointed { throw Failure(message: "Playlist state disappeared during processing.") }
        var identity = existing?.stamp
        let other = try FileManager.default.contentsOfDirectory(atPath:directory.path).contains {
            $0.hasPrefix(".playlist-") && $0.hasSuffix(".json") &&
                $0 != stateURL.lastPathComponent && $0 != copiesURL.lastPathComponent
        }
        guard !other else { throw Failure(message:"A different playlist owns this folder. Choose another destination.") }
        if existing == nil, try info(copiesURL) != nil {
            throw Failure(message:"Missing copy plan.")
        }
        var state = State(format: 2, playlistID: id, signature: signature, compilation: compilation)
        if let existing {
            guard let decoded = try? JSONDecoder().decode(State.self, from: existing.bytes),
                  decoded.format == 2, try decoded.digest() == decoded.checksum,
                  decoded.compilation.count == stems.count,
                  !checkpointed || decoded.compilation == compilation else {
                throw Failure(message:"Invalid or legacy playlist state. Choose a different folder.")
            }
            state = decoded
            compilation = state.compilation
            guard state.playlistID == id, state.signature == signature else {
                throw Failure(message: "Playlist plan differs. Check order, membership and playback bounds. Choose another destination.")
            }
            for (number, entry) in state.completed {
                try validate(number, entry.filename)
                guard entry.sha256.utf8.count == 64, entry.sha256.allSatisfy(\.isHexDigit) else {
                    throw Failure(message: "Invalid completion hash.")
                }
            }
        }
        try action(&state, &identity)
    }

    private func validate(_ number: String, _ filename: String) throws {
        let invalid = CharacterSet.newlines.union(.controlCharacters)
        guard let ordinal = Int(number), ordinal > 0, ordinal <= stems.count,
              stems[ordinal - 1].hasPrefix(number + " "),
              (filename as NSString).deletingPathExtension == stems[ordinal - 1],
              !(filename as NSString).pathExtension.isEmpty, !filename.contains("/"),
              !filename.unicodeScalars.contains(where: { invalid.contains($0) })
        else { throw Failure(message: "Invalid playlist position or filename.") }
    }

    // Write and verify a new inode on the same volume. Before rename, journal
    // that identity so a crash on either side of publication is distinguishable.
    private func publish(_ bytes: Data, to url: URL, replacing previous: Stamp? ) throws -> Stamp {
        let staged = directory.appendingPathComponent(".playlist-" + UUID().uuidString + ".tmp")
        let fd = open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var own = stat()
        guard fstat(fd, &own) == 0 else { throw Failure(message: "Cannot verify temporary file.") }
        defer {
            try? handle.close()
            if (try? info(staged))?.st_ino == own.st_ino { _ = unlink(staged.path) }
        }
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        guard let written = try read(staged)?.stamp, written.inode == own.st_ino,
              written.hash == Self.hex(SHA256.hash(data: bytes)) else { throw Failure(message: "Saved data verification failed.") }
        guard try read(staged)?.stamp == written, try read(url)?.stamp == previous else {
            throw Failure(message: "File changed before publication. \(url.lastPathComponent)")
        }
        let rc = previous == nil ? renamex_np(staged.path, url.path, UInt32(RENAME_EXCL)) : rename(staged.path, url.path)
        guard rc == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard try read(url)?.stamp == written else { throw Failure(message: "Cannot verify saved file \(url.path)") }
        return written
    }

    private func save(_ state: State, _ identity: inout Stamp?) throws {
        var verified = state
        verified.checksum = try state.digest()
        identity = try publish(JSONEncoder().encode(verified), to: stateURL, replacing: identity)
    }

    private func readCopies() throws -> (Copies, Stamp?) {
        guard let file = try read(copiesURL, keepBytes: true) else {
            return (Copies(signature: signature, compilation: compilation), nil)
        }
        let copies = try JSONDecoder().decode(Copies.self, from: file.bytes)
        guard copies.signature == signature, copies.compilation == compilation else {
            throw Failure(message: "Missing or mismatched pending copy settings. Use a different empty output folder.")
        }
        guard !copies.pending.isEmpty else { throw Failure(message: "Empty pending copy record.") }
        for (number, copy) in copies.pending { try validate(number, copy.filename) }
        return (copies, file.stamp)
    }

    // Called after readCopies has validated every occurrence and withState
    // has selected the first writer's settings, independent of preferences.
    private func checkPending(_ copy: PreparedCopy, number: String, stamp: Stamp, prior: Entry?) throws {
        guard stamp == copy.stamp, stamp.size > 0, prior == nil || prior == copy.entry,
              let ordinal = Int(number) else {
            throw Failure(message: "Pending audio changed. \(copy.filename)")
        }
        if publishedCopies[number] != copy.entry {
            let file = directory.appendingPathComponent(copy.filename)
            do { try compilation.verifyCopy(file, ordinal: ordinal) }
            catch { throw Failure(message: "Cannot verify playlist tags for \(clean(file.lastPathComponent)). Use a different empty output folder. \(error.localizedDescription)") }
            guard try read(file)?.stamp == stamp else {
                throw Failure(message: "Pending audio changed. \(copy.filename)")
            }
        }
    }

    // Record the staged identity before the exclusive rename. Keep this journal
    // independent of the shared state so a failed state save can be retried.
    func publishCopy(_ number: String, filename: String, staged: URL, inode: ino_t,
                     publishAudio: () throws -> Void) throws {
        try validate(number, filename)
        guard let stamp = try read(staged)?.stamp, stamp.inode == inode, stamp.size > 0 else {
            throw Failure(message: "Cannot verify staged audio \(filename)")
        }
        try locked { _,_ in
            // A competing exporter may already have journaled and published
            // this number while we staged it. Never replace its evidence.
            guard try info(directory.appendingPathComponent(filename)) == nil else {
                throw Failure(message: "Destination already exists")
            }
            let (current, previous) = try readCopies()
            var copies = Copies(signature: signature, compilation: compilation, pending: current.pending)
            let prepared = PreparedCopy(filename: filename, stamp: stamp)
            copies.pending[number] = prepared
            _ = try publish(JSONEncoder().encode(copies), to: copiesURL, replacing: previous)
            try publishAudio()
            publishedCopies[number] = prepared.entry
        }
    }

    // The audio has already been published exclusively. A sidecar failure must
    // not turn a successful audio output into a failed copy/recording or delete it.
    func completed(_ number: String, filename: String, sha256: String? = nil, inode: ino_t? = nil) {
        guard checkpointError == nil else { return }
        do {
            try validate(number, filename)
            guard let stamp = try read(directory.appendingPathComponent(filename))?.stamp, stamp.size > 0,
                  sha256 == nil || stamp.hash == sha256, inode == nil || stamp.inode == inode else {
                throw Failure(message: "Cannot verify saved audio \(filename)")
            }
            try locked { state, identity in
                let entry = Entry(filename: filename, sha256: stamp.hash)
                if state.completed[number] != entry {
                    state.completed[number] = entry
                    try save(state, &identity)
                }
            }
            checkpointed = true
        } catch { checkpointError = error }
    }

    func finish() throws {
        do {
            if let checkpointError { throw checkpointError }
            // Recording can have no eligible tracks and skip begin entirely.
            if !checkpointed { try inspect() }
            if !checkpointed, publishedCopies.isEmpty, try info(stateURL) == nil, try info(copiesURL) == nil {
                var reasons: [String: Int] = [:]
                for stem in stems {
                    let number = String(stem.prefix(while: \.isNumber))
                    reasons[omissions[number] ?? "Pending or awaiting another command", default: 0] += 1
                }
                summary(0, reasons: reasons, action: "No tracks")
                return
            }
            try locked { state, identity in
                let (copies, copyStamp) = try readCopies()
                guard publishedCopies.allSatisfy({ copies.pending[$0]?.entry == $1 || state.completed[$0] == $1 }) else {
                    throw Failure(message: "Copy record changed during processing.")
                }
                var included = [Int]()
                var reasons: [String: Int] = [:]
                for stem in stems {
                    let number = String(stem.prefix(while: \.isNumber))
                    let prepared = copies.pending[number]
                    guard let entry = prepared?.entry ?? state.completed[number] else {
                        reasons[omissions[number] ?? "Pending or awaiting another command", default: 0] += 1
                        continue
                    }
                    guard let file = try read(directory.appendingPathComponent(entry.filename))?.stamp else {
                        reasons["Missing target", default: 0] += 1; continue
                    }
                    if let prepared {
                        try checkPending(prepared, number: number, stamp: file, prior: state.completed[number])
                        state.completed[number] = entry
                    }
                    guard file.size > 0 else { reasons["Empty file", default: 0] += 1; continue }
                    guard file.hash == entry.sha256 else {
                        throw Failure(message: "Completed audio changed. \(entry.filename)")
                    }
                    if let n = Int(number) { included.append(n) }
                }
                if let copyStamp {
                    try save(state, &identity)
                    guard try read(copiesURL)?.stamp == copyStamp, unlink(copiesURL.path) == 0 else {
                        throw Failure(message: "Cannot verify or retire pending copy journal.")
                    }
                }
                guard try read(stateURL)?.stamp == identity else { throw Failure(message:"State changed during verification.") }
                let count = included.count
                Events.active?.summary["playlist_ordinals"] = included
                summary(count, reasons: reasons, action: "verified")
            }
        } catch {
            Events.active?.issue("playlist.failed",error.localizedDescription)
            throw Failure(message: "Playlist update failed. \(clean(compilation.album)) / \(clean(compilation.artist)) / \(error.localizedDescription). Completed files retained.")
        }
    }

    private func summary(_ count: Int, reasons: [String: Int], action: String) {
        Events.active?.summary["playlist_layout"] = "compilation"
        Events.active?.summary["playlist_count"] = count
        let details = reasons.keys.sorted().map { "\($0) × \(reasons[$0]!)" }.joined(separator: ", ")
        report("INFO Playlist \(action). \(clean(compilation.album)) / \(clean(compilation.artist)) / planned \(stems.count), complete \(count), pending \(stems.count - count) \(details)")
    }
}

func withPlaylist(_ output: PlaylistOutput?, validate: PlaylistOutput.Validation? = nil,
                  _ process: () throws -> Void) throws {
    if let output { try output.begin(validate: validate) }
    else { try validate?(nil, [:]) }
    do { try process() }
    catch {
        do { try output?.finish() }
        catch { report("ERROR \(clean(error.localizedDescription))") }
        throw error
    }
    try output?.finish()
}
