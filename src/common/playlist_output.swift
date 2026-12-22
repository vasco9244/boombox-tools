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
        String(format: "開始 %.3f秒・終了 %.3f秒・全長 %.3f秒", start, end, total)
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
    private struct Entry: Codable, Equatable {
        let filename, sha256: String
    }
    private struct PreparedCopy: Codable {
        let filename: String
        let stamp: Stamp
        var entry: Entry { Entry(filename: filename, sha256: stamp.hash) }
    }
    private struct Copies: Codable {
        let signature: String
        var pending: [String: PreparedCopy] = [:]
    }
    private struct State: Codable {
        let format: Int
        let playlistID, signature: String
        var completed: [String: Entry] = [:]
        var published, pending: Stamp?
    }

    let signature: String
    private let directory, stateURL, playlistURL, lockURL, copiesURL: URL
    private let id, name: String
    private let stems: [String]
    private var omissions: [String: String] = [:]
    private var checkpointError: Error?
    private var checkpointed = false
    private var publishedCopies: [String: Entry] = [:]

    init(id: String, name: String, tracks: [Track], output: URL) throws {
        guard id.utf8.count <= 64, id.range(of: #"^[0-9A-Za-z]+$"#, options: .regularExpression) != nil,
              !id.contains(where: \.isNewline) else { throw Failure(message: "プレイリストIDが不正です") }
        self.id = id; self.name = clean(name)
        directory = output.resolvingSymlinksInPath().standardizedFileURL
        let base = "playlist-" + id
        playlistURL = directory.appendingPathComponent(base + ".m3u8")
        stateURL = directory.appendingPathComponent("." + base + ".json")
        lockURL = directory.appendingPathComponent("." + base + ".lock")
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

    func preview() {
        report("INFO M3U8予定: \(name) / \(playlistURL.path)（同じ曲順・再生範囲で完成を確認できた音源のみ）")
    }
    func omit(_ number: String, reason: String) { omissions[number] = clean(reason) }

    private static func hex(_ hash: SHA256.Digest) -> String {
        hash.map { String(format: "%02x", $0) }.joined()
    }

    private func info(_ url: URL) throws -> stat? {
        var result = stat()
        if lstat(url.path, &result) == 0 {
            guard (result.st_mode & S_IFMT) == S_IFREG, result.st_nlink == 1 else {
                throw Failure(message: "通常ファイル以外、またはリンクを保持します: \(url.lastPathComponent)")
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
              current.st_nlink == 1 else { throw Failure(message: "読み取り中にファイルが変わりました") }
        var bytes = Data(), hash = SHA256(), length: Int64 = 0
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hash.update(data: chunk); length += Int64(chunk.count)
            if keepBytes {
                guard length <= 64 * 1024 * 1024 else { throw Failure(message: "M3U8管理情報が大きすぎます") }
                bytes.append(chunk)
            }
        }
        guard let final = try info(url), final.st_dev == original.st_dev, length == original.st_size,
              Stamp(final, "") == Stamp(original, "") else {
            throw Failure(message: "読み取り中にファイルが変わりました: \(url.lastPathComponent)")
        }
        return (Stamp(final, Self.hex(hash.finalize())), bytes)
    }

    private func exclusive(_ action: () throws -> Void) throws {
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw Failure(message: "M3U8のロックを開けません: \(lockURL.path)") }
        defer { close(fd) }
        let deadline = ProcessInfo.processInfo.systemUptime + 60
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, ProcessInfo.processInfo.systemUptime < deadline else {
                throw Failure(message: "M3U8の排他を取得できません。別の処理の終了後に再試行してください")
            }
            try cancellation.check()
            Thread.sleep(forTimeInterval: 0.05)
        }
        var held = stat()
        guard fstat(fd, &held) == 0, held.st_mode & S_IFMT == S_IFREG, held.st_nlink == 1,
              let lock = try info(lockURL),
              held.st_dev == lock.st_dev, held.st_ino == lock.st_ino else {
            throw Failure(message: "M3U8の排他に失敗しました")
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
        if existing == nil && checkpointed { throw Failure(message: "処理途中でM3U8管理情報がなくなりました") }
        var identity = existing?.stamp
        var state = State(format: 1, playlistID: id, signature: signature)
        if let existing {
            state = try JSONDecoder().decode(State.self, from: existing.bytes)
            guard state.format == 1, state.playlistID == id, state.signature == signature else {
                throw Failure(message: "保存済みのM3U8管理情報と今回の出力計画を照合できません。曲順・構成・再生範囲を確認し、別の出力先を指定してください。")
            }
            for (number, entry) in state.completed {
                try validate(number, entry.filename)
                guard entry.sha256.utf8.count == 64, entry.sha256.allSatisfy(\.isHexDigit) else {
                    throw Failure(message: "完成記録のハッシュ値が不正です")
                }
            }
            // A valid JSON document can still have lost some of its receipts.
            // Check the last published lines before adding any new completions.
            if let prior = try read(playlistURL, keepBytes: true),
               prior.stamp == state.published || prior.stamp == state.pending {
                let known = Set(state.completed.values.map { Data(("./" + $0.filename).utf8) })
                guard prior.bytes.split(separator: 10).dropFirst().allSatisfy({ known.contains(Data($0)) }) else {
                    throw Failure(message: "掲載済みの音源と完成記録が一致しないため、既存のM3U8を保持します")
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
        else { throw Failure(message: "M3U8の項目番号またはファイル名が不正です") }
    }

    // Write and verify a new inode on the same volume. Before rename, journal
    // that identity so a crash on either side of publication is distinguishable.
    private func publish(_ bytes: Data, to url: URL, replacing previous: Stamp?,
                         prepare: (Stamp) throws -> Void = { _ in }) throws -> Stamp {
        let staged = directory.appendingPathComponent(".playlist-" + UUID().uuidString + ".tmp")
        let fd = open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var own = stat()
        guard fstat(fd, &own) == 0 else { throw Failure(message: "一時ファイルを確認できません") }
        defer {
            try? handle.close()
            if (try? info(staged))?.st_ino == own.st_ino { _ = unlink(staged.path) }
        }
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        guard let written = try read(staged)?.stamp, written.inode == own.st_ino,
              written.hash == Self.hex(SHA256.hash(data: bytes)) else { throw Failure(message: "保存内容を照合できません") }
        try prepare(written)
        guard try read(staged)?.stamp == written, try read(url)?.stamp == previous else {
            throw Failure(message: "保存直前にファイルが変更されました: \(url.lastPathComponent)")
        }
        let rc = previous == nil ? renamex_np(staged.path, url.path, UInt32(RENAME_EXCL)) : rename(staged.path, url.path)
        guard rc == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard try read(url)?.stamp == written else { throw Failure(message: "保存後のファイルを確認できません: \(url.path)") }
        return written
    }

    private func save(_ state: State, _ identity: inout Stamp?) throws {
        identity = try publish(JSONEncoder().encode(state), to: stateURL, replacing: identity)
    }

    private func readCopies() throws -> (Copies, Stamp?) {
        guard let file = try read(copiesURL, keepBytes: true) else { return (Copies(signature: signature), nil) }
        let copies = try JSONDecoder().decode(Copies.self, from: file.bytes)
        guard copies.signature == signature else {
            throw Failure(message: "保存待ちのコピーと出力計画が異なります。別の出力先を指定してください")
        }
        guard !copies.pending.isEmpty else { throw Failure(message: "保存待ちのコピー記録が空です") }
        for (number, copy) in copies.pending { try validate(number, copy.filename) }
        return (copies, file.stamp)
    }

    // Record the staged identity before the exclusive rename. Keep this journal
    // independent of the shared state so a failed state save can be retried.
    func publishCopy(_ number: String, filename: String, staged: URL, inode: ino_t,
                     publishAudio: () throws -> Void) throws {
        var attempted = false
        do {
            try validate(number, filename)
            guard let stamp = try read(staged)?.stamp, stamp.inode == inode, stamp.size > 0 else {
                throw Failure(message: "保存前の音源を確認できません: \(filename)")
            }
            try exclusive {
                // A competing exporter may already have journaled and published
                // this number while we staged it. Never replace its evidence.
                guard try info(directory.appendingPathComponent(filename)) == nil else {
                    attempted = true
                    throw Failure(message: "コピー先に同名ファイルがあります")
                }
                var (copies, previous) = try readCopies()
                let prepared = PreparedCopy(filename: filename, stamp: stamp)
                copies.pending[number] = prepared
                _ = try publish(JSONEncoder().encode(copies), to: copiesURL, replacing: previous)
                attempted = true
                try publishAudio()
                publishedCopies[number] = prepared.entry
            }
        } catch {
            if attempted { throw error }
            // A playlist error must not prevent an otherwise valid audio copy.
            checkpointError = error
            try publishAudio()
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
                throw Failure(message: "保存した音源の確認に失敗しました: \(filename)")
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
            if !checkpointed, publishedCopies.isEmpty, try info(stateURL) == nil, try info(playlistURL) == nil, try info(copiesURL) == nil {
                var reasons: [String: Int] = [:]
                for stem in stems {
                    let number = String(stem.prefix(while: \.isNumber))
                    reasons[omissions[number] ?? "未処理・別処理待ち", default: 0] += 1
                }
                summary(0, reasons: reasons, action: "初回の掲載対象がないため作成しません")
                return
            }
            try locked { state, identity in
                let (copies, copyStamp) = try readCopies()
                guard publishedCopies.allSatisfy({ copies.pending[$0]?.entry == $1 || state.completed[$0] == $1 }) else {
                    throw Failure(message: "処理途中でコピーの完成記録が変わりました")
                }
                let prior = try read(playlistURL)?.stamp
                guard prior == nil || prior == state.published || prior == state.pending else {
                    throw Failure(message: "利用者作成・外部変更されたM3U8を保持します。別の出力先を指定してください")
                }
                // Only the prior or the prepared identity is ours. Rebuild from
                // the latest verified completions, never from directory listings.
                let recovering = state.pending != nil
                state.published = prior
                state.pending = nil
                var included = [Int]()
                var lines = ["#EXTM3U"], reasons: [String: Int] = [:]
                for stem in stems {
                    let number = String(stem.prefix(while: \.isNumber))
                    let prepared = copies.pending[number]
                    guard let entry = prepared?.entry ?? state.completed[number] else {
                        reasons[omissions[number] ?? "未処理・別処理待ち", default: 0] += 1
                        continue
                    }
                    guard let file = try read(directory.appendingPathComponent(entry.filename))?.stamp else {
                        reasons["参照先不在", default: 0] += 1; continue
                    }
                    if let prepared {
                        guard file == prepared.stamp, file.size > 0 else {
                            throw Failure(message: "保存待ちの音源が変更されています: \(entry.filename)")
                        }
                        state.completed[number] = entry
                    }
                    guard file.size > 0 else { reasons["空ファイル", default: 0] += 1; continue }
                    guard file.hash == entry.sha256 else {
                        throw Failure(message: "完成音源が変更されています: \(entry.filename)")
                    }
                    if let n = Int(number) { included.append(n) }
                    lines.append("./" + entry.filename)
                }
                if let copyStamp {
                    try save(state, &identity)
                    guard try read(copiesURL)?.stamp == copyStamp, unlink(copiesURL.path) == 0 else {
                        throw Failure(message: "保存待ちのコピー記録を確認・整理できません")
                    }
                }
                let count = lines.count - 1
                if count == 0 && prior == nil {
                    summary(count, reasons: reasons, action: "掲載対象がないため作成しません")
                    return
                }
                let bytes = Data((lines.joined(separator: "\n") + "\n").utf8)
                if prior?.hash != Self.hex(SHA256.hash(data: bytes)) {
                    let final = try publish(bytes, to: playlistURL, replacing: prior) { staged in
                        state.pending = staged
                        try save(state, &identity)
                    }
                    Events.active?.effects.append(["kind":"m3u8","path":playlistURL.path,"state":"changed"])
                    state.published = final
                    state.pending = nil
                    try save(state, &identity)
                } else {
                    guard try read(playlistURL)?.stamp == prior, try read(stateURL)?.stamp == identity else {
                        throw Failure(message: "照合中にM3U8か管理情報が変わりました")
                    }
                    // Seal an interrupted transaction even if no line changed.
                    if recovering { try save(state, &identity) }
                }
                if count == 0 { report("WARN M3U8の参照先がすべて欠落または空のため参照行を除きました") }
                Events.active?.summary["playlist_ordinals"] = included
                summary(count, reasons: reasons, action: "照合済み")
            }
        } catch {
            Events.active?.issue("playlist.failed",error.localizedDescription)
            throw Failure(message: "M3U8更新を完了できません: \(name) / \(playlistURL.path) / \(error.localizedDescription)。完成音源は保持します")
        }
    }

    private func summary(_ count: Int, reasons: [String: Int], action: String) {
        Events.active?.summary["playlist_path"] = playlistURL.path
        Events.active?.summary["playlist_count"] = count
        let details = reasons.keys.sorted().map { "\($0) \(reasons[$0]!)件" }.joined(separator: "、")
        report("INFO M3U8 \(action): \(name) / \(playlistURL.path) / 対象 \(stems.count)件・掲載 \(count)件・未掲載 \(stems.count - count)件 \(details)")
    }
}

func withPlaylist(_ output: PlaylistOutput?, _ process: () throws -> Void) throws {
    do { try process() }
    catch {
        do { try output?.finish() }
        catch { report("ERROR \(clean(error.localizedDescription))") }
        throw error
    }
    try output?.finish()
}
