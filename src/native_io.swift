import Foundation
import Darwin
import CryptoKit

// Only the signal handler writes this scalar; no allocation or locks in the handler.
private var interrupted: sig_atomic_t = 0
private func stop(_ sig: Int32) { interrupted = sig }
private func fail(_ label: String, _ code: Int32 = errno) -> Int32 {
    FileHandle.standardError.write(Data(("ERROR \(label): \(String(cString: strerror(code)))\n").utf8))
    return interrupted == 0 ? 1 : 128 + interrupted
}
private func note(_ message: String) { FileHandle.standardError.write(Data((message + "\n").utf8)) }

// AAC or MP3 -> interleaved f32le (native Float on arm64). Read bytes so a
// truncated last Float cannot be mistaken for clean EOF. Never buffer a song.
private func audioPeak(gain: Double, attempt: Int) -> Int32 {
    var samples = [Float](repeating: 0, count: 16384)
    var count = 0, over = 0
    var peak: Float = 0
    while interrupted == 0 {
        let bytes = samples.withUnsafeMutableBytes { fread($0.baseAddress!, 1, $0.count, stdin) }
        if interrupted != 0 { return 128 + interrupted }
        if ferror(stdin) != 0 { return fail("Read decoded audio") }
        if bytes == 0 { break }
        guard bytes % MemoryLayout<Float>.size == 0 else {
            note("ERROR Incomplete decoded samples.")
            return 1
        }
        let n = bytes / MemoryLayout<Float>.size
        for i in 0..<n {
            let value = abs(samples[i])
            guard value.isFinite else {
                note("ERROR Non-finite decoded samples.")
                return 1
            }
            peak = max(peak, value)
            if value > 1 { over += 1 }
        }
        count += n
    }
    if interrupted != 0 { return 128 + interrupted }
    guard count > 0 else {
        note("ERROR Empty decoded audio.")
        return 1
    }
    if peak == 0 && attempt > 1 {
        note("ERROR Peak correction produced silence.")
        return 1
    }

    // Only the display uses rounded dB. Re-encoding can change the peak
    // again, so increase the margin on successive corrections.
    let margin = [0.1, 0.3, 0.5]
    var next = gain
    if over > 0 && attempt <= margin.count {
        next *= pow(10.0, -margin[attempt - 1] / 20) / Double(peak)
    }
    let db = peak == 0 ? "-inf" : String(format: "%.7f", 20 * log10(Double(peak)))
    let attenuation = String(format: "%.7f", 20 * log10(1 / gain))
    print(count, over, db, attenuation, next)
    return 0
}

// A Layer III frame may precede ffprobe's first audio packet. Its Xing/Info
// count excludes the header frame itself. Ignore unrelated bytes (ID3, cover
// art): the frame must end exactly where the demuxer found the first packet.
private struct MP3Frame {
    let length: Int
    let xing: Int

    init?(_ bytes: [UInt8], at i: Int) {
        guard i + 4 <= bytes.count, bytes[i] == 0xff, bytes[i+1] & 0xe6 == 0xe2 else { return nil }
        let version = Int(bytes[i+1] >> 3 & 3)
        let rateIndex = Int(bytes[i+2] >> 2 & 3), bitrateIndex = Int(bytes[i+2] >> 4)
        guard version != 1, rateIndex < 3, (1...14).contains(bitrateIndex) else { return nil }
        let v1 = version == 3, mono = bytes[i+3] >> 6 == 3
        let rates = v1 ? [32,40,48,56,64,80,96,112,128,160,192,224,256,320]
                       : [8,16,24,32,40,48,56,64,80,96,112,128,144,160]
        let hz = [44100,48000,32000][rateIndex] / (v1 ? 1 : (version == 2 ? 2 : 4))
        length = (v1 ? 144000 : 72000) * rates[bitrateIndex-1] / hz + Int(bytes[i+2] >> 1 & 1)
        xing = i + 4 + (v1 ? (mono ? 17 : 32) : (mono ? 9 : 17))
    }
}

