import Foundation

// Presentation only. The protection index, candidate order and operation plan
// are already fixed. Never derive a decision from a formatted line.
private enum ReviewGroup: String, CaseIterable {
    case playlist = "Music本体になくプレイリストだけに残る参照（関連する音源を保持）"
    case live = "Music参照の位置を要確認（ルート外を含む・関連する音源を保持）"
    case inside = "API側のみ・対象ルート内（整理の可否は番号付き候補で確認）"
    case outside = "API側のみ・対象ルート外（今回の整理範囲外）"
    case unknown = "API側のみ・場所不明（ルート内外は未確定）"
    case mixed = "API側のみ・ルート内外の混在または一部不明（参照元ごとに確認）"
    case apiCloud = "API側のみ・場所不明（クラウド参照のみ・ルート内外は未確定）"
    case cloud = "クラウドの位置のみ不明（破損や削除の判断はしません）"
    case cloudPlaylist = "プレイリストだけに残るクラウド参照（位置不明・保持）"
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
            status.append(inside(path).map { $0 ? ui("対象ルート内") : ui("対象ルート外") } ?? ui("場所不明"))
            if index.conflictingAPI.contains(row.id) { status.append(ui("複数の位置または一部不明・判定保留")) }
            if index.offline.contains(path) { status.append(ui("媒体未接続・判定保留")) }
            else if index.missing.contains(path) { status.append(ui("参照先不在")) }
            else if index.inUse.contains(path) { status.append(ui("使用中")) }
        } else { status.append(row.cloud ? ui("クラウド位置不明・判定保留") : ui("位置不明・判定保留")) }
        return status.joined(separator: " / ")
    }

    func detail(_ row: OrphanReference) -> String {
        var states = [String]()
        if index.onlyAPI.contains(row.id) { states.append(ui("API側のみ")) }
        if index.playlistOnly.contains(row.id) { states.append(ui("Musicプレイリストのみ・保持")) }
        if index.differences.contains(row.id) { states.append(ui("位置不一致・判定保留")) }
        states.append(location(row))
        let metadata = ui("ID=\(orphanDisplay(row.id)) 曲名=\(orphanDisplay(row.title)) アルバム=\(orphanDisplay(row.album)) Disc=\(row.disc) Track=\(row.track)")
        return ui("REF [\(states.joined(separator: " / "))] \(row.origin) \(metadata) 場所=\(row.path.map(orphanDisplay) ?? ui("不明"))")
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
        if index.differences.contains(first.id) { issues.append(ui("位置不一致")) }
        if rows.contains(where: { $0.path.map(index.missing.contains) == true }) { issues.append(ui("参照先不在")) }
        if rows.contains(where: { $0.path.map(index.offline.contains) == true }) { issues.append(ui("媒体未接続")) }
        if index.unresolved.contains(first.id) { issues.append(ui("位置不明")) }
        let flags = issues.isEmpty ? "" : " [\(issues.joined(separator: " / "))]"
        var result = [ui("  ID=\(orphanDisplay(first.id)) 曲名=\(orphanDisplay(first.title))\(flags)")]
        for row in chosen.prefix(limit) {
            result.append(ui("    \(row.origin) [\(location(row))] 場所=\(row.path.map(orphanDisplay) ?? ui("不明"))"))
        }
        let omitted = rows.count - min(limit, chosen.count)
        if omitted > 0 { result.append(ui("    参照 \(omitted)件省略（重複を含む・詳細診断ログ参照）")) }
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
            ui("INFO 対象 \(orphanDisplay(root)) / 今回確認したライブラリに限った診断です。"),
            ui("SUMMARY 曲ID別（項目間の重複あり） Music参照 \(index.currentIDs.count)（うちプレイリストのみ \(index.playlistOnly.count)） / API側のみ \(index.onlyAPI.count) / 位置不明 \(index.unresolved.count) / 位置不一致 \(index.differences.count)"),
            ui("SUMMARY 参照先不在 \(index.missing.count)パス / 媒体未接続 \(index.offline.count)パス"),
            ui("SUMMARY 走査項目 使用中 \(diagnosis.busy)件 / 判定保留 \(held)件"),
            ui("SUMMARY 整理候補 未参照音源 \(audio)ファイル / フォルダ \(diagnosis.candidates.count - audio)件（条件付き含む）")
        ]
        let lookup = ReferenceReview(index: index, root: root)
        let byID = Dictionary(grouping: rows, by: \.id)
        var sections = [ReviewGroup: [String]]()
        for (id, items) in byID {
            if let group = lookup.group(id, items) { sections[group, default: []].append(id) }
        }
        var overview = [String]()
        for (reason, count) in diagnosis.heldReasons.sorted(by: { $0.key < $1.key }) {
            overview.append(ui("  保留 \(count)件  \(orphanDisplay(reason))"))
        }
        let limit = 5
        for group in ReviewGroup.allCases {
            guard let ids = sections[group] else { continue }
            overview.append(ui("INFO \(ui(UIMessage(stringLiteral:group.rawValue))) \(ids.count)曲ID"))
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
                for (list, members) in lists.prefix(limit) { overview.append(ui("  保持元 \(labels[list]!) \(members.count)曲ID")) }
                if lists.count > limit { overview.append(ui("  ほか \(lists.count - limit)プレイリスト省略（詳細診断ログ参照）")) }
            }
            let ordered = ids.sorted { a, b in
                let left = priority[a] ?? 0, right = priority[b] ?? 0
                if left != right { return left > right }
                return a < b
            }
            for id in ordered.prefix(limit) { overview += lookup.examples(byID[id]!, limit: limit) }
            if ids.count > limit { overview.append(ui("  ほか \(ids.count - limit)曲ID省略（詳細診断ログ参照）")) }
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
            progress(ui("INFO ファイルとフォルダを走査しています"))
            let tree = try metrics.measure("scan") { try OrphanTree.scan(path, mediaRoot: snapshot.mediaRoot) }
            progress(ui("INFO ファイルの使用状況を確認しています"))
            return try OrphanDiagnosis(tree, snapshot, metrics: metrics)
        } catch {
            let failure = error.localizedDescription
            let lines = [ui("INFO 対象 \(orphanDisplay(path))"), "ERROR \(orphanDisplay(failure))"] + metrics.lines
            let record: URL
            do {
                record = try OrphanDiagnosticLog.save(directory: logs, root: path, mediaRoot: mediaRoot,
                                                      lines: lines, completed: false)
            } catch { throw OrphanError("\(failure) / \(error.localizedDescription)") }
            throw OrphanError(ui("\(failure) / 未完了の診断ログ \(record.path)"))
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
        output(ui("INFO 詳細診断ログ \(orphanDisplay(file.path))"))
        report.review.forEach(output)
        if !report.choices.isEmpty {
            output(ui("INFO 整理候補（全件）"))
            report.choices.forEach(output)
        }
        guard trash, !candidates.isEmpty else { return nil }
        let prompt = ui("移動する候補（1〜\(candidates.count) / a:すべて / Enter:中止）>")
        while true {
            let plan: OrphanPlan
            do {
                plan = try OrphanPlan(self, selection: read(prompt))
            } catch let error as OrphanPlan.InvalidSelection {
                let example = candidates.count >= 5 ? "1,3-5" : "1"
                output(ui("入力エラー \(error.reason)（例 \(example) / 全候補は a または all）"))
                continue
            }
            switch plan.confirm(read, output: output, batch: batch) {
            case .approved: return plan
            case .reselect: continue
            case .cancelled:
                output(ui("ABORT 移動せずに終了しました"))
                return nil
            }
        }
    }
}
