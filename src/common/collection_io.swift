import Foundation
import Darwin

final class Cancellation {
    private let lock = NSLock()
    private var received: Int32?
    private var sources: [DispatchSourceSignal] = []
    init() {
        signal(SIGPIPE, SIG_IGN)
        for number in [SIGINT, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { [weak self] in
                guard let self else { return }
                self.lock.lock()
                if self.received == nil { self.received = number }
                self.lock.unlock()
            }
            source.resume(); sources.append(source)
        }
    }
    var signalNumber: Int32? { lock.lock(); defer { lock.unlock() }; return received }
    var requested: Bool { signalNumber != nil }
    func check() throws { if requested { throw Failure(message: "Interrupted.") } }
}
let cancellation = Cancellation()

func safeTitle(_ title: String) -> String {
    let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
        .union(.controlCharacters).union(.newlines)
    let replaced = String(title.unicodeScalars.map {
        forbidden.contains($0) ? "_" : String($0)
    }.joined()).trimmingCharacters(in: .whitespacesAndNewlines)
    var result = ""
    for character in replaced {
        if result.utf8.count + String(character).utf8.count > 180 { break }
        result.append(character)
    }
    while result.last == "." || result.last == " " { result.removeLast() }
    return result.isEmpty ? "Untitled" : result
}

func checkOutputVolume(_ directory: URL) throws {
    let parts = directory.pathComponents
    guard parts.count >= 3, parts[1] == "Volumes" else { return }
    let volume = URL(fileURLWithPath: "/Volumes/" + parts[2], isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
    let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
    guard mounted.contains(where: { $0.resolvingSymlinksInPath().standardizedFileURL == volume }) else {
        throw Failure(message: "Destination volume is not mounted at \(volume.path)")
    }
}

func collectionFolder(parent: URL, selected: MusicCollection, candidates: [MusicCollection], create: Bool) throws -> URL {
    func folderName(_ title: String) -> String {
        let name = safeTitle(title)
        return name.hasPrefix(".") ? "_" + name : name
    }
    let base = folderName(selected.name)
    // Reserve the ID suffix for disambiguation, including on case-insensitive volumes.
    let key = base.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    let reserved = base.range(of: #" \[(album|playlist)-[0-9a-f]{16}\]$"#, options: [.regularExpression, .caseInsensitive]) != nil
    let ambiguous = reserved || candidates.contains {
        ($0.kind != selected.kind || $0.id != selected.id) &&
        folderName($0.name).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                   locale: Locale(identifier: "en_US_POSIX")) == key
    }
    let name = ambiguous ? "\(base) [\(selected.kind.rawValue)-\(selected.id)]" : base
    guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { throw Failure(message: "Cannot use the selection name for output.") }
    let root = parent.resolvingSymlinksInPath().standardizedFileURL
    let folder = root.appendingPathComponent(name, isDirectory: true)
    try checkOutputVolume(root)
    if create { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
    if rootFD < 0, errno == ENOENT, !create { return folder }
    guard rootFD >= 0 else { throw Failure(message: "Cannot open output folder \(root.path)") }
    defer { close(rootFD) }
    if create, mkdirat(rootFD, name, mode_t(0o700)) != 0, errno != EEXIST {
        throw Failure(message: "Cannot create collection folder \(folder.path)")
    }
    let child = openat(rootFD, name, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    if child < 0, errno == ENOENT, !create { return folder }
    guard child >= 0 else { throw Failure(message: "Choose a real directory for output. \(folder.path)") }
    defer { close(child) }
    var rootStat = stat(), childStat = stat()
    guard fstat(rootFD, &rootStat) == 0, fstat(child, &childStat) == 0,
          rootStat.st_dev == childStat.st_dev else { throw Failure(message: "The collection folder and its parent are on different volumes.") }
    return folder
}