private func completeMP3(_ fd: Int32, first: Int, last: Int, end: Int, count: Int) -> Bool {
    var header = [UInt8](repeating: 0, count: 4)
    guard pread(fd, &header, 4, off_t(last)) == 4,
          let tail = MP3Frame(header, at: 0), tail.length == end - last else { return false }
    // Maximum Layer III frame length including the padding byte.
    let size = min(first, 1441)
    var bytes = [UInt8](repeating: 0, count: size)
    guard size > 0 else { return true }
    guard pread(fd, &bytes, size, off_t(first - size)) == size else { return false }
    func word(_ i: Int) -> Int {
        bytes[i..<i+4].reduce(0) { $0 << 8 | Int($1) }
    }
    for i in bytes.indices where bytes[i] == 0xff {
        guard let frame = MP3Frame(bytes, at: i), i + frame.length == size else { continue }
        let p = frame.xing
        let available = end - first + frame.length
        if p + 8 <= size, word(p) == 0x58696e67 || word(p) == 0x496e666f { // Xing, Info
            let flags = word(p+4)
            var field = p + 8
            if flags & 1 != 0 {
                guard field + 4 <= size, word(field) == count else { return false }
                field += 4
            }
            if flags & 2 != 0 {
                guard field + 4 <= size, word(field) <= available else { return false }
            }
        }
        let v = i + 36
        if v + 18 <= size, word(v) == 0x56425249, word(v+4) >> 16 == 1 { // VBRI
            guard word(v+10) <= available, word(v+14) == count else { return false }
        }
    }
    return true
}

// A fragmented M4A may report no packet total and still declare an exact
// media extent. Walk top-level headers only, skipping payloads by size.
private func completeM4A(_ fd: Int32, fileSize: Int) -> Bool {
    func readWord(at offset: Int) -> UInt64? {
        var word: UInt64 = 0
        guard pread(fd, &word, 8, off_t(offset)) == 8 else { return nil }
        return UInt64(bigEndian: word)
    }

    var offset = 0, foundMedia = false
    while offset < fileSize {
        let remaining = fileSize - offset
        guard interrupted == 0, remaining >= 8, let header = readWord(at: offset) else { return false }
        let media = UInt32(truncatingIfNeeded: header) == 0x6d646174 // mdat
        var size = header >> 32
        let headerSize: UInt64 = size == 1 ? 16 : 8
        if size == 1 {
            guard remaining >= 16, let extended = readWord(at: offset + 8) else { return false }
            size = extended
        } else if size == 0 {
            size = UInt64(remaining) // Only a zero in the short size field means EOF.
        }
        // Check the unsigned length before conversion or offset addition.
        guard size >= headerSize, size <= UInt64(remaining) else {
            if media {
                note("ERROR Invalid M4A mdat size at \(offset) (declared \(size) / remaining \(remaining) bytes)")
            }
            return false
        }
        if media && size > headerSize { foundMedia = true }
        offset += Int(size)
    }
    return foundMedia
}

// Consume only audio packet fields, in constant space. For M4A the caller
// disables edit lists so nb_frames and the physical packets use the same
// timeline, even when playback trims priming samples or repeats an edit.
private func completePackets(_ path: String, mp3: Bool) -> Bool {
    let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_size > 0 else { return false }
    let fileSize = Int(st.st_size)
    var first = 0, last = 0, end = 0, count = 0, finished = false
    while interrupted == 0, let line = readLine() {
        let fields = line.split(separator: "|")
        func field(_ name: String) -> Substring? {
            fields.first(where: { $0.hasPrefix(name) })?.dropFirst(name.count)
        }
        guard !finished else { return false }
        switch fields.first {
        case "packet":
            guard let pos = field("pos=").flatMap({ Int($0) }), pos >= end,
                  let size = field("size=").flatMap({ Int($0) }), size > 0, pos <= fileSize - size,
                  let flags = field("flags="), !flags.contains("C") else { return false }
            if count == 0 { first = pos }
            last = pos
            end = pos + size
            count += 1
        case "stream":
            guard count > 0, let declared = field("nb_frames=") else { return false }
            // Fragmented MP4 and raw MP3 can lack a global packet count.
            if declared != "N/A", Int(declared) != count {
                note("ERROR Packet count mismatch (declared \(declared) / read \(count))")
                return false
            }
            finished = true
        default: return false
        }
    }
    guard finished, interrupted == 0, ferror(stdin) == 0 else { return false }
    if !mp3 { return completeM4A(fd, fileSize: fileSize) }
    return completeMP3(fd, first: first, last: last, end: end, count: count)
}

