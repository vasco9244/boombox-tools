import Foundation
import Darwin

struct OrphanError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// Never pass the display form back to a filesystem operation.
func orphanDisplay(_ text: String) -> String {
    var result = ""
    for c in text.unicodeScalars {
        switch c {
        case "\\": result += "\\\\"
        case "\n": result += "\\n"
        case "\r": result += "\\r"
        case "\t": result += "\\t"
        default:
            if CharacterSet.controlCharacters.contains(c) || CharacterSet.newlines.contains(c) {
                result += String(format: "\\u{%04X}", c.value)
            } else { result.unicodeScalars.append(c) }
        }
    }
    return result
}

private struct DiskKey: Hashable {
    let device: UInt64
    let inode: UInt64
    init(_ entry: OrphanEntry) { device = entry.device; inode = entry.inode }
    init(_ s: stat) { device = UInt64(bitPattern: Int64(s.st_dev)); inode = s.st_ino }
    init?(_ path: String) throws {
        guard let key = try OrphanTree.referenceIdentity(path) else { return nil }
        device = key.device; inode = key.inode
    }
}

extension OrphanReference {
    var origin: String {
        let name = music ? "Music" : "iTunesLibrary"
        guard let id = playlistID else { return name + ui("/ライブラリ") }
        return "\(name)/\(orphanDisplay(playlistKind ?? ui("プレイリスト"))) \(orphanDisplay(playlistName ?? "")) [\(orphanDisplay(id))]"
    }
}

private func parentPath(_ path: String) -> String { (path as NSString).deletingLastPathComponent }

// Batch only. Resolve in filesystem order: a relative target starts in the
// link's parent, and "link/.." must expand the link before traversing "..".
struct OrphanLinkRoute: Equatable {
    private struct Link: Equatable {
        let path: String
        let destination: Data   // Direct, byte-exact readlink result.
        let key: DiskKey
        let generation: UInt32
        let changed, changedNS: Int

        init(_ path: String, _ destination: String, _ s: stat) {
            self.path = path
            self.destination = Data(destination.utf8)
            key = DiskKey(s)
            generation = s.st_gen
            changed = s.st_ctimespec.tv_sec
            changedNS = s.st_ctimespec.tv_nsec
        }

        func matches(_ s: stat) -> Bool {
            s.st_mode & S_IFMT == S_IFLNK && key == DiskKey(s) && generation == s.st_gen &&
                changed == s.st_ctimespec.tv_sec && changedNS == s.st_ctimespec.tv_nsec
        }

        func validate() throws {
            guard case .item(let s) = try inspect(path), matches(s) else {
                throw OrphanError(ui("解決中に参照元のリンクが変化しました \(path)"))
            }
        }
    }

    fileprivate let target: DiskKey?
    private let links: [Link]
    private let missingAt: String?
    private let blockedBy: DiskKey?

    fileprivate func difference(from other: Self) -> String? {
        if links != other.links { return ui("シンボリックリンクの経路・実体・リンク先") }
        if missingAt != other.missingAt || blockedBy != other.blockedBy { return ui("参照経路が途切れた位置または実体") }
        if target != other.target { return ui("参照先の実体") }
        return nil
    }

    private enum Mode { case probe, component, follow }
    private enum Lookup {
        case item(stat), absent, linkedParent

        var key: DiskKey? {
            if case .item(let s) = self { return DiskKey(s) }
            return nil
        }
    }

    // Darwin returns the link itself at the leaf, ELOOP for a linked parent.
    // Only the first probe may request expansion. During the walk an unexpected
    // link in an already traversed parent is a change, not a missing file.
    private static func inspect(_ path: String, _ mode: Mode = .component) throws -> Lookup {
        var s = stat()
        let flags = mode == .follow ? 0 : AT_SYMLINK_NOFOLLOW_ANY | AT_SYMLINK_NOFOLLOW
        if fstatat(AT_FDCWD, path, &s, flags) == 0 { return .item(s) }
        let code = errno
        if code == ELOOP && mode == .probe { return .linkedParent }
        if code == ENOENT || code == ENOTDIR { return .absent }
        throw OrphanError(ui("参照経路を確認できません \(path) (\(String(cString: strerror(code))))"))
    }

    private static func destination(_ path: String) throws -> String {
        var bytes = [UInt8](repeating: 0, count: Int(PATH_MAX) + 1)
        let capacity = bytes.count
        let count = readlink(path, &bytes, capacity)
        guard count > 0, count < capacity, let value = String(bytes: bytes.prefix(count), encoding: .utf8) else {
            throw OrphanError(ui("参照元のリンク先を読み取れません \(path)"))
        }
        return value
    }

