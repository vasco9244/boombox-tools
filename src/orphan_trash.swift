import Foundation
import Darwin

struct OrphanPlan {
    let diagnosis: OrphanDiagnosis
    let units: [OrphanCandidate]
    let omitted: [OrphanCandidate]

    struct InvalidSelection: Error { let reason: String }
    enum Confirmation { case approved, reselect, cancelled }

    // In canonical mode Ctrl-D can deliver a partial line. A buffered reader
    // can append a later Enter to that fragment. Accept only one LF-ended read.
    static func readTerminalLine(from fd: Int32) -> String? {
        var bytes = [UInt8](repeating: 0, count: Int(MAX_CANON) + 1)
        let count = Darwin.read(fd, &bytes, bytes.count)
        guard count > 0, bytes[count - 1] == 0x0A else { return nil }
        return String(decoding: bytes.prefix(count - 1), as: UTF8.self)
    }

    // Limit width conversion to the input alphabet. In particular, a broad
    // Unicode compatibility fold could turn other symbols into valid commands.
    private static func response(_ input: String?) -> String? {
        guard let input else { return nil }
        var token = ""
        for scalar in input.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars {
            switch scalar.value {
            case 0xFF10...0xFF19, 0xFF21...0xFF3A, 0xFF41...0xFF5A, 0xFF0C, 0xFF0D:
                token.unicodeScalars.append(Unicode.Scalar(scalar.value - 0xFEE0)!)
            default:
                token.unicodeScalars.append(scalar)
            }
        }
        let answer = token.lowercased()
        return ["", "n", "no", "cancel"].contains(answer) ? nil : answer
    }

    static func numbers(_ input: String?, count: Int) throws -> Set<Int> {
        guard let line = response(input) else { return [] }
        if line == "a" || line == "all" { return Set(0..<count) }
        var result = Set<Int>()
        func ordinal(_ raw: Substring) throws -> Int {
            let digits = raw.trimmingCharacters(in: .whitespaces)
            guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else {
                throw InvalidSelection(reason: ui("候補番号を数字で指定してください。"))
            }
            guard let value = Int(digits), value > 0, value <= count else {
                throw InvalidSelection(reason: ui("候補番号は1〜\(count)の範囲で指定してください。"))
            }
            return value - 1
        }
        for token in line.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = token.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count <= 2 else {
                throw InvalidSelection(reason: ui("範囲ごとにハイフンを1つ使ってください。"))
            }
            let first = try ordinal(parts[0])
            let last = parts.count == 2 ? try ordinal(parts[1]) : first
            guard first <= last else { throw InvalidSelection(reason: ui("範囲は小さい番号から指定してください。")) }
            result.formUnion(first...last)
        }
        return result
    }

    init(_ diagnosis: OrphanDiagnosis, selection: String?) throws {
        self.diagnosis = diagnosis
        let list = diagnosis.candidates
        let chosen = try Self.numbers(selection, count: list.count).sorted().map { list[$0] }
        let songs = chosen.filter { !$0.isFolder }
        let paths = Set(songs.map(\.path))
        let folders = chosen.filter(\.isFolder)
        omitted = folders.filter { !paths.isSuperset(of: $0.requires) }
        let eligible = folders.filter { paths.isSuperset(of: $0.requires) }
        let ancestors = Set(eligible.map(\.path))
        units = songs + eligible.filter { item in
            var path = (item.path as NSString).deletingLastPathComponent
            while path != "/" && !path.isEmpty {
                if ancestors.contains(path) { return false }
                path = (path as NSString).deletingLastPathComponent
            }
            return true
        }
    }

    func confirm(_ read: (String) -> String?, output: (String) -> Void, batch: Bool = false) -> Confirmation {
        for unit in omitted { output(ui("KEEP 音源が未選択のため保持 \(orphanDisplay(unit.path))")) }
        guard !units.isEmpty else {
            if omitted.isEmpty { return .cancelled }
            output(ui("移動できる項目がありません。必要な音源も選ぶか、別の候補を選んでください。"))
            return .reselect
        }
        for unit in units {
            output(ui("TRASH予定 \(unit.description)"))
            unit.describeContents(output)
        }
        let folders = units.filter(\.isFolder).count
        output(ui("確認 音源 \(units.count - folders)件 / フォルダ \(folders)件 / 付随ファイル \(units.reduce(0) { $0 + $1.extras })件 / 合計 \(units.reduce(0) { $0 + $1.bytes }) bytes"))
        if batch {
            output(ui("INFO 一括処理中はMusicや外部アプリで曲やプレイリストの登録・編集を行わないでください。"))
            output(ui("INFO 通常の --trash と異なり、全参照の照合は移動前後の2回です。途中の新しい参照を移動前に検出できないことがあります。自動復元はしません。"))
        }
        while let answer = Self.response(read(ui("実行しますか？（y:実行 / b:選び直す / Enter:中止）>"))) {
            switch answer {
            case "y", "yes", "trash": return .approved
            case "b": return .reselect
            default: output(ui("入力を確認してください。実行は y、選び直しは b、中止は Enter です。"))
            }
        }
        return .cancelled
    }
}