// FFmpeg can truncate an unsynchronised APIC before it reads the next
// frame. Compare the picture bytes and decoded text independently of its
// demuxer. Keep only a digest across encoder attempts.
private struct MP3Metadata {
    private var title: String?
    private var artist: String?
    private(set) var pictures = CoverSelection<String>()

    mutating func inspect(_ id: String, _ payload: Data) throws {
        let invalid = CocoaError(.fileReadCorruptFile)
        guard let code = payload.first, code < 4 else { throw invalid }
        let bytes = payload.dropFirst()
        if id == "APIC" {
            guard let mimeEnd = bytes.firstIndex(of: 0), mimeEnd + 2 < bytes.endIndex else { throw invalid }
            let type = bytes[mimeEnd+1]
            guard type == 3 || type == 0 else {
                pictures.consider(.unrelated)
                return
            }
            let width = code == 1 || code == 2 ? 2 : 1
            var i = mimeEnd + 2
            while i + width <= bytes.endIndex {
                if bytes[i] == 0 && (width == 1 || bytes[i+1] == 0) {
                    guard i + width < bytes.endIndex else { throw invalid }
                    let image = bytes[(i+width)...]
                    guard CoverCodec(image: image) != nil else {
                        pictures.consider(.unrelated)
                        return
                    }
                    pictures.consider(type == 3 ? .front : .other,
                                      Data(SHA256.hash(data: image)).base64EncodedString())
                    return
                }
                i += width
            }
            throw invalid
        }
        let codecs: [String.Encoding] = [.isoLatin1, .utf16, .utf16BigEndian, .utf8]
        guard var text = String(data: bytes, encoding: codecs[Int(code)]) else { throw invalid }
        while text.last == "\0" { text.removeLast() }
        if id == "TIT2" {
            guard title == nil else { throw invalid }
            title = text
        } else {
            guard artist == nil else { throw invalid }
            artist = text
        }
    }

    // Missing fields are values too. Even a tag with no text and no pictures
    // must produce a nonempty expectation for the encoder's output.
    func digest() throws -> String {
        let fields = try JSONEncoder().encode([title, artist, pictures.selected])
        return Data(SHA256.hash(data: fields)).base64EncodedString()
    }
}