    static func capture(_ path: String, read: (String) throws -> String = destination) throws -> Self {
        // One lookup also supplies the index identity for ordinary live paths.
        let probe = try inspect(path, .probe)
        if case .item(let s) = probe, s.st_mode & S_IFMT != S_IFLNK {
            return Self(target: DiskKey(s), links: [], missingAt: nil, blockedBy: nil)
        }

        func parts(_ value: String) -> [String] {
            var result = value.utf8.split(separator: 47).map { String(decoding: $0, as: UTF8.self) }
            if value.utf8.last == 47 { result.append(".") }
            return result
        }
        var pending = Array(parts(path).reversed())
        var parent = "", links = [Link]()
        var target: DiskKey?, missing: String?, blocked: DiskKey?
        while let component = pending.popLast() {
            let next = parent + "/" + component
            guard case .item(let s) = try inspect(next) else { missing = next; break }
            let type = s.st_mode & S_IFMT
            if type == S_IFLNK {
                guard links.count < MAXSYMLINKS else { throw OrphanError(ui("参照元のリンクが循環または多段すぎます \(path)")) }
                let value = try read(next)
                let link = Link(next, value, s)
                try link.validate()
                links.append(link)
                if value.utf8.first == 47 { parent = "" }
                pending.append(contentsOf: parts(value).reversed())
            } else if pending.isEmpty {
                target = DiskKey(s)
            } else if type != S_IFDIR {
                missing = next
                blocked = DiskKey(s)
                break
            } else {
                parent = next
            }
        }
        // Compare the probe with the walk, including a vanished first link.
        let consistent: Bool
        switch probe {
        case .item(let s): consistent = links.first?.matches(s) == true
        case .linkedParent: consistent = !links.isEmpty
        case .absent: consistent = links.isEmpty && target == nil
        }
        let changed = OrphanError(ui("解決中に参照経路が変化しました \(path)"))
        guard consistent, try inspect(path, .follow).key == target else { throw changed }
        // A newly installed broken link also looks absent when followed.
        if let missing, try inspect(missing).key != blocked { throw changed }
        for link in links { try link.validate() }
        return Self(target: target, links: links, missingAt: missing, blockedBy: blocked)
    }
}

struct OrphanIndex {
    private struct Binding {
        let route: OrphanLinkRoute
        let canonical: String
    }
    private var bindings: [String: Binding] = [:]

    func validateBindings(against final: Self) throws {
        let reason = ui("一括処理中に参照先の実体またはリンクが変化しました")
        for (path, before) in bindings {
            guard let after = final.bindings[path] else { throw OrphanError(ui("\(reason)（参照の消失） \(path)")) }
            if let detail = before.route.difference(from: after.route) {
                throw OrphanError("\(reason)（\(detail)） \(path)")
            }
            if before.canonical != after.canonical { throw OrphanError(ui("\(reason)（解決先） \(path)")) }
        }
        guard bindings.count == final.bindings.count else { throw OrphanError(ui("\(reason)（参照の増加）")) }
    }

    private var current = Set<DiskKey>()
    private var protected = Set<DiskKey>()
    private var paths = Set<String>()
    private var directories = Set<String>()
    private(set) var onlyAPI = Set<String>()
    private(set) var missing = Set<String>()
    private(set) var unresolved = Set<String>()
    private(set) var differences = Set<String>()
    private(set) var currentIDs = Set<String>()
    // These presentation facts are not needed by the move-time rechecks.
    private(set) var playlistOnly = Set<String>()
    private(set) var conflictingAPI = Set<String>()
    private(set) var offline = Set<String>()
    private(set) var inUse = Set<String>()
    private(set) var canonicalLocations = [String: String]()
    private var sourceIDs: [DiskKey: Set<String>] = [:]

    // Reuse only the immutable relationships from a validated snapshot. Each
    // build still resolves every distinct reference and its device/inode anew.
    struct Prepared {
        fileprivate struct Group {
            let id: String
            let live, unknown: Bool
            let slots: [Int]
        }
        fileprivate let currentIDs, onlyAPI, playlistOnly: Set<String>
        fileprivate let files: [String]
        fileprivate let music: [Bool]
        fileprivate let groups: [Group]