// Append and synchronize in order. A pending intent with no final event is
// explicitly indeterminate after a power loss, never an instruction to retry.
final class OrphanJournal {
    let file: URL
    private let stream: FileHandle
    private let encoder = JSONEncoder()

    init(directory: URL, plan: OrphanPlan, batch: Bool) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              MusicImport.canonical(directory).path == directory.path else {
            throw OrphanError(ui("処理記録には所有者専用の通常ディレクトリが必要です"))
        }
        let run = UUID().uuidString
        file = directory.appendingPathComponent("trash-\(run).jsonl")
        let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw OrphanError(ui("処理記録を新規作成できません")) }
        stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        struct Intent: Encodable {
            let run: String, date: Date, root: String, libraryID: String, mediaRoot: String
            let sources = ["iTunesLibrary", "iTunesLibrary.playlists", "Music", "Music.playlists", "filesystem"]
            let batch: Bool
            let apiOnlyIDs: [String]
            let pending: [OrphanCandidate]
            let parents: [OrphanEntry]
            let kept: [String]
        }
        let d = plan.diagnosis
        var parents = Set([d.tree.root])
        for unit in plan.units { parents.insert((unit.path as NSString).deletingLastPathComponent) }
        try write(Intent(run: run, date: Date(), root: d.tree.root, libraryID: d.snapshot.libraryID, mediaRoot: d.snapshot.mediaRoot,
                         batch: batch, apiOnlyIDs: d.index.onlyAPI.sorted(), pending: plan.units,
                         parents: parents.sorted().compactMap { d.tree.entries[$0] }, kept: plan.omitted.map(\.path)))
    }

    private func write<T: Encodable>(_ record: T) throws {
        var opened = stat(), linked = stat()
        guard fstat(stream.fileDescriptor, &opened) == 0, lstat(file.path, &linked) == 0,
              opened.st_dev == linked.st_dev, opened.st_ino == linked.st_ino, opened.st_nlink == 1 else {
            throw OrphanError(ui("処理記録の入れ替わりを検出しました"))
        }
        var data = try encoder.encode(record)
        data.append(10)
        try stream.write(contentsOf: data)
        try stream.synchronize()
    }

    func append(_ event: OrphanEvent) throws { try write(event) }
}

struct OrphanEvent: Codable {
    enum Status: String, Codable { case moving, moved, kept, failed, pending, unverified, checked }
    var date = Date()
    let status: Status
    let path: String
    var destination: URL? = nil
    var message: String = ""
    var timings: [String: OrphanMetrics.Sample]? = nil
}

struct OrphanExecution {
    let support: URL
    let logs: URL
    var load: (() throws -> OrphanSnapshot)?
    var recheck: ((OrphanSnapshot) throws -> Void)?
    var trash: (URL) throws -> URL? = { source in
        var target: NSURL?
        try FileManager.default.trashItem(at: source, resultingItemURL: &target)
        return target as URL?
    }
    var cancelled: () -> Bool = { false }
    var output: (String) -> Void = { print($0) }
    var record: (OrphanJournal, OrphanEvent) throws -> Void = { journal, event in try journal.append(event) }

    var batch = false

    func run(_ plan: OrphanPlan) throws -> Int32 {
        guard !plan.units.isEmpty else { return 0 }
        let start = OrphanMetrics.now
        output(ui("INFO ゴミ箱への移動を準備しています（全\(plan.units.count)件）"))
        return try MusicImport.withLock(support) {
            try MusicImport.withLock(support.appendingPathComponent("import-ytdlp")) {
                try locked(plan, start: start)
            }
        }
    }

