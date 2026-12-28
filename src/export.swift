import Foundation
import Darwin
import CryptoKit
import iTunesLibrary

struct Failure: LocalizedError {
    let message: String
    var exitCode: Int32 = 1
    var errorDescription: String? { message }
}
func report(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
let fm = FileManager.default

// 共通ログ処理は生成時に追加します。

func newExportLog(at url: URL) throws -> FileHandle {
    let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
    guard fd >= 0 else {
        throw Failure(message: "Cannot create log \(url.path). \(String(cString: strerror(errno)))")
    }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
}

func writeLogRow(_ fields: [String], to handle: FileHandle) throws {
    let line = fields.map(clean).joined(separator: "\t") + "\n"
    try handle.write(contentsOf: Data(line.utf8))
}
// An open source descriptor pins the inode, but not its bytes. Feed the tag
// reader and FFmpeg the same private snapshot, even during an in-place edit.
private final class TrimInput {
    let url: URL
    let handle: FileHandle
    private let source: FileHandle
    private let original: stat
    private let digest: SHA256.Digest

    init(_ url: URL, shouldCancel: () -> Bool) throws {
        self.url = url
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        source = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        original = info

        // Unlink before writing any audio. Only the read-only descriptor
        // survives initialization. No cleanup path is needed on cancellation.
        let path = fm.temporaryDirectory.appendingPathComponent(".boombox-trim-" + UUID().uuidString).path
        let out = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard out >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let writer = FileHandle(fileDescriptor: out, closeOnDealloc: true)
        let reader = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        let removed = unlink(path) == 0
        guard reader >= 0 else { throw POSIXError(.EIO) }
        handle = FileHandle(fileDescriptor: reader, closeOnDealloc: true)
        var a = stat(), b = stat()
        guard removed, fstat(out, &a) == 0, fstat(reader, &b) == 0, a.st_nlink == 0,
              a.st_dev == b.st_dev, a.st_ino == b.st_ino else { throw POSIXError(.EIO) }
        digest = try Self.read(source, size: info.st_size, copyTo: writer, shouldCancel: shouldCancel)
        try writer.close()
        guard fstat(reader, &b) == 0, b.st_size == info.st_size else { throw POSIXError(.EIO) }
        try check(shouldCancel)
    }

    private static func read(_ file: FileHandle, size: off_t, copyTo writer: FileHandle? = nil,
                             shouldCancel: () -> Bool) throws -> SHA256.Digest {
        try file.seek(toOffset: 0)
        var hash = SHA256(), remaining = size
        while remaining > 0 {
            if shouldCancel() { throw Failure(message: "Copy cancelled.") }
            guard let bytes = try file.read(upToCount: min(Int(remaining), 262144)), !bytes.isEmpty
            else { throw POSIXError(.ESTALE) }
            try writer?.write(contentsOf: bytes)
            hash.update(data: bytes)
            remaining -= off_t(bytes.count)
        }
        return hash.finalize()
    }

    // Check the pinned original, not a second open of a possibly swapped path.
    // ctime is not a content version. Even a restored mtime must not hide edits.
    func check(_ shouldCancel: () -> Bool) throws {
        func matches(_ current: stat) -> Bool {
            current.st_dev == original.st_dev && current.st_ino == original.st_ino &&
            current.st_size == original.st_size &&
            current.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec &&
            current.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec
        }
        var file = stat(), path = stat()
        guard fstat(source.fileDescriptor, &file) == 0, matches(file),
              try Self.read(source, size: original.st_size, shouldCancel: shouldCancel) == digest,
              fstat(source.fileDescriptor, &file) == 0, matches(file),
              lstat(url.path, &path) == 0, matches(path) else {
            throw Failure(message: "File changed during read. \(url.lastPathComponent)")
        }
    }
}

private func trimCopy(_ track: Track, input: TrimInput, destination: URL, log: URL,
              shouldCancel: () -> Bool) throws {
    let source = input.url
    try validateBounds(track)
    guard source.pathExtension.lowercased() != "flac" else {
        throw Failure(message: "FLAC stream copy cannot preserve trim timestamps.")
    }
    let process = Process()
    process.executableURL = try executable("ffmpeg")
    // A container header alone makes the output nonempty even if a stale
    // library start time falls beyond the last audio packet.
    var args = ["-hide_banner", "-nostdin", "-v", "warning", "-n", "-xerror", "-abort_on", "empty_output_stream",
                "-ss", String(track.startTime), "-i", "/dev/fd/0"]
    if let end = track.trimEnd { args += ["-t", String(end - track.startTime)] }
    args += ["-map", "0:a:0", "-map", "0:v?", "-c", "copy", "-map_metadata", "0", "-map_chapters", "-1"]
    if source.pathExtension.lowercased() == "mp3" { args += ["-f", "mp3"] }
    args.append(destination.path)
    process.arguments = args
    let handle = try newExportLog(at: log)
    defer { try? handle.close() }
    process.standardInput = input.handle
    process.standardOutput = FileHandle.nullDevice
    process.standardError = handle
    try process.run()
    while process.isRunning {
        if shouldCancel() {
            process.terminate()
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            throw Failure(message: "Copy cancelled.")
        }
        Thread.sleep(forTimeInterval: 0.05)
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0,
          let size = (try? fm.attributesOfItem(atPath: destination.path)[.size]) as? NSNumber,
          size.int64Value > 0 else {
        throw Failure(message: "Stream-copy trim failed. Log \(log.path)")
    }
}
func copyPlans(_ plans: [Plan], to output: URL, playlist: PlaylistOutput? = nil,
               artwork: ((Track, URL) -> Data?)? = nil, shouldCancel: () -> Bool = { cancellation.requested }) throws -> (Int, Int, Int) {
    // 未マウントのボリューム名のフォルダを勝手に作らない。
    try checkOutputVolume(output)
    try fm.createDirectory(at: output, withIntermediateDirectories: true)
    let run = UUID().uuidString
    let work = output.appendingPathComponent(".boombox-export-" + run, isDirectory: true)
    guard mkdir(work.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { _ = rmdir(work.path) }
    let log = output.appendingPathComponent("export-log-\(run).tsv")
    let logHandle = try newExportLog(at: log)
    defer { try? logHandle.close() }
    report("INFO Destination \(output.path)")
    report("INFO Log \(log.path)")
    let snapshot: [[String: Any]] = plans.map {
        ["playlist_id": playlist?.id ?? "", "number": $0.number, "title": $0.track.title, "disc_number": $0.track.originalDisc, "track_number": $0.track.originalTrack, "persistent_id": $0.track.id,
         "drm_protected": $0.protection.isProtected, "source": $0.source?.path ?? "",
         "filename": $0.filename, "skip_reason": $0.reason, "start_seconds": $0.track.startTime, "stop_seconds": $0.track.stopTime, "stream_copy_trim": $0.track.needsTrim]
    }
    let order = output.appendingPathComponent("playlist-order-\(run).json")
    let stagedOrder = work.appendingPathComponent("playlist-order.json")
    defer { try? fm.removeItem(at: stagedOrder) }
    try JSONSerialization.data(withJSONObject: snapshot, options: [.prettyPrinted, .sortedKeys])
        .write(to: stagedOrder, options: .withoutOverwriting)
    guard renamex_np(stagedOrder.path, order.path, UInt32(RENAME_EXCL)) == 0 else {
        throw Failure(message: "Cannot save order to \(order.path). \(String(cString: strerror(errno)))")
    }
    report("INFO Track order \(order.path)")
    let stream = Events.active
    stream?.effects.append(["kind":"log","path":log.path])
    stream?.effects.append(["kind":"order","path":order.path])
    let total = plans.filter { $0.source != nil }.count
    stream?.progress("export",0,total,"tracks")
    var copied = 0, skipped = 0, errors = 0
    var results = TrackResults(pending: plans.count)
    defer { if stream == nil { report(results.summary) } }
    try writeLogRow(["number", "status", "title", "filename", "reason", "persistent_id", "disc_number", "track_number", "start_seconds", "stop_seconds"], to: logHandle)
    for plan in plans {
        let n = Int(plan.number)!
        stream?.current = n
        defer { stream?.current = nil }
        var status = "SKIP", reason = plan.reason
        if let source = plan.source {
            let destination = output.appendingPathComponent(plan.filename, isDirectory: false)
            // SDカードにコピーするツールが中断時の作業ファイルをMP3と認識しない名前にする。
            let stagingName = destination.pathExtension.lowercased() == "mp3" ? plan.number + ".partial" : plan.filename
            let staged = work.appendingPathComponent(stagingName, isDirectory: false)
            defer { try? fm.removeItem(at: staged) }
            do {
                // lstat also detects a dangling symlink at the final name.
                var entry = stat()
                if lstat(destination.path, &entry) == 0 {
                    throw Failure(message: "Destination already exists")
                }
                guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                if shouldCancel() { throw Failure(message: "Copy cancelled.") }
                try validateBounds(plan.track)
                var originalItems: Data?
                let input = plan.track.needsTrim ? try TrimInput(source, shouldCancel: shouldCancel) : nil
                if let input {
                    originalItems = try playlist?.compilation.checkLayout(source, preserveItems:true, input:input.handle)
                    try trimCopy(plan.track, input: input, destination: staged,
                                 log: output.appendingPathComponent("export-\(run)-\(plan.number)-trim.log"), shouldCancel: shouldCancel)
                    try input.check(shouldCancel)
                    reason = plan.track.trimDescription
                } else { try fm.copyItem(at: source, to: staged) }
                entry = try Cover.update(staged, ext:destination.pathExtension, id:plan.track.id, load:{
                    if let artwork { return artwork(plan.track, staged) }
                    return Cover.library(plan.track.mediaItem,id:plan.track.id)
                }, log:report, warning:{ stream?.coverWarning($0) })
                if let playlist {
                    entry = try playlist.compilation.apply(staged,ext:destination.pathExtension,ordinal:Int(plan.number)!,expected:entry,originalItems:originalItems)
                }
                if source.pathExtension.lowercased() == "mp4" {
                    guard try readAssetProtection(staged) == .unflagged, try isSurroundALAC(staged) else {
                        throw Failure(message: "Cannot verify unprotected 5.1 ALAC output.")
                    }
                }
                if shouldCancel() { throw Failure(message: "Copy cancelled.") }
                // A second export or recorder may have published this name while we copied.
                func publishAudio() throws {
                    if shouldCancel() { throw Failure(message: "Copy cancelled.") }
                    try input?.check(shouldCancel)
                    var current = stat()
                    guard lstat(staged.path, &current) == 0, current.st_mode & S_IFMT == S_IFREG,
                          current.st_dev == entry.st_dev, current.st_ino == entry.st_ino, current.st_nlink == 1,
                          current.st_size == entry.st_size, current.st_mtimespec.tv_sec == entry.st_mtimespec.tv_sec,
                          current.st_mtimespec.tv_nsec == entry.st_mtimespec.tv_nsec else {
                        throw Failure(message: "Staged audio changed before saving.")
                    }
                    guard renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                        if errno == EEXIST { throw Failure(message: "Destination already exists") }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                }
                let expected = stream == nil ? nil : try Events.hash(staged.path)
                if let playlist {
                    try playlist.publishCopy(plan.number, filename: plan.filename, staged: staged,
                                             inode: entry.st_ino, publishAudio: publishAudio)
                } else {
                    try publishAudio()
                }
                if let stream {
                    let digest = try? Events.hash(destination.path)
                    stream.saved(n,destination.path,source:source.path,verified:digest != nil && digest == expected,occurrence:stream.occurrence(n),digest:digest)
                    guard digest != nil && digest == expected else { throw Failure(message:"Cannot verify saved audio.") }
                }
                copied += 1
                stream?.progress("export",copied,total,"tracks")
                status = "COPY"
            } catch {
                errors += 1
                status = shouldCancel() ? "ABORT" : "ERROR"
                reason = error.localizedDescription
            }
        } else if shouldCancel() {
            status = "ABORT"; reason = "Copy cancelled."
        } else { skipped += 1 }
        if let stream {
            if status == "ERROR" { stream.issue("export.failed",reason,n) }
            stream.item(n,status == "COPY" ? "saved" : status == "SKIP" ? "skipped" : status == "ABORT" ? "cancelled":"failed",
                        status == "ERROR" ? "export.failed":plan.reasonCode,["occurrence":stream.occurrence(n)])
        }
        let display: String
        results.pending -= 1
        switch status {
        case "COPY": display = "SAVED"; results.saved += 1
        case "ERROR": display = "FAILED"; results.failed += 1
        case "ABORT": display = "INTERRUPTED"; results.interrupted += 1
        default:
            if plan.reasonCode == "output.exists" { display = "VERIFIED"; results.verified += 1 }
            else { display = "EXCLUDED"; results.excluded += 1 }
        }
        if status != "COPY" { playlist?.omit(plan.number, reason: display + " " + reason) }
        try writeLogRow([plan.number, status, plan.track.title, plan.filename,
                         reason, plan.track.id, String(plan.track.originalDisc), String(plan.track.originalTrack),
                         String(plan.track.startTime), String(plan.track.stopTime)], to: logHandle)
        if !UIMessage.quiet || status == "ERROR" || status == "ABORT" {
            report(trackMessage(plan.number, display, plan.track.title, reason)); fflush(stdout)
        }
        if status == "ABORT" { throw Failure(message: "Copy cancelled.") }
    }
    return (copied, skipped, errors)
}

// 実ライブラリにアクセスしない検証モード。

func testSurroundMP4(in root: URL, command: (String, [String]) throws -> Data,
                     packets: (URL) throws -> [String]) throws {
    func file(_ name: String) -> URL { root.appendingPathComponent(name + ".mp4") }
    func ffmpeg(_ args: [String], _ name: String) throws {
        _ = try command("ffmpeg", ["-v", "error"] + args + [file(name).path])
    }
    let audio = "surround", source = file(audio)
    let tones = [323, 622, 723, 70, 213, 403].map { "0.05*sin(2*PI*\($0)*t)" }.joined(separator: "|")
    try ffmpeg(["-f", "lavfi", "-i", "aevalsrc=\(tones):s=48000:d=2:c=5.1",
                "-c:a", "alac", "-f", "ipod"], audio)
    let input = ["-i", source.path]
    let image = ["-f", "lavfi", "-i", "color=c=red:s=32x32:r=1:d=1", "-map", "0:a", "-map", "1:v", "-c:a", "copy"]
    try ffmpeg(input + image + ["-c:v", "mjpeg", "-disposition:v", "attached_pic", "-f", "ipod"], "cover")
    try ffmpeg(input + image + ["-c:v", "mpeg4"], "movie")
    try ffmpeg(input + ["-map", "0:a", "-map", "0:a", "-c", "copy"], "two-audio")
    try ffmpeg(input + ["-ac", "2", "-c:a", "alac"], "stereo")
    try ffmpeg(input + ["-c:a", "aac"], "aac")
    try ffmpeg(input + ["-c:a", "copy", "-f", "matroska"], "renamed")
    try ffmpeg(input + ["-c:a", "copy", "-encryption_scheme", "cenc-aes-ctr",
                        "-encryption_key", String(repeating: "11", count: 16),
                        "-encryption_kid", String(repeating: "22", count: 16)], "encrypted")
    try Data("not media".utf8).write(to: file("damaged"))

    let names = ["aac", audio, "cover", "movie", "two-audio", "stereo", "renamed", "encrypted", "damaged"]
    let tracks = names.map { Track(title: $0, id: $0, protected: false, song: true, location: file($0)) }
    let flagged = Track(title: "protected", id: "protected", protected: true, song: true, location: source)
    let videoKind = Track(title: "video", id: "video", protected: false, song: false, location: source)
    let plans = try makePlans(tracks + [flagged, videoKind])
    let output = root.appendingPathComponent("surround-exports")
    try fm.createDirectory(at: output, withIntermediateDirectories: true)
    guard plans.filter({ $0.source != nil }).map(\.filename) == ["002 surround.m4a", "003 cover.m4a"],
          try copyPlans(plans, to: output) == (2, plans.count - 2, 0) else {
        throw Failure(message: "Multichannel ALAC MP4 detection, numbering or output failed")
    }
    for name in [audio, "cover"] {
        guard let plan = plans.first(where: { $0.track.title == name }),
              try Data(contentsOf: output.appendingPathComponent(plan.filename)) == Data(contentsOf: file(name)) else {
            throw Failure(message: "Multichannel ALAC audio, container or artwork changed")
        }
    }
    let bounded = Track(title: "bounded", id: "bounded", protected: false, song: true, location: source,
                        startTime: 0.37, stopTime: 1.37, totalTime: 2)
    let trim = try makePlans([bounded])
    guard try copyPlans(trim, to: output) == (1, 0, 0) else {
        throw Failure(message: "Failed to set multichannel ALAC range")
    }
    let original = try packets(source), part = try packets(output.appendingPathComponent("001 bounded.m4a"))
    guard !part.isEmpty, part.count < original.count, original.windowsContain(part) else {
        throw Failure(message: "Trim changed compressed ALAC packets")
    }
    // A replacement between planning and copying must not be left behind as M4A.
    let changed = try makePlans([tracks[1]])
    try fm.removeItem(at: source)
    try fm.copyItem(at: file("movie"), to: source)
    guard try copyPlans(changed, to: output) == (0, 0, 1),
          !fm.fileExists(atPath: output.appendingPathComponent(changed[0].filename).path) else {
        throw Failure(message: "Saved MP4 replaced with video after planning")
    }
}
func selfTest() throws {
    guard trackMessage("002", "ERROR", "曲\n名", "理由\t詳細") == "002 ERROR 曲 名 (理由 詳細)",
          trackMessage("005", "ABORT", "曲", "中断") == "005 ABORT 曲 (中断)" else {
        throw Failure(message: "Invalid track message")
    }

    let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true).appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let source = root.appendingPathComponent("日本語 source.m4a")
    try Data("fixture-data".utf8).write(to: source)
    let protectedSource = root.appendingPathComponent("protected.m4p")
    try Data("protected-fixture".utf8).write(to: protectedSource)
    let tracks = [
        Track(title: "Z 曲", id: "1", protected: false, song: true, location: source),
        Track(title: "DRM 曲", id: "2", protected: true, song: true, location: source),
        Track(title: "A/曲:名前", id: "3", protected: false, song: true, location: source),
        Track(title: "クラウド", id: "4", protected: false, song: true, location: nil),
        Track(title: "同じ曲", id: "5", protected: false, song: true, location: source),
        Track(title: "同じ曲", id: "6", protected: false, song: true, location: source),
        Track(title: "拡張子保護", id: "7", protected: false, song: true, location: protectedSource)
    ]
    let plans = try makePlans(tracks)
    let output = root.appendingPathComponent("output")
    try fm.createDirectory(at: output, withIntermediateDirectories: true)
    let sentinel = Data("keep this file".utf8)
    let userFiles = ["export-log.tsv", "playlist-order.json", "008 Recorded.m4a"].map { output.appendingPathComponent($0) }
    for file in userFiles { try sentinel.write(to: file) }
    let counts = try copyPlans(plans, to: output)
    guard counts == (4, 3, 0),
          plans.map({ $0.number }) == ["001", "002", "003", "004", "005", "006", "007"],
          plans[2].filename == "003 A_曲_名前.m4a",
          !fm.fileExists(atPath: output.appendingPathComponent("002 DRM 曲.m4a").path),
          try userFiles.allSatisfy({ try Data(contentsOf: $0) == sentinel }),
          fm.fileExists(atPath: output.appendingPathComponent("006 同じ曲.m4a").path),
          try Data(contentsOf: output.appendingPathComponent("001 Z 曲.m4a")) == Data(contentsOf: source),
          safeTitle(String(repeating: "日", count: 200)).utf8.count <= 180 else {
        throw Failure(message: "Export self-test failed")
    }
    // A false library flag does not establish the protection of an HLS package.
    let packageResults: [String: MediaProtection] = ["protected.movpkg": .protected,
                                                     "clear.movpkg": .unflagged,
                                                     "unknown.movpkg": .unknown]
    for name in packageResults.keys {
        try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: false)
    }
    var probes: [String: Int] = [:]
    let resolver = MediaProtectionResolver { url in
        probes[url.lastPathComponent, default: 0] += 1
        guard let result = packageResults[url.lastPathComponent] else {
            throw Failure(message: "Unrelated protection probe")
        }
        return result
    }
    func packageTrack(_ name: String, flagged: Bool = false) -> Track {
        Track(title: name, id: name, protected: flagged, song: true, location: root.appendingPathComponent(name))
    }
    let packages = try makePlans([packageTrack("protected.movpkg"), packageTrack("clear.movpkg"),
                                  packageTrack("unknown.movpkg"), packageTrack("protected.movpkg"),
                                  packageTrack("flagged.movpkg", flagged: true), tracks[6], tracks[0]], resolver: resolver)
    guard packages.map({ $0.number }) == ["001", "002", "003", "004", "005", "006", "007"],
          packages.prefix(6).allSatisfy({ $0.source == nil }),
          packages.prefix(6).map({ $0.reasonCode }) == ["audio.protected", "audio.unsupported", "audio.unknown_protection",
                                                         "audio.protected", "audio.protected", "audio.protected_extension"],
          packages[6].source == source.resolvingSymlinksInPath(),
          probes == ["protected.movpkg": 1, "clear.movpkg": 1, "unknown.movpkg": 1] else {
        throw Failure(message: "Incorrect package protection, numbering or copy")
    }
    // The second fixture exists but has no valid HLS content to inspect.
    let unreadablePackages = try makePlans([packageTrack("missing.movpkg"), packageTrack("unknown.movpkg")])
    guard unreadablePackages.allSatisfy({ $0.source == nil && $0.reasonCode == "audio.unknown_protection" }) else {
        throw Failure(message: "Indeterminate package protection not distinguished")
    }
    let wide = try makePlans(Array(repeating: tracks[1], count: 1001))
    guard wide.first?.number == "0001", wide.last?.number == "1001" else {
        throw Failure(message: "Incorrect numbering above 999")
    }
    let collision = try copyPlans([plans[0]], to: output)
    let contents = try fm.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
    let logs = try contents.filter { $0.lastPathComponent.hasPrefix("export-log-") && $0.pathExtension == "tsv" }.map { url in
        let run = url.deletingPathExtension().lastPathComponent.dropFirst("export-log-".count)
        let order = output.appendingPathComponent("playlist-order-\(run).json")
        guard UUID(uuidString: String(run)) != nil,
              let snapshot = try JSONSerialization.jsonObject(with: Data(contentsOf: order)) as? [[String: Any]],
              snapshot.first?["number"] as? String == "001" else {
            throw Failure(message: "Order log mismatch")
        }
        return try String(contentsOf: url, encoding: .utf8)
    }
    guard collision == (0, 0, 1),
          logs.count == 2, logs.contains(where: { $0.contains("001\tCOPY\t") }),
          logs.contains(where: { $0.contains("001\tERROR\t") }),
          try Data(contentsOf: output.appendingPathComponent("001 Z 曲.m4a")) == Data(contentsOf: source) else {
        throw Failure(message: "Existing file protection failed")
    }
    let conflict = root.appendingPathComponent("conflicts")
    try fm.createDirectory(at: conflict, withIntermediateDirectories: true)
    let raced = conflict.appendingPathComponent(plans[0].filename)
    let symlink = conflict.appendingPathComponent(plans[2].filename)
    let absent = root.appendingPathComponent("absent")
    try fm.createSymbolicLink(at: symlink, withDestinationURL: absent)
    let directory = conflict.appendingPathComponent(plans[4].filename)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    let marker = directory.appendingPathComponent("preserve")
    try sentinel.write(to: marker)
    for occupied in [userFiles[0], symlink, directory] {
        do {
            let handle = try newExportLog(at: occupied)
            try handle.close()
        } catch {
            continue
        }
        throw Failure(message: "Opened an existing item as a log")
    }
    var polls = 0, inserted = false
    let conflicts = try copyPlans([plans[0], plans[2], plans[4]], to: conflict, shouldCancel: {
        polls += 1
        if polls == 2 {
            // Another publisher obtains this name after the copy and just before publication.
            inserted = (try? sentinel.write(to: raced, options: .withoutOverwriting)) != nil
        }
        return false
    })
    guard inserted, conflicts == (0, 0, 3), try Data(contentsOf: raced) == sentinel,
          try Data(contentsOf: marker) == sentinel,
          try fm.destinationOfSymbolicLink(atPath: symlink.path) == absent.path,
          !fm.fileExists(atPath: absent.path) else {
        throw Failure(message: "Failed to protect a conflicting file, link or directory")
    }
    try fm.removeItem(at: source)
    let missingOutput = root.appendingPathComponent("missing-output")
    try fm.createDirectory(at: missingOutput, withIntermediateDirectories: true)
    let missing = try copyPlans([plans[0]], to: missingOutput)
    guard missing == (0, 0, 1),
          !fm.fileExists(atPath: missingOutput.appendingPathComponent(plans[0].filename).path) else {
        throw Failure(message: "Copy failure handling failed")
    }
    let abortedOutput = root.appendingPathComponent("aborted")
    try fm.createDirectory(at: abortedOutput, withIntermediateDirectories: true)
    var aborted = false
    do { _ = try copyPlans([plans[0]], to: abortedOutput, shouldCancel: { true }) }
    catch { aborted = true }
    let entries = try fm.contentsOfDirectory(at: abortedOutput, includingPropertiesForKeys: nil)
    guard aborted, entries.count == 2,
          let log = entries.first(where: { $0.lastPathComponent.hasPrefix("export-log-") }),
          entries.contains(where: { $0.lastPathComponent.hasPrefix("playlist-order-") }),
          try String(contentsOf: log, encoding: .utf8).contains("\tABORT\t") else {
        throw Failure(message: "Interruption display, log or staging check failed")
    }
    print("PASS copy failure, existing files and ABORT log")
    print("PASS order, gaps, repeats, Unicode, long names and copied bytes")
}
func testTrimCopy() throws {
    let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("trim-test-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func command(_ name: String, _ args: [String]) throws -> Data {
        let p = Process(); p.executableURL = try executable(name)
        p.arguments = name == "ffmpeg" ? ["-nostdin", "-n"] + args : args
        p.standardInput = FileHandle.nullDevice
        // A regular file avoids waiting indefinitely for pipe EOF or filling a pipe.
        let capture = root.appendingPathComponent("capture-" + UUID().uuidString)
        guard fm.createFile(atPath: capture.path, contents: nil) else { throw Failure(message: "Cannot create fixture output") }
        defer { try? fm.removeItem(at: capture) }
        let handle = try FileHandle(forWritingTo: capture)
        defer { try? handle.close() }
        p.standardOutput = handle; p.standardError = FileHandle.standardError
        try p.run()
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        while p.isRunning {
            if cancellation.requested || ProcessInfo.processInfo.systemUptime >= deadline {
                p.terminate()
                let grace = ProcessInfo.processInfo.systemUptime + 2
                while p.isRunning && ProcessInfo.processInfo.systemUptime < grace { Thread.sleep(forTimeInterval: 0.05) }
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
                p.waitUntilExit()
                throw Failure(message: "Test command interrupted or timed out: \(name)")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure(message: "Test command failed: \(name)") }
        try handle.close()
        return try Data(contentsOf: capture)
    }
    func packets(_ url: URL) throws -> [String] {
        let data = try command("ffprobe", ["-v", "error", "-select_streams", "a:0", "-show_packets", "-show_data_hash", "sha256", "-show_entries", "packet=data_hash", "-of", "json", url.path])
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        return (json["packets"] as! [[String: Any]]).compactMap { $0["data_hash"] as? String }
    }
    for (codec, ext) in [("alac", "m4a"), ("aac", "m4a"), ("libmp3lame", "mp3"), ("flac", "flac"), ("pcm_s16le", "wav")] {
        report("INFO Trim test: \(codec)")
        let source = root.appendingPathComponent("source-\(codec).\(ext)")
        _ = try command("ffmpeg", ["-v", "error", "-f", "lavfi", "-i", "sine=frequency=997:sample_rate=44100:duration=3", "-c:a", codec, "-metadata", "title=テスト曲", source.path])
        if codec == "aac" {
            let other = root.appendingPathComponent("other.m4a")
            _ = try command("ffmpeg", ["-v","error","-f","lavfi","-i","sine=frequency=440:duration=2","-c:a","aac",other.path])
            let jpeg = try command("ffmpeg",["-v","error","-f","lavfi","-i","color=blue:s=80x64","-frames:v","1","-c:v","mjpeg","-f","image2pipe","-"])
            let png = try command("ffmpeg",["-v","error","-f","lavfi","-i","color=red:s=80x64","-frames:v","1","-c:v","png","-f","image2pipe","-"])
            func tags(_ url:URL) throws -> [String:String] {
                let bytes = try command("ffprobe",["-v","error","-show_entries","format_tags","-of","json",url.path])
                let output = try JSONDecoder().decode([String:[String:[String:String]]].self,from:bytes)
                return (output["format"]?["tags"] ?? [:]).filter { !["album","album_artist","disc","track","compilation"].contains($0.key) }
            }
            for trim in [false,true] {
                let folder = root.appendingPathComponent(trim ? "range" : "whole")
                let tracks = ["JPEG","Swap","PNG","SwapMissing"].enumerated().map { i, title in
                    Track(title:title,id:String(i+1),protected:false,song:true,location:source,
                          startTime:trim ? 0.537 : 0,stopTime:trim ? 1.537 : 0,totalTime:3)
                }
                let plans = try makePlans(tracks)
                let list = try PlaylistOutput(id:"AB",name:"Fixture",tracks:tracks,output:folder)
                var callbacks = 0
                var originals = [String:Data]()
                try withPlaylist(list) {
                    let result = try copyPlans(plans,to:folder,playlist:list,artwork:{ track,stage in
                        callbacks += 1
                        if track.title.hasPrefix("Swap") {
                            let replacement = folder.appendingPathComponent(UUID().uuidString)
                            do { try fm.copyItem(at:other,to:replacement) } catch { return nil }
                            guard rename(replacement.path,stage.path) == 0 else { return nil }
                            return track.title == "Swap" ? jpeg : nil
                        }
                        originals[track.id] = try? Data(contentsOf:stage)
                        return track.title == "JPEG" ? jpeg : png
                    })
                    guard callbacks == 4, result == (2,0,2) else { throw Failure(message:"Input change during artwork lookup missed") }
                }
                let names = plans.map { $0.filename }
                let state = try JSONSerialization.jsonObject(with:Data(contentsOf:folder.appendingPathComponent(".playlist-AB.json"))) as? [String:Any]
                guard !fm.fileExists(atPath:folder.appendingPathComponent("playlist-AB.m3u8").path),
                      let entries = state?["completed"] as? [String:Any], Set(entries.keys) == ["001","003"],
                      !fm.fileExists(atPath:folder.appendingPathComponent(names[1]).path),
                      !fm.fileExists(atPath:folder.appendingPathComponent(names[3]).path) else {
                    throw Failure(message:"Completion or reference left after source replacement")
                }
                for i in [0,2] {
                    let before = folder.appendingPathComponent("before-\(i).m4a")
                    guard let bytes = originals[tracks[i].id] else { throw Failure(message:"Missing audio before artwork update") }
                    try bytes.write(to:before,options:.withoutOverwriting)
                    let after = folder.appendingPathComponent(names[i])
                    let art = try command("ffmpeg",["-v","error","-i",after.path,"-map","0:v","-c","copy","-f","image2pipe","-"])
                    guard try packets(before) == packets(after), try tags(before) == tags(after),
                          try art == (i == 0 ? jpeg : Cover.jpeg(png).bytes) else { throw Failure(message:"Audio, tags or artwork mismatch after cover update") }
                }
            }
            print("PASS full and trimmed AAC, JPEG, PNG, staged replacement and compilation")
        }
        let out = root.appendingPathComponent(codec)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let track = Track(title: "Test", id: "1", protected: false, song: true, location: source,
                          startTime: 0.537, stopTime: 1.537, totalTime: 3)
        let plans = try makePlans([track])
        if codec == "flac" {
            guard try copyPlans(plans, to: out) == (0, 0, 1),
                  !fm.fileExists(atPath: out.appendingPathComponent(plans[0].filename).path) else {
                throw Failure(message: "Invalid FLAC trim was saved")
            }
            continue
        }
        let trimDeadline = ProcessInfo.processInfo.systemUptime + 30
        guard try copyPlans(plans, to: out, shouldCancel: {
            cancellation.requested || ProcessInfo.processInfo.systemUptime >= trimDeadline
        }) == (1, 0, 0) else { throw Failure(message: "Trim failed: \(codec)") }
        let files = try fm.contentsOfDirectory(atPath: out.path)
        guard let log = files.first(where: { $0.hasPrefix("export-log-") && $0.hasSuffix(".tsv") }) else {
            throw Failure(message: "No export log beside audio")
        }
        let run = log.dropFirst("export-log-".count).dropLast(".tsv".count)
        guard Set(files) == Set([log, "playlist-order-\(run).json", "export-\(run)-001-trim.log", plans[0].filename]) else {
            throw Failure(message: "Invalid audio, order or diagnostic log location")
        }
        let result = out.appendingPathComponent(plans[0].filename)
        let data = try command("ffprobe", ["-v", "error", "-show_entries", "stream=codec_name:format=duration:format_tags=title", "-of", "json", result.path])
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let format = json["format"] as! [String: Any]
        let duration = Double(format["duration"] as! String)!
        guard abs(duration - 1) < 0.2, (format["tags"] as? [String: Any])?["title"] as? String == "テスト曲" else { throw Failure(message: "Wrong duration or tags: \(codec)") }
        // 圧縮パケット自体の同一性を確認。PCMは出力のパケット分割が変わるため除外。
        if codec != "pcm_s16le" {
            let original = try packets(source), trimmed = try packets(result)
            guard !trimmed.isEmpty, trimmed.count < original.count,
                  original.windowsContain(trimmed) else { throw Failure(message: "Compressed packets changed: \(codec)") }
        }
    }
    try testSurroundMP4(in: root, command: command, packets: packets)
    var bad = Track(title: "invalid", id: "1", protected: false, song: true, location: nil, startTime: 2, stopTime: 1, totalTime: 3)
    do { try validateBounds(bad); throw Failure(message: "Invalid range accepted") }
    catch let error as Failure { guard error.message != "Invalid range accepted" else { throw error } }
    bad.startTime = 0; bad.stopTime = 3
    guard !bad.needsTrim else { throw Failure(message: "Unnecessary trim at full length") }
    print("PASS trim bounds, packet integrity and invalid range rejection")
}
extension Array where Element: Equatable {
    func windowsContain(_ other: [Element]) -> Bool {
        guard !other.isEmpty, other.count <= count else { return false }
        return (0...(count - other.count)).contains { Array(self[$0..<($0 + other.count)]) == other }
    }
}

func run() throws {
    var args = Array(CommandLine.arguments.dropFirst())
    if args.first == "--events" {
        args.removeFirst()
        Events.start("export",args.contains("--dry-run") ? "plan":"export")
        guard !args.contains(where: { ["--list","--self-test","--self-test-flat-output"].contains($0) }) else {
            throw Failure(message:"Specify a selection.",exitCode:2)
        }
    }
    guard !args.contains("-h") else {
        throw Failure(message: "Put -h first. Use ./-h for an output folder named -h.", exitCode: 2)
    }
    if args == ["--self-test"] { try selfTest(); try testTrimCopy(); try testCollectionSelection(); return }
    var kind: CollectionKind?
    var grouped = false
    var dryRun = false, requestedID: String?, explicitOutput: String?
    let catalog = try takeFixtureDirectory(&args)
    var fixture: URL?
    if args.first == "--self-test-flat-output" {
        args.removeFirst()
        guard !args.isEmpty else { throw Failure(message: "Specify a synthetic audio folder.", exitCode: 2) }
        fixture = URL(fileURLWithPath: args.removeFirst())
    }
    while let option = args.first, option.hasPrefix("--") {
        args.removeFirst()
        switch option {
        case "--collection-folder" where !grouped: grouped = true
        case "--dry-run" where !dryRun: dryRun = true
        case "--output":
            guard explicitOutput == nil, let path = args.first, !path.hasPrefix("--") else {
                throw Failure(message: "Specify one destination.", exitCode: 2)
            }
            explicitOutput = args.removeFirst()
        case "--album","--playlist","--album-id","--playlist-id":
            try parseCollectionSelector(option, &args, kind: &kind, id: &requestedID)
        default: throw Failure(message: "Unknown option \(option)", exitCode: 2)
        }
    }
    let name = try collectionName(args, id: requestedID)
    let outputPath = explicitOutput ?? FileManager.default.currentDirectoryPath
    guard !outputPath.isEmpty else { throw Failure(message: "Empty destination.", exitCode: 2) }
    let output = URL(fileURLWithPath: (outputPath as NSString).expandingTildeInPath,
                     isDirectory: true).standardizedFileURL
    if let fixture {
        let tracks = [("First", false), ("Second", true), ("Third", false)].enumerated().map { index, entry in
            Track(title: entry.0, id: String(index + 1), protected: entry.1, song: true,
                  location: fixture.appendingPathComponent("\(entry.0).m4a"))
        }
        try exportTracks(tracks, collection: "Playlist: Fixture", playlistID: "Fixture", playlistName:"Fixture", to: output, dryRun: dryRun)
        return
    }
    Events.active?.progress("library")
    let collections = try loadCollections(fixture: catalog)
    let choice = try chooseCollection(collections, kind: kind, id: requestedID, name: name, interactive: Events.active == nil && isatty(STDIN_FILENO) != 0)
    let (selected, tracks) = try choice.resolved(in: collections)
    try Events.active?.selection(selected,tracks)
    let destination = grouped ? try collectionFolder(parent: output, selected: selected, candidates: collections, create: !dryRun) : output
    try exportTracks(tracks, collection: "\(selected.kind.label): \(selected.name)", playlistID: selected.kind == .playlist ? selected.id : nil, playlistName:selected.name, to: destination, dryRun: dryRun)
}
func exportTracks(_ tracks: [Track], collection: String, playlistID: String?, playlistName:String, to output: URL, dryRun: Bool) throws {
    let proposed = try makePlans(tracks)
    for plan in proposed where plan.source != nil { try validateBounds(plan.track) }
    report("INFO \(collection) / tracks \(proposed.count)")
    let playlist = try playlistID.map { try PlaylistOutput(id: $0, name: playlistName, tracks: tracks, output: output) }
    var validate: PlaylistOutput.Validation?
    var verified = [String: PlaylistOutput.Entry]()
    if let playlist {
        let destinations = Set(proposed.filter { $0.source != nil }.map(\.filename))
        validate = { saved, completed in
            try playlist.checkUnclaimedAudio(completed, firstExportDestinations: saved == nil ? destinations : nil)
            verified = completed
        }
    }
    func checkedPlans() throws -> [Plan] {
        // A partial export can continue with the missing copies. An entirely
        // repeated export retains the existing per-file collision behaviour.
        let continuing = !verified.isEmpty && proposed.contains { $0.source != nil && verified[$0.number] == nil }
        var plans = proposed
        for (index, plan) in proposed.enumerated() {
            try cancellation.check()
            if continuing, plan.source != nil, verified[plan.number]?.filename == plan.filename {
                plans[index] = Plan(number: plan.number, track: plan.track, source: nil,
                                    filename: plan.filename, reason: "verified", protection: plan.protection,
                                    recordingProtection: plan.recordingProtection, reasonCode: "output.exists")
            }
            let p = plans[index]
            Events.active?.trackPlan(index+1,p.track.id,p.track.title,p.source == nil ? "skip":"export",p.reasonCode)
            if UIMessage.verbose && Events.active == nil {
                report("INFO [\(p.number)] ID \(clean(p.track.id)) / \(p.reasonCode) / \(clean(p.filename))")
            }
        }
        return plans
    }
    Events.active?.progress("inspect",proposed.count,proposed.count,"tracks")
    if dryRun {
        try playlist?.preview(validate: validate)
        let plans = try checkedPlans()
        report("INFO Preview only. Numbers refer to positions in the entire selection.")
        var results = TrackResults()
        for plan in plans {
            if let e = Events.active {
                try cancellation.check()
                let n = Int(plan.number)!
                e.item(n,plan.source == nil ? "skipped":"planned",plan.reasonCode,["occurrence":e.occurrence(n),"filename":plan.filename])
                continue
            }
            let status: String
            if plan.source != nil { status = "PENDING"; results.pending += 1 }
            else if plan.reasonCode == "output.exists" { status = "VERIFIED"; results.verified += 1 }
            else { status = "EXCLUDED"; results.excluded += 1 }
            print("\(plan.number) \(status) \(clean(plan.track.title))" +
                  (plan.reason.isEmpty ? (plan.track.trimDescription.isEmpty ? "" : " (\(plan.track.trimDescription))") : " (\(plan.reason))"))
        }
        if Events.active == nil { report(results.summary) }
        return
    }
    try withPlaylist(playlist, validate: validate) {
        let counts = try copyPlans(checkedPlans(), to: output, playlist: playlist)
        if counts.2 > 0 { throw Failure(message: "See the log above for copy errors.") }
    }
}
do { try run(); try Events.active?.complete() }
catch {
    if let e = Events.active {
        let rc = cancellation.signalNumber.map { 128 + $0 } ?? (error as? Failure)?.exitCode ?? 1
        e.fail(error,rc); exit(rc)
    }
    FileHandle.standardError.write(Data(("\(cancellation.requested ? "ABORT" : "ERROR") (\(clean(error.localizedDescription)))\n").utf8))
    exit(cancellation.requested ? 130 : ((error as? Failure)?.exitCode ?? 1))
}
