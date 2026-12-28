import Foundation

// Presentation only. The protection index, candidate order and operation plan
// are already fixed. Never derive a decision from a formatted line.
private enum ReviewGroup: String, CaseIterable {
    case playlist = "Playlist-only references (related audio kept)"
    case live = "Check Music locations including outside the root (related audio kept)"
    case inside = "API only, inside root (see numbered candidates)"
    case outside = "API only, outside cleanup scope"
    case unknown = "API only, unknown location and scope"
    case mixed = "API only, mixed or incomplete locations (check each source)"
    case apiCloud = "API only, cloud references with unknown scope"
    case cloud = "Unknown cloud location only (no deletion or damage implied)"
    case cloudPlaylist = "Playlist-only cloud reference (unknown location, kept)"
}

private struct ReferenceReview {
    let index: OrphanIndex
    let root: String

    func inside(_ path: String) -> Bool? {
        guard let resolved = index.canonicalLocations[path] else { return nil }
        return resolved == root || resolved.hasPrefix(root + "/")
    }

    func group(_ id: String, _ rows: [OrphanReference]) -> ReviewGroup? {
        let cloudOnly = rows.allSatisfy { $0.path == nil && $0.cloud }
        if index.onlyAPI.contains(id) {
            let locations = Set(rows.compactMap { $0.path.flatMap(inside) })
            guard let withinRoot = locations.first else { return cloudOnly ? .apiCloud : .unknown }
            if locations.count > 1 || index.unresolved.contains(id) { return .mixed }
            return withinRoot ? .inside : .outside
        }
        let onlyList = index.playlistOnly.contains(id)
        if cloudOnly {
            return onlyList ? .cloudPlaylist : .cloud
        }
        if onlyList { return .playlist }
        if index.differences.contains(id) || index.unresolved.contains(id) ||
            rows.contains(where: { $0.path.map { index.offline.contains($0) || index.missing.contains($0) } == true }) {
            return .live
        }
        return nil
    }

    func location(_ row: OrphanReference) -> String {
        var status = [String]()
        if let path = row.path {
            status.append(inside(path).map { $0 ? "Inside root" : "Outside root" } ?? "Unknown location")
            if index.conflictingAPI.contains(row.id) { status.append("Mixed or unknown locations, on hold") }
            if index.offline.contains(path) { status.append("Volume offline, on hold") }
            else if index.missing.contains(path) { status.append("Missing target") }
            else if index.inUse.contains(path) { status.append("In use") }
        } else { status.append(row.cloud ? "Unknown cloud location, on hold" : "Unknown location, on hold") }
        return status.joined(separator: " / ")
    }

    func detail(_ row: OrphanReference) -> String {
        var states = [String]()
        if index.onlyAPI.contains(row.id) { states.append("API only") }
        if index.playlistOnly.contains(row.id) { states.append("Music playlist only, kept") }
        if index.differences.contains(row.id) { states.append("Location mismatch, on hold") }
        states.append(location(row))
        let metadata = "ID=\(orphanDisplay(row.id)) title=\(orphanDisplay(row.title)) album=\(orphanDisplay(row.album)) Disc=\(row.disc) Track=\(row.track)"
        return "REF [\(states.joined(separator: " / "))] \(row.origin) \(metadata) location=\(row.path.map(orphanDisplay) ?? "unknown")"
    }