    private func locked(_ plan: OrphanPlan, start: Double) throws -> Int32 {
        let metrics = OrphanMetrics()
        let original = plan.diagnosis
        let journal = try metrics.measure("journal") { try OrphanJournal(directory: logs, plan: plan, batch: batch) }
        output(ui("INFO 処理記録 \(orphanDisplay(journal.file.path))"))
        var moved = Set<String>()
        var statuses: [String: OrphanEvent.Status] = [:]
        // Keep the confirmed destination and pre-move evidence for the
        // independent end check and manual recovery, even if a write fails.
        var receipts: [(source: String, destination: URL, before: [String: OrphanEntry])] = []
        var failed = false
        var problem: String?
        var recordingError = false
        func log(_ event: OrphanEvent) throws {
            do { try metrics.measure("journal") { try record(journal, event) } }
            catch {
                recordingError = true
                throw OrphanError(ui("記録失敗。最終記録とゴミ箱を確認してください。\(event.status.rawValue) \(event.path) → \(event.destination?.absoluteString ?? ui("未確認")) / \(error.localizedDescription)"))
            }
        }
        func checkedSnapshot() throws -> OrphanSnapshot {
            let now = try load?() ?? OrphanReferences.load(metrics: metrics, progress: output)
            guard now.libraryID == original.snapshot.libraryID, now.mediaRoot == original.snapshot.mediaRoot else {
                throw OrphanError(ui("ライブラリまたはメディアフォルダが変更されました"))
            }
            return now
        }
        var progress = ""
        func keep(_ unit: OrphanCandidate, _ why: String) throws {
            statuses[unit.path] = .kept
            try log(OrphanEvent(status: .kept, path: unit.path, message: why))
            output("KEEP \(progress) \(orphanDisplay(unit.path)) \(orphanDisplay(why))")
        }

        do {
            let current = try checkedSnapshot()
            let prepared = try metrics.measure("prepareIndex") { try OrphanIndex.Prepared(current, observeBindings: batch) }
            func reason(_ unit: OrphanCandidate, in index: OrphanIndex) -> String? {
                index.status(unit.item) ?? unit.contents.lazy.compactMap { index.status($0) }.first
            }

            // Classify every approved unit before moving anything. The loop
            // below only consults these decisions, dependencies and local files.
            let initial = batch ? try metrics.measure("index") { try OrphanIndex(prepared) } : nil
            var holds: [String: String] = [:]
            if let initial {
                output(ui("INFO 一括処理の全候補を最新の参照と照合しています"))
                metrics.measure("batchPlan") {
                    for unit in plan.units {
                        if let why = reason(unit, in: initial) { holds[unit.path] = why }
                    }
                }
            }
            output(ui("INFO ゴミ箱への移動を開始します（全\(plan.units.count)件）"))
            var notice = -Double.infinity
            for (i, unit) in plan.units.enumerated() {
                let path = unit.path
                if cancelled() { break }
                progress = "[\(i + 1)/\(plan.units.count)]"
                if !moved.isSuperset(of: unit.requires) {
                    try keep(unit, ui("必要な音源が移動済みではありません"))
                    continue
                }
                if !batch && OrphanMetrics.now - notice >= 10000 {
                    output(ui("INFO \(progress) Musicの最新の参照とファイルの使用状況を確認しています"))
                    notice = OrphanMetrics.now
                }
                let hold = try metrics.measure("preMove") { () throws -> String? in
                    if batch { return holds[path] }
                    if let recheck { try recheck(current) }
                    else { try OrphanReferences.recheck(current, metrics: metrics) }
                    // A live file can be replaced without changing its Music URL.
                    let index = try metrics.measure("index") { try OrphanIndex(prepared) }
                    return reason(unit, in: index)
                }
                if cancelled() { break }
                if let hold {
                    try keep(unit, hold)
                    continue
                }
                try log(OrphanEvent(status: .moving, path: path))
                let before: [String: OrphanEntry]
                do { before = try metrics.measure("validate") { try original.tree.validate(path, moved: moved) } }
                catch { try keep(unit, error.localizedDescription); continue }
                if cancelled() { break }
                let target: URL?
                do { target = try metrics.measure("trash") { try trash(URL(fileURLWithPath: path, isDirectory: unit.isFolder)) } }
                catch {
                    failed = true
                    statuses[path] = .failed
                    try log(OrphanEvent(status: .failed, path: path, message: error.localizedDescription))
                    output(ui("ERROR \(progress) 移動失敗 \(orphanDisplay(path)) \(orphanDisplay(error.localizedDescription))"))
                    var remaining = stat()
                    if lstat(path, &remaining) != 0 { throw OrphanError(ui("移動元を再確認できないため中止しました")) }
                    continue
                }
                let destination: URL
                do {
                    guard let target else { throw OrphanError(ui("移動先URLを取得できません")) }
                    try metrics.measure("verifyMove") { try original.tree.verifyMove(path, destination: target, before: before) }
                    destination = target
                } catch {
                    statuses[path] = .unverified
                    if batch {
                        output(ui("ERROR 復旧確認 結果未確認の移動元 \(orphanDisplay(path)) → 移動先 \(orphanDisplay(target?.path ?? ui("未確認")))"))
                    }
                    try log(OrphanEvent(status: .unverified, path: path, destination: target, message: error.localizedDescription))
                    throw OrphanError(ui("移動結果を確認できません。ゴミ箱と処理記録を確認してください。\(error.localizedDescription)"))
                }
                statuses[path] = .moved
                moved.insert(path)
                if batch { receipts.append((path, destination, before)) }
                try log(OrphanEvent(status: .moved, path: path, destination: destination))
                output("MOVED \(progress) \(orphanDisplay(path)) → \(orphanDisplay(destination.path))")
            }
            progress = ""
            if !cancelled() {
                output(ui("INFO 移動後の参照状態を確認しています"))
                let checkStart = OrphanMetrics.now
                defer { metrics.add("postMove", OrphanMetrics.now - checkStart) }
                let after = try checkedSnapshot()
                let final = try metrics.measure("index") { try OrphanIndex(after, describe: false, observeBindings: batch) }
                let remaining = final.onlyAPI.sorted().joined(separator: ",")
                let changed = plan.units.contains { unit in
                    moved.contains(unit.path) && (final.status(unit.item) != nil || unit.contents.contains { final.status($0) != nil })
                }
                if let initial {
                    guard !changed else { throw OrphanError(ui("一括処理で移動した対象に新しい参照が見つかりました")) }
                    try OrphanReferences.validateBatch(current, after, moved: moved, onlyAPI: initial.onlyAPI)
                    try initial.validateBindings(against: final)
                    try original.tree.validateRoot()
                    for receipt in receipts {
                        if cancelled() { throw OrphanError(ui("移動後の検証を中断しました")) }
                        try original.tree.verifyMove(receipt.source, destination: receipt.destination, before: receipt.before)
                    }
                }
                if batch && cancelled() { throw OrphanError(ui("移動後の検証を中断しました")) }
                let result = ui("現在のMusic参照ID \(final.currentIDs.count) / API側だけに残るID \(final.onlyAPI.count)件 \(remaining)")
                try log(OrphanEvent(status: .checked, path: original.tree.root, message: result))
                output(ui("INFO 再照合 \(result)（実ファイルの整理によりDBを修復することはありません）"))
                if changed { throw OrphanError(ui("移動対象に新しい参照が見つかりました。ゴミ箱と処理記録を確認してください")) }
            }
        } catch {
            failed = true
            problem = error.localizedDescription
            output("ERROR \(progress.isEmpty ? "" : progress + " ")\(orphanDisplay(error.localizedDescription))")
        }

        let pending = plan.units.filter { statuses[$0.path] == nil }
        if !recordingError {
            do {
                for item in pending {
                    try log(OrphanEvent(status: .pending, path: item.path, message: cancelled() ? ui("中断") : ui("照合・処理の中止")))
                }
            } catch {
                failed = true
                output("ERROR \(orphanDisplay(error.localizedDescription))")
            }
        }
        for folder in [false, true] {
            let units = plan.units.filter { $0.isFolder == folder }
            func count(_ status: OrphanEvent.Status) -> Int { units.filter { (statuses[$0.path] ?? .pending) == status }.count }
            let held = count(.kept) + (folder ? plan.omitted.count : 0)
            output(ui("SUMMARY \(folder ? ui("フォルダ") : ui("音源")) 移動済み \(count(.moved)) / 保持 \(held) / 未処理 \(count(.pending)) / 失敗 \(count(.failed)) / 結果未確認 \(count(.unverified))"))
        }
        let done = plan.units.filter { moved.contains($0.path) }
        let extras = done.reduce(0) { $0 + $1.extras }
        let bytes = done.reduce(Int64(0)) { $0 + $1.bytes }
        var batchResult: String {
            guard batch else { return "" }
            return ui(" / 一括処理 ") + (cancelled() ? ui("中断") : failed ? ui("異常あり") : ui("照合完了"))
        }
        let summary = ui("付随ファイル \(extras)件 / ゴミ箱へ移動 \(bytes) bytes / 記録 \(orphanDisplay(journal.file.path))")
        let elapsed = OrphanMetrics.now - start
        metrics.add("approved", elapsed)
        if !recordingError {
            let message = summary + batchResult + (problem.map { " / " + $0 } ?? "")
            do { try log(OrphanEvent(status: .checked, path: original.tree.root, message: message, timings: metrics.samples)) }
            catch { failed = true; output("ERROR \(orphanDisplay(error.localizedDescription))") }
        }
        output("SUMMARY \(summary)\(batchResult)")
        output(ui("SUMMARY 承認後の処理時間 ") + String(format: ui("%.2f秒"), (OrphanMetrics.now - start) / 1000))
        if batch && (failed || cancelled()) && !receipts.isEmpty {
            output(ui("INFO 復旧確認のため処理記録とゴミ箱を確認してください。自動復元は行いません。"))
            for receipt in receipts {
                output(ui("INFO 復旧確認 移動元 \(orphanDisplay(receipt.source)) → 移動先 \(orphanDisplay(receipt.destination.path))"))
            }
        }
        if cancelled() { output(ui("ABORT 中断しました")); return 130 }
        return failed ? 1 : 0
    }
}