        // Include API paths belonging to a live ID, even if Music supplies a different path.
        fileprivate let observed: Set<String>
        init(_ snapshot: OrphanSnapshot, observeBindings: Bool = false) throws {
            let rows = snapshot.references
            let live = Set(rows.lazy.filter(\.music).map(\.id))
            let api = Set(rows.lazy.filter { !$0.music }.map(\.id))
            guard !live.isDisjoint(with: api) else { throw OrphanError(ui("ライブラリが空または共通IDがありません。照合を中止します")) }
            currentIDs = live
            onlyAPI = api.subtracting(live)
            playlistOnly = live.subtracting(rows.lazy.filter { $0.music && $0.playlistID == nil }.map(\.id))

            // Use the first spelling of each path, as in the diagnostic.
            var slots = [String: Int](), files = [String](), music = [Bool]()
            var observed = Set<String>()
            for row in rows {
                guard let path = row.path else { continue }
                if observeBindings && live.contains(row.id) { observed.insert(path) }
                if let slot = slots[path] {
                    if row.music { music[slot] = true }
                    continue
                }
                guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw OrphanError(ui("参照元のパスが不正です")) }
                slots[path] = files.count
                files.append(path)
                music.append(row.music)
            }
            self.observed = observed
            self.files = files
            self.music = music
            groups = Dictionary(grouping: rows, by: \.id).map { id, group in
                let locations = Set(group.compactMap { row in row.path.flatMap { slots[$0] } })
                return Group(id: id, live: live.contains(id), unknown: group.contains { $0.path == nil },
                             slots: Array(locations))
            }
        }
    }

    init(_ snapshot: OrphanSnapshot, describe: Bool = true, observeBindings: Bool = false) throws {
        try self.init(Prepared(snapshot, observeBindings: observeBindings), describe: describe)
    }

    init(_ prepared: Prepared, describe: Bool = false) throws {
        currentIDs = prepared.currentIDs
        onlyAPI = prepared.onlyAPI
        var resolved = [(key: DiskKey?, location: String)]()
        resolved.reserveCapacity(prepared.files.count)
        for path in prepared.files {
            let route = prepared.observed.contains(path) ? try OrphanLinkRoute.capture(path) : nil
            let key: DiskKey?
            if let route { key = route.target }
            else { key = try DiskKey(path) }
            if key == nil {
                let components = (path as NSString).pathComponents
                if components.count >= 3, components[1] == "Volumes",
                   try DiskKey("/Volumes/" + components[2]) == nil {
                    offline.insert(path)
                } else { missing.insert(path) }
            }

            // Fast path for existing files during rechecks. Keep the same
            // handling of missing descendants and their existing ancestors.
            let canonical: String
            if !describe, key != nil, let resolvedPath = realpath(path, nil) {
                defer { free(resolvedPath) }
                canonical = String(cString: resolvedPath).precomposedStringWithCanonicalMapping
            } else {
                canonical = MusicImport.canonical(URL(fileURLWithPath: path)).path.precomposedStringWithCanonicalMapping
            }
            let location = canonical.lowercased()
            resolved.append((key, location))
            if let route { bindings[path] = Binding(route: route, canonical: location) }
            if describe { canonicalLocations[path] = canonical }
        }

        for group in prepared.groups {
            let id = group.id
            if group.unknown { unresolved.insert(id) }
            guard let first = group.slots.first else { continue }
            // Two spellings can point at the same or different objects after a
            // symlink retarget, so even this comparison is recomputed per move.
            let conflict = group.unknown || group.slots.dropFirst().contains {
                resolved[$0].location != resolved[first].location
            }
            if group.live && conflict { differences.insert(id) }
            if describe && !group.live && conflict { conflictingAPI.insert(id) }
            for slot in group.slots {
                let (key, canonical) = resolved[slot]
                let hold = group.live || conflict || offline.contains(prepared.files[slot])
                if let key {
                    if prepared.music[slot] { current.insert(key) }
                    if hold { protected.insert(key) }
                    if describe { sourceIDs[key, default: []].insert(id) }
                }
                if hold && paths.insert(canonical).inserted {
                    var parent = parentPath(canonical)
                    while !parent.isEmpty && parent != "/" {
                        if !directories.insert(parent).inserted { break }
                        parent = parentPath(parent)
                    }
                }
            }
        }
        guard describe else { return }
        playlistOnly = prepared.playlistOnly
        for (slot, item) in resolved.enumerated() {
            if let key = item.key, current.contains(key) { inUse.insert(prepared.files[slot]) }
        }
    }

    func isCurrent(_ item: OrphanEntry) -> Bool { current.contains(DiskKey(item)) }

    func status(_ item: OrphanEntry) -> String? {
        let disk = DiskKey(item)
        let key = item.path.precomposedStringWithCanonicalMapping.lowercased()
        if current.contains(disk) { return ui("使用中") }
        if protected.contains(disk) || paths.contains(key) { return ui("判定保留・参照位置の確認が必要") }
        if directories.contains(key) { return ui("判定保留・配下に参照先あり") }
        var parent = parentPath(key)
        while !parent.isEmpty && parent != "/" {
            if paths.contains(parent) { return ui("判定保留・参照された領域内") }
            parent = parentPath(parent)
        }
        return nil
    }

    func ids(_ item: OrphanEntry) -> String {
        (sourceIDs[DiskKey(item)] ?? []).sorted().joined(separator: ",")
    }
}