    // Give each origin and each distinct location a chance before displaying
    // repeated memberships. The log retains every occurrence in source order.
    func examples(_ rows: [OrphanReference], limit: Int) -> [String] {
        var chosen = [OrphanReference]()
        var seen = Set<OrphanReference>()
        func add(_ row: OrphanReference?) {
            if let row, seen.insert(row).inserted { chosen.append(row) }
        }
        add(rows.first { $0.music && $0.playlistID == nil })
        add(rows.first { $0.music && $0.playlistID != nil })
        add(rows.first { !$0.music && $0.playlistID == nil })
        add(rows.first { !$0.music && $0.playlistID != nil })
        var paths = Set(chosen.map(\.path))
        for row in rows where paths.insert(row.path).inserted { add(row) }
        for row in rows { add(row) }
        guard let first = chosen.first else { return [] }
        var issues = [String]()
        if index.differences.contains(first.id) { issues.append("Location mismatch") }
        if rows.contains(where: { $0.path.map(index.missing.contains) == true }) { issues.append("Missing target") }
        if rows.contains(where: { $0.path.map(index.offline.contains) == true }) { issues.append("Volume offline") }
        if index.unresolved.contains(first.id) { issues.append("Location unknown") }
        let flags = issues.isEmpty ? "" : " [\(issues.joined(separator: " / "))]"
        var result = ["  ID=\(orphanDisplay(first.id)) title=\(orphanDisplay(first.title))\(flags)"]
        for row in chosen.prefix(limit) {
            result.append("    \(row.origin) [\(location(row))] location=\(row.path.map(orphanDisplay) ?? "unknown")")
        }
        let omitted = rows.count - min(limit, chosen.count)
        if omitted > 0 { result.append("    References omitted including duplicates \(omitted) (see detailed log)") }
        return result
    }
}

struct OrphanReport {
    let summary: [String]
    let review: [String]
    let choices: [String]
    let details: [String]

    init(_ diagnosis: OrphanDiagnosis) {
        let index = diagnosis.index, rows = diagnosis.snapshot.references
        let root = diagnosis.tree.root
        let audio = diagnosis.candidates.filter { !$0.isFolder }.count
        let held = diagnosis.heldReasons.values.reduce(0, +)
        summary = [
            "INFO Root \(orphanDisplay(root)) / limited to the library checked this time.",
            "SUMMARY Overlapping track ID counts. Music \(index.currentIDs.count) (playlist only \(index.playlistOnly.count)) / API only \(index.onlyAPI.count) / unknown location \(index.unresolved.count) / location mismatch \(index.differences.count)",
            "SUMMARY Missing paths \(index.missing.count) / offline paths \(index.offline.count)",
            "SUMMARY Scanned items in use \(diagnosis.busy) / on hold \(held)",
            "SUMMARY Unreferenced audio files \(audio) / folders including conditional candidates \(diagnosis.candidates.count - audio)"
        ]
        let lookup = ReferenceReview(index: index, root: root)
        let byID = Dictionary(grouping: rows, by: \.id)
        var sections = [ReviewGroup: [String]]()
        for (id, items) in byID {
            if let group = lookup.group(id, items) { sections[group, default: []].append(id) }
        }
        var overview = [String]()
        for (reason, count) in diagnosis.heldReasons.sorted(by: { $0.key < $1.key }) {
            overview.append("  On hold \(count)  \(orphanDisplay(reason))")
        }
        let limit = 5
        for group in ReviewGroup.allCases {
            guard let ids = sections[group] else { continue }
            overview.append("INFO \(group.rawValue) / track IDs \(ids.count)")
            if group == .cloud || group == .cloudPlaylist || group == .apiCloud { continue }
            // Prefer conflicts and ordinary local audio over packages and
            // unknown locations. Never reorder the list used for selection.
            var priority = [String: Int]()
            for id in ids {
                if index.differences.contains(id) { priority[id] = 3 }
                else if byID[id]!.contains(where: { $0.path.map(index.missing.contains) == true }) { priority[id] = 2 }
                else if byID[id]!.contains(where: { row in
                    guard let path = row.path, let key = index.canonicalLocations[path] else { return false }
                    return diagnosis.tree.entries[key]?.kind == .audio
                }) { priority[id] = 1 }
            }
            if group == .playlist {
                var counts = [String: Set<String>]()
                var labels = [String: String]()
                for id in ids {
                    for row in byID[id]! where row.music {
                        guard let list = row.playlistID else { continue }
                        labels[list] = row.origin
                        counts[list, default: []].insert(id)
                    }
                }
                let lists = counts.sorted { $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count }
                for (list, members) in lists.prefix(limit) { overview.append("  Kept by \(labels[list]!) / track IDs \(members.count)") }
                if lists.count > limit { overview.append("  More playlists omitted \(lists.count - limit) (see detailed log)") }
            }
            let ordered = ids.sorted { a, b in
                let left = priority[a] ?? 0, right = priority[b] ?? 0
                if left != right { return left > right }
                return a < b
            }
            for id in ordered.prefix(limit) { overview += lookup.examples(byID[id]!, limit: limit) }
            if ids.count > limit { overview.append("  More track IDs omitted \(ids.count - limit) (see detailed log)") }
        }
        review = overview
        var candidates = [String]()
        diagnosis.describeCandidates { candidates.append($0) }
        choices = candidates
        var log = summary
        for row in rows { log.append(lookup.detail(row)) }
        log += diagnosis.keepLines
        log += candidates
        details = log
    }
}