// The input handle belongs exclusively to the converter's scratch copy.
// Reduce all compilation values before FFmpeg merges them. For newly
// encoded files, normalize the flag and verify the input metadata if needed.
private func processMP3Tag(_ file: FileHandle, output: Bool, expected: String) throws -> (compilation: Bool?, digest: String, restored: Bool) {
    let invalid = CocoaError(.fileReadCorruptFile)
    var info = stat()
    guard fstat(file.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
          info.st_nlink == 1, let head = try file.read(upToCount: 10), head.count == 10 else { throw invalid }
    if !output && (!head.starts(with: "ID3".utf8) || head[3] == 2) { return (nil, "", false) }
    let version = head[3], flags = head[5]
    guard head.starts(with: "ID3".utf8), [3,4].contains(version),
          !output || (version == 3 && flags == 0), head[6...].allSatisfy({ $0 < 128 }) else { throw invalid }
    let length = head[6...].reduce(0) { ($0 << 7) | Int($1) }
    guard length + 10 < info.st_size else { throw invalid }
    // FileHandle can return nil for a zero-byte read. An empty tag has a
    // valid empty body, both on input and when checking the rewritten tag.
    func readBody() throws -> Data {
        if length == 0 { return Data() }
        guard let bytes = try file.read(upToCount: length), bytes.count == length else { throw invalid }
        return bytes
    }
    var data = try readBody()

    func decoded(_ bytes: Data) -> Data {
        var result = Data()
        var previous: UInt8 = 0
        for byte in bytes {
            defer { previous = byte }
            if byte == 0 && previous == 0xff { continue }
            result.append(byte)
        }
        return result
    }
    // Unsynchronisation is applied to the entire tag in v2.3 and to
    // individual frames in v2.4. Extended header lengths also differ.
    let unsync = version == 3 && flags & 128 != 0
    // Restoring tag bytes and verifying metadata are independent operations.
    let inspect = output ? !expected.isEmpty : version == 3
    var metadata = MP3Metadata()
    if unsync { data = decoded(data) }
    func size(at index: Int) throws -> Int {
        guard index + 4 <= data.count else { throw invalid }
        var n = 0
        for b in data[index..<index+4] {
            guard version == 3 || b < 128 else { throw invalid }
            n = (n << (version == 3 ? 8 : 7)) | Int(b)
        }
        return n
    }
    var offset = 0, body = Data(), enabled: Bool?
    if flags & 64 != 0 {
        offset = try size(at: 0) + (version == 3 ? 4 : 0)
        guard offset >= 6, offset <= data.count else { throw invalid }
    }
    while offset < data.count && data[offset] != 0 {
        let n = try size(at: offset + 4)
        let end = offset + 10 + n
        guard n > 0, end <= data.count else { throw invalid }
        let id = String(decoding: data[offset..<offset+4], as: UTF8.self)
        var value: Bool?
        let field = inspect && (id == "APIC" || id == "TIT2" || id == "TPE1")
        if field || id == "TCMP" || id == "TXXX" {
            let format = data[offset+9]
            var payload = data[offset+10..<end]
            if version == 4 && (format & 2 != 0 || flags & 128 != 0) { payload = decoded(payload) }
            // Never infer a positive value from unreadable text.
            guard format & (version == 3 ? 0xc0 : 0x0c) == 0 else { throw invalid }
            if format & (version == 3 ? 0x20 : 0x40) != 0 { payload = payload.dropFirst() }
            if version == 4 && format & 1 != 0 { payload = payload.dropFirst(4) }
            if field { try metadata.inspect(id, payload) }
            else { value = try CompilationFlag.id3Value(id, payload) }
        }
        if let value {
            enabled = (enabled ?? true) && value
        } else if output {
            body.append(data[offset..<end])
        }
        offset = end
    }
    if unsync {
        // ID3v2.3 stores decoded frame lengths but an encoded tag length.
        // Reuse the released space as padding so the audio offset stays fixed.
        guard data[offset...].allSatisfy({ $0 == 0 }) else { throw invalid }
        if flags & 64 != 0 {
            guard try size(at: 0) >= 6 else { throw invalid }
            var padding = UInt32(length - offset).bigEndian
            withUnsafeBytes(of: &padding) { data.replaceSubrange(6..<10, with: $0) }
        }
        data.append(Data(repeating: 0, count: length - data.count))
        var header = head
        header[5] &= 0x7f
        try file.seek(toOffset: 0)
        try file.write(contentsOf: header)
        try file.write(contentsOf: data)
        try file.seek(toOffset: 0)
        guard try file.read(upToCount: 10) == header,
              try readBody() == data else { throw invalid }
    }
    if !output {
        return (enabled, inspect ? try metadata.digest() : "", unsync)
    }
    if !expected.isEmpty {
        // The encoder writes the selected image as the sole front cover.
        let pictures = metadata.pictures
        guard pictures.count == (pictures.front == nil ? 0 : 1),
              try metadata.digest() == expected else { throw invalid }
    }
    guard let enabled else { return (enabled, "", false) }
    guard data[offset...].allSatisfy({ $0 == 0 }) else { throw invalid }
    // Preserve the original tag size, all unrelated frames and all MPEG bytes.
    body.append(contentsOf: "TCMP".utf8)
    body.append(contentsOf: [0,0,0,2,0,0,0,enabled ? 49 : 48])
    guard body.count <= length else { throw invalid }
    body.append(Data(repeating: 0, count: length - body.count))
    try file.seek(toOffset: 10)
    try file.write(contentsOf: body)
    try file.seek(toOffset: 10)
    guard try readBody() == body else { throw invalid }
    return (enabled, "", false)
}

// Metadata-only changes (including ctime) are harmless. Recheck the SHA-256 at publication.
private func fileKey(_ s: stat) -> String {
    "\(s.st_dev):\(s.st_ino):\(s.st_size):\(s.st_mtimespec.tv_sec):\(s.st_mtimespec.tv_nsec)"
}

private struct InputChanged: Error {}

private func stillOriginal(_ path: String, _ key: String) -> Bool {
    var s = stat()
    return fstatat(AT_FDCWD, path, &s, AT_SYMLINK_NOFOLLOW_ANY) == 0 &&
        s.st_mode & S_IFMT == S_IFREG && fileKey(s) == key
}

// Encode only this private copy, even on the first attempt. This also
// prevents a path swap and restoration while FFmpeg is opening its input.
private func inspectInput(_ path: String, copyTo: String? = nil, expected: String? = nil) throws -> (key: String, token: String) {
    let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(fd) }
    var s = stat()
    guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
    let key = fileKey(s)
    if let expected, !expected.hasPrefix(key + ":") { throw InputChanged() }
    var copy: Int32 = -1
    defer { if copy >= 0 { close(copy) } }
    if let copyTo {
        copy = open(copyTo, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard copy >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    var hash = SHA256()
    var remaining = s.st_size
    // FileHandle.read(upToCount:) can retain autoreleased chunks until exit.
    // Reuse the very same buffer for the digest and every short write.
    var bytes = [UInt8](repeating: 0, count: 256 * 1024)
    try bytes.withUnsafeMutableBytes { buffer in
        let base = buffer.baseAddress!
        while remaining > 0 {
            guard interrupted == 0 else { throw POSIXError(.EINTR) }
            let n = read(fd, base, min(buffer.count, Int(remaining)))
            if n < 0 && errno == EINTR { continue }
            guard n >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard n > 0 else { throw InputChanged() }
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: n))
            var written = 0
            while copy >= 0 && written < n {
                guard interrupted == 0 else { throw POSIXError(.EINTR) }
                let w = write(copy, base.advanced(by: written), n - written)
                if w < 0 && errno == EINTR { continue }
                guard w > 0 else { throw POSIXError(w == 0 ? .EIO : POSIXErrorCode(rawValue: errno) ?? .EIO) }
                written += w
            }
            remaining -= off_t(n)
        }
    }
    if copy >= 0 {
        let result = close(copy)
        copy = -1
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    let token = key + ":" + Data(hash.finalize()).base64EncodedString()
    guard fstat(fd, &s) == 0, fileKey(s) == key, stillOriginal(path, key),
          expected == nil || expected == token else { throw InputChanged() }
    return (key, token)
}

private func saveAudio(_ source: String, _ target: String, copyDigest: String? = nil, checkInput: (() -> Bool)? = nil) -> Int32 {
    // The input check can take time. Reject a parent link introduced
    // since the converter's last check of the relative output path.
    let noLinks = checkInput == nil ? O_NOFOLLOW : O_NOFOLLOW_ANY
    var out = open(target, O_WRONLY | O_CREAT | O_EXCL | noLinks, 0o666)
    guard out >= 0 else { return fail("Create new output") }
    var owned = stat()
    var known = false
    var complete = false
    defer {
        // exFAT can assign a different file ID at the first write. Compare
        // the pathname with the open file after its last write, even on error.
        if out >= 0 { known = fstat(out, &owned) == 0 }
        var current = stat()
        if !complete && known && lstat(target, &current) == 0 && current.st_dev == owned.st_dev && current.st_ino == owned.st_ino {
            if unlink(target) != 0 { note("ERROR Cannot remove incomplete output  " + target) }
        }
        if out >= 0 { close(out) }
    }
    var hash = SHA256()
    let input = open(source, O_RDONLY | (checkInput == nil ? 0 : O_NOFOLLOW_ANY))
    guard input >= 0 else { return fail("Input file") }
    defer { close(input) }
    var buffer = [UInt8](repeating: 0, count: 65536)
    while interrupted == 0 {
        let count = buffer.withUnsafeMutableBytes { read(input, $0.baseAddress, $0.count) }
        if count == 0 { break }
        if count < 0 { if errno == EINTR && interrupted == 0 { continue }; return fail("Read") }
        if copyDigest != nil {
            buffer.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(count))) }
        }
        var offset = 0
        while offset < count && interrupted == 0 {
            let written = buffer.withUnsafeBytes { write(out, $0.baseAddress!.advanced(by: offset), count - offset) }
            if written < 0 && errno == EINTR && interrupted == 0 { continue }
            guard written > 0 else { return fail("Write", written == 0 ? EIO : errno) }
            offset += written
        }
    }
    guard interrupted == 0 else { return 128 + interrupted }
    if let copyDigest, Data(hash.finalize()).base64EncodedString() != copyDigest {
        note("ERROR Unmodified copy differs from input.")
        return 1
    }
    guard fsync(out) == 0 else { return fail("fsync") }
    guard fstat(out, &owned) == 0 else { return fail("Check destination") }
    known = true
    let result = close(out); out = -1
    guard result == 0 else { return fail("close") }
    guard interrupted == 0 else { return 128 + interrupted }
    var current = stat()
    guard lstat(target, &current) == 0 else { return fail("Final destination check") }
    guard current.st_dev == owned.st_dev && current.st_ino == owned.st_ino else {
        return fail("Destination changed during save.", ESTALE)
    }
    if let checkInput, !checkInput() {
        note("ERROR Input changed or became unavailable during save.")
        return 1
    }
    complete = true
    return 0
}