struct OrphanCandidate: Codable {
    let item: OrphanEntry
    let requires: [String]         // All audio paths which must leave before the directory.
    let contents: [OrphanEntry]    // Residual files and directories, never the required audio.
    var path: String { item.path }
    var isFolder: Bool { item.kind == .folder }
    var extras: Int { contents.filter { $0.kind == .sidecar }.count }
    var bytes: Int64 {
        isFolder ? contents.reduce(0) { $0 + ($1.kind == .sidecar ? $1.size : 0) } : item.size
    }
    var description: String {
        let state = !isFolder ? ui("今回確認したライブラリから未参照") : (requires.isEmpty ? ui("曲なし") : ui("音源移動後に曲なし"))
        return ui("[\(isFolder ? ui("フォルダ") : ui("音源"))・\(state)] \(orphanDisplay(path)) \(bytes) bytes")
    }
    func describeContents(_ output: (String) -> Void) {
        guard isFolder else { return }
        output(ui("  残るファイル \(extras)件 / サブフォルダ \(contents.count - extras)件 / 必要な音源移動 \(requires.count)件"))
        for path in requires { output(ui("  先に移動 \(orphanDisplay(path))")) }
        for child in contents {
            let relative = String(child.path.dropFirst(path.count + 1))
            output("  \(child.kind == .folder ? "DIR" : "FILE") \(orphanDisplay(relative)) \(child.kind == .folder ? "" : "\(child.size) bytes")")
        }
    }
}

struct OrphanDiagnosis {
    let tree: OrphanTree
    let snapshot: OrphanSnapshot
    let index: OrphanIndex
    let candidates: [OrphanCandidate]
    let keepLines: [String]
    let busy: Int
    let heldReasons: [String: Int]

    init(_ tree: OrphanTree, _ snapshot: OrphanSnapshot, metrics: OrphanMetrics = OrphanMetrics()) throws {
        self.tree = tree
        self.snapshot = snapshot
        let index = try metrics.measure("index") { try OrphanIndex(snapshot) }
        self.index = index
        var candidates: [OrphanCandidate] = []
        var lines: [String] = []
        var busy = 0, reasons = [String: Int]()
        // Children precede their parents. One opaque or in-use descendant
        // blocks every enclosing directory but not a safe sibling.
        var blocked = Set<String>()
        var required: [String: [String]] = [:]
        var residual: [String: [OrphanEntry]] = [:]
        for path in tree.entries.keys.sorted(by: >) where path != tree.root {
            guard let entry = tree.entries[path] else { continue }
            let parent = parentPath(path)
            let reference = index.status(entry)
            let reason = reference ?? entry.reason
            if reason != nil || blocked.contains(path) || entry.kind == .protected {
                blocked.insert(parent)
                if reason != nil || entry.kind != .folder {
                    let inUse = index.isCurrent(entry)
                    let state = inUse ? ui("使用中") : ui("判定保留")
                    if inUse { busy += 1 } else { reasons[reason ?? ui("保護対象"), default: 0] += 1 }
                    let ids = index.ids(entry)
                    lines.append("KEEP [\(state)] \(orphanDisplay(path)) \(ids.isEmpty ? "" : "ID=" + orphanDisplay(ids)) \(orphanDisplay(reason ?? ui("保護対象")))")
                }
                continue
            }
            switch entry.kind {
            case .audio:
                candidates.append(OrphanCandidate(item: entry, requires: [], contents: []))
                required[parent, default: []].append(path)
            case .folder:
                let audio = required[path] ?? []
                let extras = residual[path] ?? []
                candidates.append(OrphanCandidate(item: entry, requires: audio.sorted(), contents: extras.sorted { $0.path < $1.path }))
                required[parent, default: []] += audio
                residual[parent, default: []] += [entry] + extras
            case .sidecar: residual[parent, default: []].append(entry)
            case .protected: break
            }
        }
        self.candidates = candidates.sorted {
            if $0.isFolder != $1.isFolder { return !$0.isFolder }
            return $0.path < $1.path
        }
        keepLines = lines
        self.busy = busy
        heldReasons = reasons
    }

    func describeCandidates(_ output: (String) -> Void) {
        for (i, candidate) in candidates.enumerated() {
            output("\(i+1) \(candidate.description)")
            candidate.describeContents(output)
        }
    }
}
