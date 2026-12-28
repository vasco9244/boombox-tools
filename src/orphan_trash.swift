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
                throw InvalidSelection(reason: "Enter a number.")
            }
            guard let value = Int(digits), value > 0, value <= count else {
                throw InvalidSelection(reason: "Specify numbers from 1 to \(count).")
            }
            return value - 1
        }
        for token in line.split(separator: ",", omittingEmptySubsequences: false) {
            let parts = token.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count <= 2 else {
                throw InvalidSelection(reason: "Use one hyphen per range.")
            }
            let first = try ordinal(parts[0])
            let last = parts.count == 2 ? try ordinal(parts[1]) : first
            guard first <= last else { throw InvalidSelection(reason: "Put the smaller number first.") }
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
        for unit in omitted { output("KEEP Required audio not selected \(orphanDisplay(unit.path))") }
        guard !units.isEmpty else {
            if omitted.isEmpty { return .cancelled }
            output("No movable items. Select the required audio or choose other candidates.")
            return .reselect
        }
        for unit in units {
            output("TRASH planned \(unit.description)")
            unit.describeContents(output)
        }
        let folders = units.filter(\.isFolder).count
        output("Confirm audio \(units.count - folders) / folders \(folders) / other files \(units.reduce(0) { $0 + $1.extras }) / total \(units.reduce(0) { $0 + $1.bytes }) bytes")
        if batch {
            output("INFO Do not add or edit tracks or playlists in Music or other apps during batch operations.")
            output("INFO Batch checks all references twice, before and after moving. New references may go undetected until after a move. No automatic restore.")
        }
        while let answer = Self.response(read("Proceed? (y move / b reselect / Enter cancel)>")) {
            switch answer {
            case "y", "yes", "trash": return .approved
            case "b": return .reselect
            default: output("Enter y to move, b to choose again or Enter to cancel.")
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
            throw OrphanError("Journal requires a private directory.")
        }
        let run = UUID().uuidString
        file = directory.appendingPathComponent("trash-\(run).jsonl")
        let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw OrphanError("Cannot create journal.") }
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
            throw OrphanError("Journal replaced.")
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
        output("INFO Preparing Trash moves (total \(plan.units.count))")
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
        output("INFO Journal \(orphanDisplay(journal.file.path))")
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
                throw OrphanError("Journal failed. Check the last entry and Trash. \(event.status.rawValue) \(event.path) → \(event.destination?.absoluteString ?? "unverified") / \(error.localizedDescription)")
            }
        }
        func checkedSnapshot() throws -> OrphanSnapshot {
            let now = try load?() ?? OrphanReferences.load(metrics: metrics, progress: output)
            guard now.libraryID == original.snapshot.libraryID, now.mediaRoot == original.snapshot.mediaRoot else {
                throw OrphanError("Library or media directory changed.")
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
                output("INFO Checking all batch candidates against current references.")
                metrics.measure("batchPlan") {
                    for unit in plan.units {
                        if let why = reason(unit, in: initial) { holds[unit.path] = why }
                    }
                }
            }
            output("INFO Moving to Trash (total \(plan.units.count))")
            var notice = -Double.infinity
            for (i, unit) in plan.units.enumerated() {
                let path = unit.path
                if cancelled() { break }
                progress = "[\(i + 1)/\(plan.units.count)]"
                if !moved.isSuperset(of: unit.requires) {
                    try keep(unit, "Prerequisite audio has not moved.")
                    continue
                }
                if !batch && OrphanMetrics.now - notice >= 10000 {
                    output("INFO \(progress) Checking current Music references and file usage.")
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
                    output("ERROR \(progress) Move failed \(orphanDisplay(path)) \(orphanDisplay(error.localizedDescription))")
                    var remaining = stat()
                    if lstat(path, &remaining) != 0 { throw OrphanError("Stopped because the source could not be verified.") }
                    continue
                }
                let destination: URL
                do {
                    guard let target else { throw OrphanError("Missing destination URL.") }
                    try metrics.measure("verifyMove") { try original.tree.verifyMove(path, destination: target, before: before) }
                    destination = target
                } catch {
                    statuses[path] = .unverified
                    if batch {
                        output("ERROR Recovery check required. Unverified move \(orphanDisplay(path)) → \(orphanDisplay(target?.path ?? "unverified"))")
                    }
                    try log(OrphanEvent(status: .unverified, path: path, destination: target, message: error.localizedDescription))
                    throw OrphanError("Cannot verify move. Check Trash and journal. \(error.localizedDescription)")
                }
                statuses[path] = .moved
                moved.insert(path)
                if batch { receipts.append((path, destination, before)) }
                try log(OrphanEvent(status: .moved, path: path, destination: destination))
                output("MOVED \(progress) \(orphanDisplay(path)) → \(orphanDisplay(destination.path))")
            }
            progress = ""
            if !cancelled() {
                output("INFO Rechecking references after moves.")
                let checkStart = OrphanMetrics.now
                defer { metrics.add("postMove", OrphanMetrics.now - checkStart) }
                let after = try checkedSnapshot()
                let final = try metrics.measure("index") { try OrphanIndex(after, describe: false, observeBindings: batch) }
                let remaining = final.onlyAPI.sorted().joined(separator: ",")
                let changed = plan.units.contains { unit in
                    moved.contains(unit.path) && (final.status(unit.item) != nil || unit.contents.contains { final.status($0) != nil })
                }
                if let initial {
                    guard !changed else { throw OrphanError("New references to items moved in this batch.") }
                    try OrphanReferences.validateBatch(current, after, moved: moved, onlyAPI: initial.onlyAPI)
                    try initial.validateBindings(against: final)
                    try original.tree.validateRoot()
                    for receipt in receipts {
                        if cancelled() { throw OrphanError("Post-move verification interrupted.") }
                        try original.tree.verifyMove(receipt.source, destination: receipt.destination, before: receipt.before)
                    }
                }
                if batch && cancelled() { throw OrphanError("Post-move verification interrupted.") }
                let result = "Current Music IDs \(final.currentIDs.count) / API-only IDs \(final.onlyAPI.count) \(remaining)"
                try log(OrphanEvent(status: .checked, path: original.tree.root, message: result))
                output("INFO Recheck \(result) (file cleanup does not repair the database)")
                if changed { throw OrphanError("New references to moved items. Check Trash and journal.") }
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
                    try log(OrphanEvent(status: .pending, path: item.path, message: cancelled() ? "Interrupted" : "Stopped during verification or execution"))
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
            output("SUMMARY \(folder ? "Folder" : "Audio") moved \(count(.moved)) / kept \(held) / pending \(count(.pending)) / failed \(count(.failed)) / unverified \(count(.unverified))")
        }
        let done = plan.units.filter { moved.contains($0.path) }
        let extras = done.reduce(0) { $0 + $1.extras }
        let bytes = done.reduce(Int64(0)) { $0 + $1.bytes }
        var batchResult: String {
            guard batch else { return "" }
            return "  / batch " + (cancelled() ? "Interrupted" : failed ? "anomaly" : "verified")
        }
        let summary = "Other files \(extras) / moved to Trash \(bytes) bytes / journal \(orphanDisplay(journal.file.path))"
        let elapsed = OrphanMetrics.now - start
        metrics.add("approved", elapsed)
        if !recordingError {
            let message = summary + batchResult + (problem.map { " / " + $0 } ?? "")
            do { try log(OrphanEvent(status: .checked, path: original.tree.root, message: message, timings: metrics.samples)) }
            catch { failed = true; output("ERROR \(orphanDisplay(error.localizedDescription))") }
        }
        output("SUMMARY \(summary)\(batchResult)")
        output("SUMMARY Time after approval  " + String(format: "%.2f s", (OrphanMetrics.now - start) / 1000))
        if batch && (failed || cancelled()) && !receipts.isEmpty {
            output("INFO Check journal and Trash for recovery. No automatic restore.")
            for receipt in receipts {
                output("INFO Recovery check \(orphanDisplay(receipt.source)) → \(orphanDisplay(receipt.destination.path))")
            }
        }
        if cancelled() { output("ABORT Interrupted."); return 130 }
        return failed ? 1 : 0
    }
}
