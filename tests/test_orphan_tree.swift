import CryptoKit

// The public scan has no fault-injection options. Simulate a replaced volume
// without mounting or writing to one by using the identity of macOS devfs.
extension OrphanTree {
    fileprivate func withForeignVolume() throws -> OrphanTree {
        let fd = try openDirectory("/dev")
        defer { close(fd) }
        let other = try MountIdentity(fd, "/dev")
        precondition(other != volume)
        return OrphanTree(root: root, entries: entries, children: children, ancestors: ancestors, volume: other, layout: layout)
    }
}

@main
enum OrphanTreeTest {
    static func reject(_ why: String, _ action: () throws -> Void) {
        do { try action() } catch { return }
        fatalError("unexpected success: \(why)")
    }

    static func main() throws {
        let fm = FileManager.default
        let base = CommandLine.arguments[1]
        let media = base + "/Library/Media.localized"
        let root = media + "/Music"
        func folder(_ path: String) throws {
            try fm.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        func file(_ path: String, _ bytes: [UInt8] = [1]) throws {
            try Data(bytes).write(to: URL(fileURLWithPath: path))
        }
        func audio(_ path: String) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i",
                                 "anullsrc=r=44100:cl=mono", "-t", "0.2", path]
            try process.run()
            process.waitUntilExit()
            precondition(process.terminationStatus == 0)
        }
        let album = root + "/a"
        let sub = album + "/b"
        let attachments = album + "/Other"
        let first = sub + "/白 色\n#a%.m4a"
        let second = sub + "/second.MP3"
        let memo = attachments + "/note.txt"
        let empty = root + "/empty"
        let unicode = root + "/café.aiff"
        let linked = root + "/linked.wav"
        let safeNamed = root + "/Artist/Downloads"
        let queue = media + "/Automatically Add to Music.localized"
        let bundle = root + "/library.musiclibrary"
        let package = root + "/pkg.movpkg"
        for path in [sub, attachments, empty, safeNamed, queue, bundle, package, media + "/Apple Music",
                     media + "/Downloads", media + "/File Imports", media + "/YouTube Imports"] {
            try folder(path)
        }
        let adts = root + "/sample.aac"
        let includeADTS = !CommandLine.arguments.contains("--without-adts")
        for path in [first, second, unicode, linked] + (includeADTS ? [adts] : []) {
            try audio(path)
        }
        for path in [queue + "/pending.aac", bundle + "/db",
                     package + "/part.m4a", media + "/File Imports/import.m4a"] {
            try file(path)
        }
        try file(memo, Array("かきく".utf8))
        try file(attachments + "/cover.jpg", [255, 216, 255, 217])
        try file(attachments + "/score.pdf", Array("%PDF-1.7".utf8))
        try file(attachments + "/.DS_Store")
        try fm.linkItem(atPath: linked, toPath: base + "/other.wav")
        try fm.createSymbolicLink(atPath: root + "/alias", withDestinationPath: base)
        try fm.createSymbolicLink(atPath: base + "/alias.aiff", withDestinationPath: unicode)
        let quarantine = root + "/unverified"
        try folder(quarantine)
        precondition(mkfifo(quarantine + "/pipe", 0o600) == 0)
        for name in ["cover.png", "movie.mp4", "a.flac", "info.txt", "database", ".hidden.m4a", "empty.m4a",
                     "bad.mp3", "bad.m4a", "bad.wav", "bad.aac"] {
            try file(quarantine + "/" + name, name == "empty.m4a" ? [] : [0, 1, 2])
        }
        try fm.copyItem(atPath: linked, toPath: quarantine + "/mismatch.mp3")
        let hidden = root + "/hidden"
        let custom = root + "/custom"
        for path in [hidden, custom] {
            try folder(path + "/child")
            try fm.copyItem(atPath: second, toPath: path + "/child/song.mp3")
        }
        precondition(chflags(hidden, UInt32(UF_HIDDEN)) == 0)
        var info = [UInt8](repeating: 0, count: 32)
        info[8] = 0x20
        precondition(setxattr(custom, "com.apple.FinderInfo", &info, 32, 0, 0) == 0)
        for path in [hidden, custom] {
            reject("protected as root") { _ = try OrphanTree.scan(path, mediaRoot: media) }
            reject("protected ancestor") { _ = try OrphanTree.scan(path + "/child", mediaRoot: media) }
        }
        let tree = try OrphanTree.scan(media, mediaRoot: media)
        let files = tree.entries
        precondition(files[root]?.reason != nil && files[media + "/Apple Music"]?.reason != nil)
        precondition(files[safeNamed]?.kind == .folder && files[safeNamed]?.reason == nil)
        precondition(files[sub]?.kind == .folder && files[first]?.kind == .audio && files[second]?.kind == .audio)
        precondition(files[unicode]?.kind == .audio, "Unicode AIFF was not recognized")
        if includeADTS {
            // Diagnose the same synthetic file with an independent system API.
            // This is never a substitute for the scanner's descriptor-based check.
            let url = URL(fileURLWithPath: adts)
            let digest = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
            var audioFile: AudioFileID?
            let status = AudioFileOpenURL(url as CFURL, .readPermission, 0, &audioFile)
            if let audioFile { AudioFileClose(audioFile) }
            let observed = files[adts]
            // A missing system decoder can affect raw ADTS independently of M4A.
            // Log availability for diagnosis only. Never override the scan result.
            var codec = kAudioFormatMPEG4AAC, decoderBytes: UInt32 = 0
            let decoderStatus = AudioFormatGetPropertyInfo(kAudioFormatProperty_Decoders,
                UInt32(MemoryLayout.size(ofValue: codec)), &codec, &decoderBytes)
            let details = "ADTS sample.aac sha256=\(digest) AudioFileOpenURL=\(status) scan=\(observed?.kind.rawValue ?? "missing") decoderQuery=\(decoderStatus) decoderBytes=\(decoderBytes)"
            guard observed?.kind == .audio else {
                let message = "ERROR \(details) reason=\(observed?.reason ?? "unknown")\n"
                FileHandle.standardError.write(Data(message.utf8))
                exit(1)
            }
            print("PASS \(details)")
        }
        precondition(files[attachments + "/cover.jpg"]?.kind == .sidecar)
        precondition(files[attachments + "/score.pdf"]?.kind == .sidecar)
        precondition(files[attachments + "/.DS_Store"]?.kind == .sidecar && files[memo]?.kind == .sidecar)
        for path in [linked, root + "/alias", queue, bundle, package, hidden, custom, media + "/Downloads",
                     media + "/File Imports", media + "/YouTube Imports"] {
            precondition(files[path]?.kind == .protected)
            precondition(!files.keys.contains { $0.hasPrefix(path + "/") })
        }
        let held = files.values.filter { $0.path.hasPrefix(quarantine + "/") }
        precondition(held.count == 13 && held.allSatisfy { $0.kind == .protected })
        let other = try OrphanTree.referenceIdentity(base + "/other.wav")
        precondition(other?.inode == files[linked]?.inode && other?.device == files[linked]?.device)
        let alias = try OrphanTree.referenceIdentity(base + "/alias.aiff")
        let decomposed = try OrphanTree.referenceIdentity(unicode.decomposedStringWithCanonicalMapping)
        precondition(alias?.inode == files[unicode]?.inode && decomposed?.inode == files[unicode]?.inode)
        let absent = try OrphanTree.referenceIdentity(root + "/missing.m4a")
        precondition(absent == nil)
        reject("invalid path") { _ = try OrphanTree.referenceIdentity(root + "/a\u{0}x") }
        reject("media root") { try tree.validate(media, moved: []) }
        reject("managed container") { try tree.validate(root, moved: []) }
        reject("unknown child") { try tree.validate(quarantine, moved: []) }
        reject("link") { _ = try OrphanTree.scan(root + "/alias", mediaRoot: media) }
        reject("override watched root") { _ = try OrphanTree.scan(queue, mediaRoot: media) }
        reject("override bundle") { _ = try OrphanTree.scan(bundle, mediaRoot: media) }
        let broad = try OrphanTree.scan(base + "/Library", mediaRoot: media)
        precondition(broad.entries[media]?.reason != nil)
        reject("broader root") { try broad.validate(media, moved: []) }
        let wrongVolume = try tree.withForeignVolume()
        reject("wrong volume") { try wrongVolume.validate(second, moved: []) }
        reject("wrong volume folder") { try wrongVolume.validate(empty, moved: []) }
        try tree.validate(empty, moved: [])
        try tree.validate(attachments, moved: [])
        try tree.validate(first, moved: [])
        reject("unselected track") { try tree.validate(album, moved: []) }
        try fm.moveItem(atPath: first, toPath: base + "/one")
        try tree.validate(second, moved: [first])
        reject("still present") { try tree.validate(album, moved: [first, second]) }
        try fm.moveItem(atPath: second, toPath: base + "/two")
        let moved: Set<String> = [first, second]
        try tree.validate(album, moved: moved)
        try file(sub + "/extra.txt", Array("new".utf8))
        reject("new file under changed folder") { try tree.validate(album, moved: moved) }
        let stable = try OrphanTree.scan(media)
        try file(memo, Array("さしす".utf8))
        reject("same size change") { try stable.validate(album, moved: []) }
        let before = try OrphanTree.scan(media)
        try fm.moveItem(atPath: memo, toPath: base + "/old")
        try file(memo, Array("さしす".utf8))
        reject("replaced memo") { try before.validate(album, moved: []) }
        try fm.moveItem(atPath: unicode, toPath: base + "/original")
        try fm.copyItem(atPath: base + "/original", toPath: unicode)
        reject("replaced audio") { try tree.validate(unicode, moved: []) }
        let sibling = sub + "/replacement.mp3"
        try fm.copyItem(atPath: base + "/two", toPath: sibling)
        let current = try OrphanTree.scan(media)
        try fm.moveItem(atPath: sub, toPath: base + "/gone")
        try fm.createSymbolicLink(atPath: sub, withDestinationPath: base + "/gone")
        reject("parent link") { try current.validate(sibling, moved: []) }
        reject("replacement link in tree") { try current.validate(album, moved: []) }
        precondition(fm.fileExists(atPath: sibling))
        let nestedSong = attachments + "/song.mp3"
        try fm.copyItem(atPath: base + "/two", toPath: nestedSong)
        let nested = try OrphanTree.scan(attachments)
        try nested.validate(nestedSong, moved: [])
        if getuid() != 0 {
            precondition(chmod(nestedSong, 0) == 0)
            let opaque = try OrphanTree.scan(attachments)
            precondition(opaque.entries[nestedSong]?.kind == .protected)
            reject("unreadable file") { try nested.validate(nestedSong, moved: []) }
            precondition(chmod(nestedSong, 0o600) == 0)
        }
        let checked = try OrphanTree.scan(attachments)
        try checked.validate(nestedSong, moved: [])
        try fm.moveItem(atPath: root, toPath: base + "/original-parent")
        try folder(root)
        try fm.moveItem(atPath: base + "/original-parent/a", toPath: album)
        reject("ancestor changed above root") { try checked.validate(nestedSong, moved: []) }
        print("PASS orphan scan, media boundaries, management levels, hard links, sidecars, nested validation and changes")
    }
}