signal(SIGINT, stop); signal(SIGTERM, stop); signal(SIGXFSZ, SIG_IGN)
// signal() can set SA_RESTART; disable it so blocked FIFO/read/write calls can stop.
var action = sigaction()
for sig in [SIGINT, SIGTERM] {
    if sigaction(sig, nil, &action) == 0 { action.sa_flags &= ~Int32(SA_RESTART); _ = sigaction(sig, &action, nil) }
}
let args = Array(CommandLine.arguments.dropFirst())
if (args.count == 2 && args[0] == "mp3-prepare") || (args.count == 3 && args[0] == "mp3-compilation") {
    let output = args[0] == "mp3-compilation"
    do {
        let fd = open(args[1], O_RDWR | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let tag = try processMP3Tag(file, output: output, expected: output ? args[2] : "")
        if !output {
            print(tag.compilation.map { $0 ? "1" : "0" } ?? "unset",
                  tag.restored ? "restored" : "original", tag.digest)
        }
    } catch { note("ERROR Cannot verify MP3 tags or artwork"); exit(1) }
    exit(interrupted == 0 ? 0 : 128 + interrupted)
}
if args.count == 3 && args[0] == "check-packets" && ["AAC", "ALAC", "MP3"].contains(args[1]) {
    exit(completePackets(args[2], mp3: args[1] == "MP3") ? 0 : 1)
}
if args.count == 3 && args[0] == "save" { exit(saveAudio(args[1], args[2])) }
do {
    if args.count == 2 && args[0] == "fingerprint" {
        print(try inspectInput(args[1]).token)
        exit(0)
    }
    if args.count == 3 && args[0] == "copy-input" {
        print(try inspectInput(args[1], copyTo: args[2]).token)
        exit(0)
    }
    if args.count == 3 && args[0] == "check-input" {
        _ = try inspectInput(args[1], expected: args[2])
        exit(0)
    }
    if args.count == 5 && ["save-conversion", "save-copy"].contains(args[0]) {
        let key = try inspectInput(args[3], expected: args[4]).key
        let digest = args[0] == "save-copy" ? String(args[4].dropFirst(key.count + 1)) : nil
        exit(saveAudio(args[1], args[2], copyDigest: digest) { (try? inspectInput(args[3], expected: args[4]).key) == key })
    }
} catch is InputChanged {
    note("ERROR Input changed. Track not saved.")
    exit(1)
} catch {
    note("ERROR Input verification or staging failed (\(error.localizedDescription))")
    exit(interrupted == 0 ? 1 : 128 + interrupted)
}
if args.count == 3 && args[0] == "audio-peak",
   let gain = Double(args[1]), gain > 0, gain <= 1,
   let attempt = Int(args[2]), (1...4).contains(attempt) {
    exit(audioPeak(gain: gain, attempt: attempt))
}
note("ERROR native-io: invalid arguments"); exit(2)