extension OrphanDiagnosis {
    // Keep errors distinct from a successful empty scan. Record a failed
    // attempt when possible, without performing a second library query.
    static func read(path: String, logs: URL, metrics: OrphanMetrics = OrphanMetrics(),
                     progress: (String) -> Void = { _ in },
                     load: (() throws -> OrphanSnapshot)? = nil) throws -> OrphanDiagnosis {
        var mediaRoot: String?
        do {
            let snapshot = try load?() ?? OrphanReferences.load(metrics: metrics, progress: progress)
            mediaRoot = snapshot.mediaRoot
            progress("INFO Scanning files and folders.")
            let tree = try metrics.measure("scan") { try OrphanTree.scan(path, mediaRoot: snapshot.mediaRoot) }
            progress("INFO Checking file usage.")
            return try OrphanDiagnosis(tree, snapshot, metrics: metrics)
        } catch {
            let failure = error.localizedDescription
            let lines = ["INFO Target \(orphanDisplay(path))", "ERROR \(orphanDisplay(failure))"] + metrics.lines
            let record: URL
            do {
                record = try OrphanDiagnosticLog.save(directory: logs, root: path, mediaRoot: mediaRoot,
                                                      lines: lines, completed: false)
            } catch { throw OrphanError("\(failure) / \(error.localizedDescription)") }
            throw OrphanError("\(failure) / incomplete diagnostic log \(record.path)")
        }
    }

    // Commit and verify the full diagnostic before showing results or asking
    // for authorization. The journal for a confirmed move is a separate file.
    func present(logs: URL, trash: Bool, batch: Bool = false, metrics: OrphanMetrics? = nil,
                 read: (String) -> String?, output: (String) -> Void) throws -> OrphanPlan? {
        let report = OrphanReport(self)
        var lines = report.details
        if let metrics { lines.insert(contentsOf: metrics.lines, at: report.summary.count) }
        let file = try OrphanDiagnosticLog.save(directory: logs, root: tree.root,
                                                mediaRoot: snapshot.mediaRoot, lines: lines)
        report.summary.forEach(output)
        output("INFO Detailed diagnostic log \(orphanDisplay(file.path))")
        report.review.forEach(output)
        if !report.choices.isEmpty {
            output("INFO All cleanup candidates")
            report.choices.forEach(output)
        }
        guard trash, !candidates.isEmpty else { return nil }
        let prompt = "Move which candidates? (1–\(candidates.count) / a all / Enter cancel)>"
        while true {
            let plan: OrphanPlan
            do {
                plan = try OrphanPlan(self, selection: read(prompt))
            } catch let error as OrphanPlan.InvalidSelection {
                let example = candidates.count >= 5 ? "1,3-5" : "1"
                output("Invalid input. \(error.reason) (example \(example) / a or all selects everything)")
                continue
            }
            switch plan.confirm(read, output: output, batch: batch) {
            case .approved: return plan
            case .reselect: continue
            case .cancelled:
                output("ABORT No items moved.")
                return nil
            }
        }
    }
}
