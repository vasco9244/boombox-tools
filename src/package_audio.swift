// Read the persisted rendition and its encoded sample descriptions. No media payload or network URL is opened.
import Foundation
import Darwin

private enum PackageReadError: Error { case invalid }
private func require(_ valid: Bool) throws {
    guard valid else { throw PackageReadError.invalid }
}

private extension Data {
    func uint(_ offset: Int, _ width: Int = 4) throws -> Int {
        try require(width <= 4 && offset >= 0 && offset + width <= count)
        return self[(startIndex + offset)..<(startIndex + offset + width)].reduce(0) { $0 << 8 | Int($1) }
    }
}

private struct Box {
    let type: Int
    let body: Data

    // ISO BMFF boxes may have 32-bit, extended or end-of-parent sizes.
    static func header(_ bytes: Data, remaining: Int) throws -> (type: Int, size: Int, headerSize: Int) {
        var size = try bytes.uint(0)
        let type = try bytes.uint(4)
        var headerSize = 8
        if size == 1 {
            let high = try bytes.uint(8)
            let low = try bytes.uint(12)
            try require(high <= Int.max >> 32)
            size = high << 32 | low
            headerSize = 16
        } else if size == 0 { size = remaining }
        try require(size >= headerSize && size <= remaining)
        return (type, size, headerSize)
    }

    static func list(_ data: Data) throws -> [Box] {
        var rest = data, result: [Box] = []
        while !rest.isEmpty {
            try require(result.count < 4096)
            let h = try header(rest, remaining: rest.count)
            result.append(Box(type: h.type, body: rest.prefix(h.size).dropFirst(h.headerSize)))
            rest = rest.dropFirst(h.size)
        }
        return result
    }
    static func tag(_ name: String) -> Int { name.utf8.reduce(0) { $0 << 8 | Int($1) } }
}

private extension Array where Element == Box {
    func named(_ name: String) -> [Box] { filter { $0.type == Box.tag(name) } }
    func one(_ name: String) throws -> Data {
        let hits = named(name)
        guard hits.count == 1 else { throw PackageReadError.invalid }
        return hits[0].body
    }
}

// All manifest references used here are single local names. Anchor each open at the
// verified directory descriptor, so symlink changes cannot point it outside the package.
private struct PackageDirectory {
    let handle: FileHandle
    init(_ root: URL) throws {
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw PackageReadError.invalid }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    private init(_ handle: FileHandle) { self.handle = handle }
    private func child(_ name: String, directory: Bool) throws -> FileHandle {
        try require(!name.isEmpty && ![".", ".."].contains(name) && !name.contains("/") && !name.utf8.contains(0))
        let fd = openat(handle.fileDescriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (directory ? O_DIRECTORY : 0))
        guard fd >= 0 else { throw PackageReadError.invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var status = stat()
        try require(fstat(fd, &status) == 0 && (status.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG))
        return file
    }
    func directory(_ name: String) throws -> PackageDirectory { try PackageDirectory(child(name, directory: true)) }
    func file(_ name: String) throws -> FileHandle { try child(name, directory: false) }
    func bytes(_ name: String, limit: Int = 1 << 20) throws -> Data {
        let file = try self.file(name)
        let data = try file.read(upToCount: limit + 1) ?? Data()
        try require(!data.isEmpty && data.count <= limit)
        return data
    }
    func xml(_ name: String, root: String) throws -> XMLElement {
        let data = try bytes(name)
        // Persisted playlists are plain UTF-8 XML and do not declare entities.
        guard let string = String(data: data, encoding: .utf8), !string.contains("<!DOCTYPE"),
              let element = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]).rootElement(),
              element.name == root else { throw PackageReadError.invalid }
        return element
    }
}

private extension XMLElement {
    func only(_ name: String) throws -> XMLElement {
        let children = elements(forName: name)
        guard children.count == 1 else { throw PackageReadError.invalid }
        return children[0]
    }
    func text(_ name: String) throws -> String {
        guard let value = try only(name).stringValue else { throw PackageReadError.invalid }
        return value
    }
    func attributeValue(_ name: String) throws -> String {
        guard let value = attribute(forName: name)?.stringValue else { throw PackageReadError.invalid }
        return value
    }
}

private func sampleEntry(_ entry: Box) throws -> SourceFormat {
    var info = SourceFormat()
    let data = entry.body
    // The AudioSampleEntry child layout below is version 0.
    guard try data.uint(8, 2) == 0, data.count >= 28 else { return info }
    let children = try Box.list(data.dropFirst(28))
    var format = entry.type
    if format == Box.tag("enca") {
        let protection = try Box.list(children.one("sinf"))
        let original = try protection.one("frma")
        try require(original.count == 4)
        format = try original.uint(0)
    }
    guard format == Box.tag("alac") else { return info }
    // Apple's ALACSpecificConfig is exactly 24 bytes, prefixed by version/flags in the alac box.
    let config = try children.one("alac")
    try require(config.count == 28 && config.uint(0) == 0 && config.uint(4) > 0 &&
                config.uint(8, 1) == 0 && config.uint(13, 1) > 0)
    let depth = try config.uint(9, 1), rate = try config.uint(24)
    if rate > 0 { info.rate = Double(rate) }
    if [16, 20, 24, 32].contains(depth) { info.depth = depth }
    info.format = .integer
    return info
}

private struct InitMetadata {
    var audio: [Int: [Box]] = [:]
    var defaults: [Int: Int] = [:]
    init(_ bytes: Data) throws {
        let movie = try Box.list(Box.list(bytes).one("moov"))
        for track in movie.named("trak") {
            let boxes = try Box.list(track.body), mdia = try Box.list(boxes.one("mdia"))
            guard try mdia.one("hdlr").uint(8) == Box.tag("soun") else { continue }
            let tkhd = try boxes.one("tkhd")
            let version = try tkhd.uint(0, 1)
            try require(version <= 1)
            let id = try tkhd.uint(version == 1 ? 20 : 12)
            let table = try Box.list(Box.list(mdia.one("minf")).one("stbl"))
            let stsd = try table.one("stsd")
            let entries = try Box.list(stsd.dropFirst(8))
            try require(id > 0 && audio[id] == nil && !entries.isEmpty && stsd.uint(0) == 0 && stsd.uint(4) == entries.count)
            audio[id] = entries
        }
        for trex in try Box.list(movie.one("mvex")).named("trex") {
            let id = try trex.body.uint(4)
            try require(defaults[id] == nil)
            defaults[id] = try trex.body.uint(8)
        }
    }

    // Fragment headers select the actual sound track and 1-based description index.
    // In their absence use the matching trex's default index, never the first entry by convention.
    func formats(_ movieFragment: Data) throws -> [SourceFormat] {
        var result: [SourceFormat] = []
        for traf in try Box.list(movieFragment).named("traf") {
            let boxes = try Box.list(traf.body), header = try boxes.one("tfhd")
            let id = try header.uint(4)
            guard let entries = audio[id] else { continue }
            let runs = boxes.named("trun")
            guard try runs.contains(where: { try $0.body.uint(4) > 0 }) else { continue }
            let flags = try header.uint(0)
            let index = flags & 2 != 0 ? try header.uint(flags & 1 != 0 ? 16 : 8) : defaults[id] ?? 0
            try require(index > 0 && index <= entries.count)
            result.append(try sampleEntry(entries[index - 1]))
        }
        return result
    }
}

private func inspectFragment(_ file: FileHandle, initInfo: InitMetadata, visit: (SourceFormat) -> Void) throws {
    let length = try file.seekToEnd()
    try require(length <= Int.max)
    var offset = 0, count = 0, moofs = 0
    while offset < length {
        try require(count < 8192)
        try file.seek(toOffset: UInt64(offset))
        let first = try file.read(upToCount: 8) ?? Data()
        var header = first
        if try first.uint(0) == 1 { header += try file.read(upToCount: 8) ?? Data() }
        let h = try Box.header(header, remaining: Int(length) - offset)
        if h.type == Box.tag("moof") {
            let size = h.size - h.headerSize
            try require(size > 0 && size <= 1 << 20)
            let bytes = try file.read(upToCount: size) ?? Data()
            try require(bytes.count == size)
            try initInfo.formats(bytes).forEach(visit)
            moofs += 1
        }
        count += 1
        offset += h.size
    }
    try require(moofs > 0)
}

func persistedPackageFormat(_ url: URL) throws -> SourceFormat? {
    do {
        let root = try PackageDirectory(url)
        let boot = try root.xml("root.xml", root: "MoviePackage").text("BootImage")
        let package = try root.xml(boot, root: "HLSMoviePackage")
        let streams = try package.only("Streams").elements(forName: "Stream")
        try require((1...32).contains(streams.count))
        var common: SourceFormat?, sawSupportedDescription = false
        func include(_ value: SourceFormat) {
            if value.format != nil { sawSupportedDescription = true }
            if var previous = common {
                previous.retainAgreement(with: value)
                common = previous
            } else { common = value }
        }
        for stream in streams {
            try cancellation.check()
            let dir = try root.directory(stream.attributeValue("Path"))
            let reference = try dir.xml("StreamInfoRoot.xml", root: "HLSPersistentStreamInfoRoot")
            let catalog = try dir.xml(reference.text("BootImage"), root: "StreamInfo")
            try require(stream.text("Complete") == "YES" && catalog.text("Complete") == "YES")
            let maps = try catalog.only("MediaInitializationSegments").elements(forName: "ISEG")
            let segments = try catalog.only("MediaSegments").elements(forName: "SEG")
            // Only the single-map layout has an unambiguous local init association.
            // SeqNum alone does not prove an EXT-X-MAP switch.
            try require(maps.count == 1 && (1...8192).contains(segments.count))
            let current = try InitMetadata(dir.bytes(maps[0].attributeValue("PATH")))
            if current.audio.isEmpty { continue }
            for segment in segments {
                try cancellation.check()
                try inspectFragment(dir.file(segment.attributeValue("PATH")), initInfo: current, visit: include)
            }
        }
        return sawSupportedDescription ? common : nil
    } catch {
        try cancellation.check()
        return nil
    }
}
