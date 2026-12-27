import Foundation
import Darwin

private func check(_ ok: @autoclosure () throws -> Bool, _ line: Int = #line) throws {
    guard try ok() else { throw OrphanError("FAIL tests/test_orphans.swift:\(line)") }
}
private func fails(_ body: () throws -> Void, _ line: Int = #line) throws {
    do { try body() } catch { return }
    throw OrphanError("unexpected success at \(line)")
}

private let fm = FileManager.default
// 10 ms of silence, 8 kHz unsigned mono PCM.
private let wave = Data([
    0x52,0x49,0x46,0x46, 116,0,0,0, 0x57,0x41,0x56,0x45, 0x66,0x6d,0x74,0x20,
    16,0,0,0, 1,0,1,0, 0x40,0x1f,0,0, 0x40,0x1f,0,0, 1,0,8,0,
    0x64,0x61,0x74,0x61, 80,0,0,0
]) + Data(repeating: 128, count: 80)

private func row(_ n: Int, _ path: String?, _ music: Bool, list: Bool = false) -> OrphanReference {
    OrphanReference(id: String(format: "%016llX", UInt64.max - UInt64(n)), title: "曲\n\(n)", album: "Album",
                    disc: 0, track: n, path: path, cloud: path == nil, music: music,
                    playlistID: list ? "FEDCBA9876543210" : nil, playlistName: list ? "一覧\tA" : nil, playlistKind: list ? "user" : nil)
}

private final class Fixture {
    let directory: URL
    let root: URL
    var support: URL { directory.appendingPathComponent("support") }
    var logs: URL { directory.appendingPathComponent("logs") }
    var rows = [OrphanReference]()
    var snapshot: OrphanSnapshot { OrphanSnapshot(references: rows, libraryID: "0000000000000001", mediaRoot: root.path) }
    var messages: [String] = []
    var moves = [String]()
    var operation: OrphanExecution {
        OrphanExecution(support: support, logs: logs, load: { self.snapshot },
            recheck: { _ in }, trash: { source in
                let dest = self.directory.appendingPathComponent(UUID().uuidString)
                try fm.moveItem(at: source, to: dest)
                self.moves.append(source.path)
                return dest
            }, output: { self.messages.append($0) })
    }
    var batchOperation: OrphanExecution {
        var op = operation
        op.batch = true
        op.recheck = { _ in preconditionFailure("unexpected per-item Music query in batch") }
        return op
    }

    init(_ work: URL, anchor: Bool = true, rootName: String = "ルート") throws {
        directory = work.appendingPathComponent(UUID().uuidString)
        root = directory.appendingPathComponent(rootName)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        if anchor {
            let path = directory.appendingPathComponent("anchor.wav")
            try wave.write(to: path)
            rows = [row(0, path.path, false), row(0, path.path, true)]
        }
    }
    func put(_ name: String, _ data: String = "memo") throws -> String {
        let file = root.appendingPathComponent(name)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (file.pathExtension == "wav" ? wave : Data(data.utf8)).write(to: file)
        return file.path
    }
    func diagnose() throws -> OrphanDiagnosis { try OrphanDiagnosis(OrphanTree.scan(root.path), snapshot) }
    func all() throws -> OrphanPlan { try OrphanPlan(diagnose(), selection: "all") }
    func events() throws -> [OrphanEvent] {
        let logs = try fm.contentsOfDirectory(at: self.logs, includingPropertiesForKeys: nil).filter {
            $0.lastPathComponent.hasPrefix("trash-") && $0.pathExtension == "jsonl"
        }
        try check(logs.count == 1)
        let lines = try Data(contentsOf: logs[0]).split(separator: 10)
        let intent = try JSONSerialization.jsonObject(with: Data(lines.first!)) as! [String: Any]
        try check(intent["pending"] != nil && intent["parents"] != nil)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try lines.dropFirst().map { try decoder.decode(OrphanEvent.self, from: Data($0)) }
    }
}

@main struct OrphanTests {
    static func main() throws {
        let work = MusicImport.canonical(URL(fileURLWithPath: CommandLine.arguments[1]))
        if CommandLine.arguments.last == "--real-trash" {
            try realTrash(work)
            return
        }
        try testDiagnosticLog(work)
        try testPresentation(work)
        try testInteraction(work)
        try testTerminalInput(work)
        try testChangesBetweenMoves(work)
        try testBatch(work)
        try testBatchChanges(work)
        try testBatchSymlinkRoutes(work)
        try testRouteFailures(work)
        let f = try Fixture(work, anchor: false)
        var paths = [String]()
        for n in 0..<71 {
            let p = try f.put("混在/\(n).wav")
            paths.append(p)
            f.rows.append(row(n, p, false))
            if n < 68 { f.rows.append(row(n, p, true)) }
        }
        f.rows.append(row(68, paths[68], false, list: true))
        let diff = try f.diagnose()
        try check(diff.index.onlyAPI.count == 3 && diff.index.currentIDs.count == 68)
        try check(Set(diff.candidates.map(\.path)) == Set(paths.suffix(3)))
        let alias = try f.put("別の曲.wav")
        try fm.linkItem(atPath: paths[69], toPath: f.root.appendingPathComponent("別名.wav").path)
        f.rows += [row(68, paths[68], true, list: true), row(79, paths[69], true), row(80, paths[70], true),
                   row(81, alias, false), row(81, nil, true)]
        let hold = try f.diagnose()
        try check(hold.candidates.isEmpty && hold.index.onlyAPI == Set([row(69, nil, false).id, row(70, nil, false).id]))
        try check(hold.index.differences.contains(row(81, nil, false).id))
        let report = OrphanReport(hold)
        let review = report.review.joined(separator: "\n")
        try check(review.contains("Playlist-only") && review.contains("kept") && review.contains("一覧\\tA"))
        try check(review.contains(row(68, nil, true).id) && review.contains(orphanDisplay(paths[68])))
        try check(hold.index.playlistOnly == [row(68, nil, true).id])
        let removed = OrphanSnapshot(references: f.rows.filter { !($0.music && $0.playlistID != nil) })
        let withoutList = try OrphanDiagnosis(hold.tree, removed)
        try check(withoutList.candidates.map(\.path) == [paths[68]])
        try check(report.details.contains { $0.hasPrefix("KEEP ") && $0.contains("別名.wav") && $0.contains("In use") })
        try check(report.details.contains { $0.hasPrefix("REF ") && $0.contains("一覧\\tA") && $0.contains("FEDCBA9876543210") && $0.contains("Music/user") })
        try check(report.details.allSatisfy { !$0.contains("\n") })
        try check(report.details.contains { $0.hasPrefix("REF ") && $0.contains("iTunesLibrary/user") })
        try check(try OrphanReferences.apiID(NSNumber(value: UInt64.max)) == "FFFFFFFFFFFFFFFF")
        try check(try OrphanReferences.apiID(NSNumber(value: UInt64.max - 1)) == "FFFFFFFFFFFFFFFE")
        print("PASS 71/68, API-only vs live playlist and alternate ID, inode links, exact UInt64 and escaped origins")

        for invalid in ["0", "5", "1-0", "1-", "-", "all,1", "1,0", "1,,3", "2-3-4", "-1", "99", "all!", "1 2",
                        "２－１", "a,1", "al", "a ll", "ALLL", "①", "１−３", "１，", "，", "y", "b", String(repeating: "9", count: 30)] {
            try fails { _ = try OrphanPlan.numbers(invalid, count: 4) }
        }
        try check(try OrphanPlan.numbers("1,3-4,4", count: 4) == [0,2,3])
        try check(try OrphanPlan.numbers("　１， ３－４,４\t", count: 4) == [0,2,3])
        for all in ["a", "All", " Ａ ", "　ａＬl\t"] {
            try check(try OrphanPlan.numbers(all, count: 4) == [0,1,2,3])
        }
        let g = try Fixture(work)
        let song = try g.put("A/Sub/音\n楽.wav")
        _ = try g.put("A/Sub/歌詞.txt")
        _ = try g.put("A/本.pdf", "%PDF-1.4")
        _ = try g.put("A/.DS_Store")
        let list = try g.diagnose()
        try check(list.candidates.count == 3)
        let foldersOnly = try OrphanPlan(list, selection: "2,3")
        try check(foldersOnly.units.isEmpty && foldersOnly.omitted.count == 2)
        let child = try OrphanPlan(list, selection: "1,3")
        try check(child.units.last?.path.hasSuffix("/Sub") == true)
        let combined = try g.all()
        try check(combined.units.count == 2 && combined.units.last?.extras == 3)
        try check(combined.units.last?.bytes == 16 && combined.units.first?.bytes == Int64(wave.count))
        for approval in ["y", " Yes ", "TRASH", "　ＴｒＡｓＨ "] {
            var inputs = [approval]
            try check(combined.confirm({ _ in inputs.removeFirst() }, output: { _ in }) == .approved && inputs.isEmpty)
        }
        try check(g.moves.isEmpty && fm.fileExists(atPath: song))
        try check(try g.operation.run(combined) == 0 && g.moves == combined.units.map(\.path))
        try check(try g.events().filter { $0.status == .moved && $0.destination != nil }.count == 2)
        try check(g.messages.contains { $0.hasPrefix("MOVED [1/2] ") })
        try check(g.messages.contains { $0.hasPrefix("MOVED [2/2] ") })
        try check(g.messages.contains { $0.hasPrefix("SUMMARY Time after approval ") })
        let stats = try g.events().last?.timings
        for (key, n) in ["approved":1, "prepareIndex":1, "preMove":2, "validate":2, "index":3,
                         "trash":2, "verifyMove":2, "journal":6, "postMove":1] {
            try check(stats?[key]?.calls == n && (stats?[key]?.milliseconds ?? -1) >= 0)
        }
        print("PASS progress uses deduplicated units and durable timings exclude input waits")
        print("PASS strict selection, cancellation, unique ancestor, no implicit song and audio-first nested cleanup")

        let folder = try Fixture(work)
        _ = try folder.put("Notes/歌詞.txt")
        let plan = try folder.all()
        try check(plan.units.count == 1 && plan.units[0].isFolder)
        try check(try folder.operation.run(plan) == 0 && folder.moves.count == 1)
        let missing = try Fixture(work)
        _ = try missing.put("Album/covers/本.pdf", "%PDF-1.7")
        missing.rows.append(row(101, missing.root.appendingPathComponent("Album/covers/missing.wav").path, true, list: true))
        try check(try missing.all().units.isEmpty)
        let edit = try Fixture(work)
        _ = try edit.put("Extras/readme.txt")
        let old = try edit.all()
        _ = try edit.put("Extras/new.txt")
        try check(try edit.operation.run(old) == 0 && edit.moves.isEmpty)
        try check(try edit.events().contains { $0.status == .kept })
        print("PASS folder-only, missing playlist path, changed subtree stays put")

        let damaged = try Fixture(work)
        _ = try damaged.put("A/bad.mp3", "memo")
        try check(try damaged.all().units.isEmpty)
        for mode in ["new audio", "changed note", "changed audio"] {
            let race = try Fixture(work)
            let audio = mode == "changed audio"
            let file = try race.put(audio ? "a.wav" : "A/sub/note.txt")
            _ = try race.put("B/note.txt")
            var op = race.operation
            let move = op.trash
            op.trash = { source in
                if mode == "new audio" { _ = try race.put("A/sub/new.wav") }
                else { try Data("updated".utf8).write(to: URL(fileURLWithPath: file)) }
                return try move(source)
            }
            try check(try op.run(race.all()) == 1 && race.moves.count == 1)
            let events = try race.events()
            try check(events.map(\.status).starts(with: [.moving, .unverified, .pending]))
            try check(events[1].destination != nil && !race.messages.contains { $0.hasPrefix("MOVED") })
        }
        print("PASS damaged audio held and unexpected relocation payload stops remaining moves")

        let renew = try Fixture(work)
        let active = try renew.put("new.wav")
        let stale = try renew.all()
        renew.rows.append(row(98, active, true))
        try check(try renew.operation.run(stale) == 0 && renew.moves.isEmpty)
        for mode in ["denied", "incomplete", "changed", "timeout", "empty", "lock", "log", "write"] {
            let fixture = try Fixture(work)
            let path = try fixture.put("file.wav")
            let plan = try fixture.all()
            var op = fixture.operation
            switch mode {
            case "lock": break
            case "log": try Data().write(to: fixture.logs)
            case "write": op.record = { _,_ in throw OrphanError("write") }
            case "changed": op.load = { OrphanSnapshot(references: fixture.rows, libraryID: "other") }
            case "empty": op.load = { OrphanSnapshot(references: [], libraryID: fixture.snapshot.libraryID, mediaRoot: fixture.root.path) }
            case "incomplete", "timeout": op.recheck = { _ in throw OrphanError(mode) }
            default: op.load = { throw OrphanError(mode) }
            }
            if mode == "lock" {
                try MusicImport.withLock(fixture.support) { try fails { _ = try op.run(plan) } }
                try MusicImport.withLock(fixture.support.appendingPathComponent("import-ytdlp")) { try fails { _ = try op.run(plan) } }
            } else if mode == "log" {
                try fails { _ = try op.run(plan) }
            } else { try check(try op.run(plan) == 1) }
            try check(fixture.moves.isEmpty && fm.fileExists(atPath: path))
        }
        print("PASS re-registration, both importer locks, unavailable snapshot, initial and in-flight journal failure")

        let failed = try Fixture(work)
        let keep = try failed.put("A/original.wav")
        var failOp = failed.operation
        failOp.trash = { _ in throw OrphanError("Trash refused") }
        try check(try failOp.run(failed.all()) == 1 && fm.fileExists(atPath: keep))
        try check(try failed.events().map(\.status).starts(with: [.moving, .failed, .kept]))
        try check(failed.messages.contains { $0.hasPrefix("SUMMARY Audio moved 0 / kept 0 / pending 0 / failed 1") })
        try check(failed.messages.contains { $0.hasPrefix("SUMMARY Folder moved 0 / kept 1 / pending 0 / failed 0") })
        for mode in ["interrupt", "lost-response", "journal", "new-live-reference"] {
            let fixture = try Fixture(work)
            let first = try fixture.put("a.wav")
            let second = try fixture.put("b.wav")
            var op = fixture.operation
            switch mode {
            case "interrupt": op.cancelled = { !fixture.moves.isEmpty }
            case "lost-response": op.recheck = { _ in if !fixture.moves.isEmpty { throw OrphanError("timeout") } }
            case "journal": op.record = { journal, event in
                if event.status == .moved { throw OrphanError("full") }
                try journal.append(event)
            }
            default: op.load = {
                if !fixture.moves.isEmpty { fixture.rows.append(row(9, first, true)) }
                return fixture.snapshot
            }
            }
            let rc = try op.run(fixture.all())
            try check(rc == (mode == "interrupt" ? 130 : 1))
            if mode == "new-live-reference" { continue }
            try check(fixture.moves == [first] && fm.fileExists(atPath: second))
            if mode == "journal" {
                try check(fixture.messages.contains { $0.contains("Journal failed") && $0.contains("file:") })
            } else {
                let states = try fixture.events().map(\.status)
                try check(states.contains(.moved) && states.contains(.pending))
                try check(fixture.messages.contains { $0.hasPrefix("SUMMARY Audio moved 1 / kept 0 / pending 1 / failed 0") })
                try check(try fixture.diagnose().candidates.map(\.path) == [second])
            }
        }
        print("PASS failed audio prevents parent move, interruption and late reference or journal errors do not claim success")

        // Signal only this synthetic test process. Stop during the second
        // recheck, not just between loop iterations.
        let interrupted = try Fixture(work)
        let moved = try interrupted.put("a.wav")
        let pending = try interrupted.put("b.wav")
        let signal = ImportCancellation()
        var operation = interrupted.operation
        operation.cancelled = signal.requested
        operation.recheck = { _ in
            guard !interrupted.moves.isEmpty else { return }
            try check(kill(getpid(), SIGINT) == 0)
            for _ in 0..<300 where !signal.requested() { usleep(10000) }
            try check(signal.requested())
        }
        try check(try operation.run(interrupted.all()) == 130 && interrupted.moves == [moved])
        try check(try interrupted.events().filter { $0.path == pending }.map(\.status) == [.pending])
        try check(try interrupted.diagnose().candidates.map(\.path) == [pending])
        print("PASS SIGINT during recheck preserves the second file and its pending record for rediagnosis")
    }

    private static func testChangesBetweenMoves(_ work: URL) throws {
        // The initial Music snapshot is valid. Only the next check can see
        // the newly registered file, whose old API row has a different ID.
        for playlistOnly in [false, true] {
            let f = try Fixture(work)
            let first = try f.put("a.wav")
            let second = try f.put("b.wav")
            f.rows.append(row(1, second, false))
            let added = row(2, second, true, list: playlistOnly)
            let library = f.snapshot.libraryID
            let lists = [library, "FEDCBA9876543210"]
            var op = f.operation
            op.load = { OrphanSnapshot(references: f.rows, libraryID: library, mediaRoot: f.root.path, musicLists: lists) }
            op.recheck = { snapshot in
                let groups: [[String: Any]] = lists.map { id in
                    let rows = f.rows.filter { $0.music && ($0.playlistID ?? library) == id }
                    return ["id": id, "count": rows.count, "rows": rows.map { ["id": $0.id, "path": $0.path ?? ""] }]
                }
                let reply = try JSONSerialization.data(withJSONObject: [
                    "status": "ok", "libraryID": library, "count": groups.count, "groups": groups
                ])
                try OrphanReferences.validateCurrent(snapshot, mediaRoot: f.root.path, reply: reply)
            }
            let move = op.trash
            op.trash = { source in
                let destination = try move(source)
                if source.path == first { f.rows.append(added) }
                return destination
            }
            try check(try op.run(f.all()) == 1 && f.moves == [first])
            try check(try f.events().filter { $0.path == second }.map(\.status) == [.pending])
            try check(fm.fileExists(atPath: second))
            let fresh = try f.diagnose()
            try check(fresh.busy == 1 && fresh.candidates.isEmpty)
            try check(fresh.index.playlistOnly.contains(added.id) == playlistOnly)
        }
        print("PASS registration under another ID or playlist-only reference between moves stops before the next item")

        // JXA can detect a changed location or persistent ID during its own
        // second pass. Such a reply has no usable rows, even for later units.
        for step in ["location", "persistentID"] {
            let f = try Fixture(work)
            let first = try f.put("a.wav")
            let remaining = try ["b.wav", "c.wav"].map { try f.put($0) }
            var op = f.operation
            var checks = 0
            op.recheck = { snapshot in
                checks += 1
                guard checks == 2 else { return }
                let reply = try JSONSerialization.data(withJSONObject: ["status": "changed", "step": step])
                try OrphanReferences.validateCurrent(snapshot, mediaRoot: f.root.path, reply: reply)
            }
            try check(try op.run(f.all()) == 1 && checks == 2 && f.moves == [first])
            let events = try f.events()
            try check(events.filter { $0.status == .moved }.map(\.path) == [first])
            try check(events.filter { $0.status == .moving }.map(\.path) == [first])
            try check(events.filter { $0.status == .pending }.map(\.path) == remaining)
            for path in remaining { try check(try Data(contentsOf: URL(fileURLWithPath: path)) == wave) }
            try check(f.messages.contains { $0.hasPrefix("ERROR [2/3] ") && $0.contains("references changed") })
            try check(f.messages.contains { $0.hasPrefix("SUMMARY Audio moved 1 / kept 0 / pending 2 / failed 0") })
        }
        print("PASS JXA location and ID changes leave the affected and subsequent units pending without a move attempt")

        // Music returns identical paths throughout. Their filesystem targets
        // and the selected items still need a fresh check before each move.
        for mode in ["symlink", "hardlink", "replaced", "new child"] {
            let f = try Fixture(work)
            let first = try f.put("a.wav")
            let folder = mode == "new child"
            let second = try f.put(folder ? "B/note.txt" : "b.wav")
            let alias = f.directory.appendingPathComponent("alias.wav").path
            let link = mode == "symlink" || mode == "hardlink"
            if link { f.rows.append(row(1, alias, true, list: true)) }
            var op = f.operation
            let move = op.trash
            op.trash = { source in
                let result = try move(source)
                if source.path == first {
                    switch mode {
                    case "symlink": try fm.createSymbolicLink(atPath: alias, withDestinationPath: second)
                    case "hardlink": try fm.linkItem(atPath: second, toPath: alias)
                    case "replaced": try wave.write(to: URL(fileURLWithPath: second), options: .atomic)
                    default: _ = try f.put("B/extra.txt")
                    }
                }
                return result
            }
            let plan = try f.all()
            try check(plan.units.count == 2 && plan.units.first?.path == first)
            try check(try op.run(plan) == 0 && f.moves == [first] && fm.fileExists(atPath: second))
            try check(f.messages.contains { $0.hasPrefix("KEEP [2/2] ") })
            let kept = try f.events().filter { $0.status == .kept }
            try check(kept.count == 1 && kept[0].path == plan.units[1].path)
            if link { try check(kept[0].message == "In use" && (try f.diagnose()).busy == 1) }
            let prefix = folder ? "SUMMARY Folder moved 0" : "SUMMARY Audio moved 1"
            try check(f.messages.contains { $0.hasPrefix(prefix + " / kept 1 / pending 0 / failed 0") })
        }
        print("PASS live path retargeting via symlink/hard link, same-size replacement and new folder content between moves")
    }

    private static func testBatch(_ work: URL) throws {
        // Compare the two modes on identical trees. One playlist-only reference
        // and an unresolved Music/API conflict appear before the approval read.
        var strictResult = [String]()
        for batch in [false, true] {
            let f = try Fixture(work)
            let a = try f.put("A/sub/a.wav")
            _ = try f.put("A/sub/info.txt")
            let b = try f.put("B/b.wav")
            let c = try f.put("c.wav")
            let d = try f.put("d.wav")
            let folder = f.root.appendingPathComponent("A").path
            f.rows += [row(1, b, false), row(2, c, false)]
            let plan = try f.all()
            try check(plan.units.count == 6)
            f.rows += [row(3, b, true, list: true), row(2, nil, true)]
            var loads = 0, checks = 0
            var op = f.operation
            op.batch = batch
            op.load = {
                loads += 1
                try check(f.moves == (loads == 1 ? [] : [a, d, folder]))
                try fails { try MusicImport.withLock(f.support) {} }
                try fails { try MusicImport.withLock(f.support.appendingPathComponent("import-ytdlp")) {} }
                return f.snapshot
            }
            op.recheck = { _ in checks += 1 }
            try check(try op.run(plan) == 0 && loads == 2 && checks == (batch ? 0 : 5))
            try check(f.moves == [a, d, folder] && fm.fileExists(atPath: b) && fm.fileExists(atPath: c))
            let events = try f.events()
            try check(events.filter { $0.status == .kept }.map(\.path) == [b, c, f.root.appendingPathComponent("B").path])
            try check(events.last?.timings?["index"]?.calls == (batch ? 2 : checks + 1))
            let decisions = events.filter { $0.status == .kept || $0.status == .moved }.map {
                $0.status.rawValue + String($0.path.dropFirst(f.root.path.count)) + $0.message
            }
            let summaries = f.messages.filter { $0.hasPrefix("SUMMARY Audio ") || $0.hasPrefix("SUMMARY Folder ") }
            try check(summaries.count == 2)
            if batch { try check(decisions + summaries == strictResult) }
            else { strictResult = decisions + summaries }
        }
        print("PASS strict and batch agree on protection, dependencies, order and counts under both locks, batch reads twice")

        // Inject changes after the first move. Remaining targets must still be
        // checked locally, including the contents approved for a directory.
        for mode in ["replaced", "hardlink", "symlink", "parent", "added", "removed", "edited"] {
            let f = try Fixture(work)
            let first = try f.put("a.wav")
            let folder = ["added", "removed", "edited"].contains(mode)
            let second = try f.put(folder ? "b/note.txt" : "b/b.wav")
            let spare = f.directory.appendingPathComponent("spare").path
            let plan = try f.all()
            var op = f.batchOperation
            let move = op.trash
            op.trash = { source in
                let dest = try move(source)
                switch mode {
                case "replaced": try wave.write(to: URL(fileURLWithPath: second), options: .atomic)
                case "hardlink": try fm.linkItem(atPath: second, toPath: spare)
                case "symlink":
                    try fm.moveItem(atPath: second, toPath: spare)
                    try fm.createSymbolicLink(atPath: second, withDestinationPath: spare)
                case "parent":
                    let parent = (second as NSString).deletingLastPathComponent
                    try fm.moveItem(atPath: parent, toPath: spare)
                    try fm.createSymbolicLink(atPath: parent, withDestinationPath: spare)
                case "added": _ = try f.put("b/extra.txt")
                case "removed": try fm.moveItem(atPath: second, toPath: spare)
                default: try Data("changed".utf8).write(to: URL(fileURLWithPath: second))
                }
                return dest
            }
            try check(try op.run(plan) == 0 && f.moves == [first])
            try check(try f.events().filter { $0.status == .kept }.map(\.path) == plan.units.dropFirst().map(\.path))
        }
        print("PASS batch guards replacement, hard links, symlinks, parent and folder changes between moves")

        for mode in ["failure", "journal", "initial", "signal"] {
            let f = try Fixture(work)
            let song = try f.put("A/a.wav")
            var op = f.batchOperation
            switch mode {
            case "failure": op.trash = { _ in throw OrphanError("Trash refused") }
            case "journal": op.record = { _, _ in throw OrphanError("journal unavailable") }
            case "initial": op.load = { throw OrphanError("timeout") }
            default:
                let signal = ImportCancellation()
                op.cancelled = signal.requested
                op.record = { journal, event in
                    try journal.append(event)
                    if event.status == .moved {
                        try check(kill(getpid(), SIGTERM) == 0)
                        for _ in 0..<300 where !signal.requested() { usleep(10000) }
                        try check(signal.requested())
                    }
                }
            }
            let rc = try op.run(f.all())
            try check(rc == (mode == "signal" ? 130 : 1))
            try check(f.moves == (mode == "signal" ? [song] : []))
            let states = try f.events().map(\.status)
            if mode == "failure" { try check(states.starts(with: [.moving, .failed, .kept])) }
            if mode == "signal" { try check(states.starts(with: [.moving, .moved, .pending])) }
        }
        print("PASS batch stops on journal or snapshot failure, retains parent after failed move and handles SIGTERM")

        for mode in ["bad destination", "cancel final", "last write"] {
            let f = try Fixture(work)
            let song = try f.put("a.wav")
            var op = f.batchOperation
            var stop = false
            switch mode {
            case "bad destination":
                let move = op.trash
                op.trash = { source in _ = try move(source); return nil }
            case "cancel final":
                op.load = { stop = !f.moves.isEmpty; return f.snapshot }
                op.cancelled = { stop }
            default:
                op.record = { journal, event in
                    if event.timings != nil { throw OrphanError("last write") }
                    try journal.append(event)
                }
            }
            let rc = try op.run(f.all())
            try check(rc == (mode == "cancel final" ? 130 : 1))
            try check(f.messages.contains { $0.contains("Recovery") && $0.contains(song) })
            try check(!f.messages.contains { $0.contains("batch verified") })
            if mode == "cancel final" { try check(!f.messages.contains { $0.hasPrefix("INFO Recheck ") }) }
        }
        print("PASS batch never claims completion on unknown destination, interrupted verification or final journal failure")
    }

    private static func testBatchChanges(_ work: URL) throws {
        // Batch cannot see transient registrations between its two snapshots.
        // A persistent change or a failed final read must produce recovery
        // details even when every move has already succeeded.
        for mode in ["registration", "transient", "final", "alias", "broken alias", "timeout", "destination",
                     "old API gone", "old API lost path", "API order", "new API", "same path new ID",
                     "membership", "empty playlist"] {
            let f = try Fixture(work)
            let first = try f.put("a.wav")
            let second = try f.put("b.wav")
            let alias = f.directory.appendingPathComponent("alias.wav").path
            if mode == "alias" || mode == "broken alias" { f.rows.append(row(1, alias, true, list: true)) }
            if ["old API gone", "old API lost path", "API order"].contains(mode) {
                f.rows.append(row(1, second, false))
            }
            if mode == "same path new ID" || mode == "membership" {
                try wave.write(to: URL(fileURLWithPath: alias))
                f.rows.append(row(1, alias, true))
            }
            let plan = try f.all()
            var op = f.batchOperation
            let move = op.trash
            var loads = 0
            var firstDestination: URL?
            op.load = {
                loads += 1
                if loads == 2 {
                    if mode == "timeout" { throw OrphanError("timeout") }
                    if mode == "final" { f.rows.append(row(2, first, true, list: true)) }
                }
                if mode == "empty playlist" {
                    let id = f.snapshot.libraryID
                    return OrphanSnapshot(references: f.rows, libraryID: id, mediaRoot: f.root.path,
                                          musicLists: loads == 1 ? [id] : [id, "FEDCBA9876543210"])
                }
                return f.snapshot
            }
            op.trash = { source in
                guard let target = try move(source) else { throw OrphanError("missing test destination") }
                if source.path == first {
                    firstDestination = target
                    switch mode {
                    case "registration", "transient": f.rows.append(row(3, second, true))
                    case "alias": try fm.createSymbolicLink(atPath: alias, withDestinationPath: target.path)
                    case "broken alias": try fm.createSymbolicLink(atPath: alias, withDestinationPath: second)
                    case "new API": f.rows.append(row(3, second, false))
                    case "same path new ID": f.rows[f.rows.count - 1] = row(2, alias, true)
                    case "membership": f.rows[f.rows.count - 1] = row(1, alias, true, list: true)
                    default: break
                    }
                } else if mode == "transient" || mode == "old API gone" {
                    f.rows.removeLast()
                } else if mode == "old API lost path" {
                    f.rows[f.rows.count - 1] = row(1, nil, false)
                } else if mode == "API order" {
                    f.rows.swapAt(0, f.rows.count - 1)
                } else if mode == "destination" {
                    guard let firstDestination else { throw OrphanError("missing first destination") }
                    try Data("replaced".utf8).write(to: firstDestination, options: .atomic)
                }
                return target
            }
            let rc = try op.run(plan)
            try check(loads == 2 && f.moves == [first, second])
            let expectedSuccess = ["transient", "old API gone", "old API lost path", "API order"].contains(mode)
            guard rc == (expectedSuccess ? 0 : 1) else { throw OrphanError("unexpected exit \(rc) in batch \(mode)") }
            if expectedSuccess { continue }
            try check(f.messages.contains { $0.hasPrefix("ERROR ") })
            let moved = try f.events().filter { $0.status == .moved }
            try check(moved.map(\.path) == f.moves)
            for event in moved {
                guard let dest = event.destination else { throw OrphanError("missing recovery destination") }
                try check(f.messages.contains { $0.contains("Recovery") && $0.contains(event.path) && $0.contains(dest.path) })
                let bytes = mode == "destination" && event.path == first ? Data("replaced".utf8) : wave
                try check(!fm.fileExists(atPath: event.path) && (try Data(contentsOf: dest)) == bytes)
            }
        }
        print("PASS batch detects changed references, dangling links, destination replacement and failed final reads")
        print("PASS batch tolerates removed stale API rows, transient registrations between snapshots not observable")
    }

    private static func testRouteFailures(_ work: URL) throws {
        let f = try Fixture(work)
        let base = f.directory.path
        let alias = base + "/alias.wav", middle = base + "/middle"
        try fm.createSymbolicLink(atPath: alias, withDestinationPath: "middle")
        try fm.createSymbolicLink(atPath: middle, withDestinationPath: "missing/track.wav")
        let original = try OrphanLinkRoute.capture(alias)
        var denied = false
        do {
            _ = try OrphanLinkRoute.capture(alias) { path in
                if path == middle { throw POSIXError(.EACCES) }
                return try fm.destinationOfSymbolicLink(atPath: path)
            }
        } catch let error as POSIXError where error.code == .EACCES { denied = true }
        try check(denied)

        // Replace either the link under inspection or an earlier hop. Both
        // the original and the replacement point to the same missing leaf.
        for (i, victim) in [middle, alias].enumerated() {
            let before = try OrphanLinkRoute.capture(alias)
            var switched = false, rejected = false
            do {
                _ = try OrphanLinkRoute.capture(alias) { path in
                    let value = try fm.destinationOfSymbolicLink(atPath: path)
                    if path == middle {
                        let old = try fm.destinationOfSymbolicLink(atPath: victim)
                        try fm.moveItem(atPath: victim, toPath: base + "/saved-\(i)")
                        try fm.createSymbolicLink(atPath: victim, withDestinationPath: old)
                        switched = true
                    }
                    return value
                }
            } catch let error as OrphanError { rejected = error.message.contains("during resolution") }
            try check(switched && rejected)
            try check(try OrphanLinkRoute.capture(alias) != before)
        }
        try check(try OrphanLinkRoute.capture(alias) != original)

        // No change to either link, but the first absent component advances.
        let missing = try OrphanLinkRoute.capture(alias)
        try fm.createDirectory(atPath: base + "/missing", withIntermediateDirectories: false)
        try check(try OrphanLinkRoute.capture(alias) != missing)
        let blocked = base + "/anchor.wav/child"
        try check(try OrphanLinkRoute.capture(blocked) == OrphanLinkRoute.capture(blocked))
        print("PASS denied link read, in-flight and identical-target link replacement, missing prefix and stable ENOTDIR")
    }

    private static func testBatchSymlinkRoutes(_ work: URL) throws {
        // Both endpoint reads can fail with ENOENT even though Music referred
        // to the exact inode of a candidate between the two moves.
        for mode in ["A directory", "B middle", "direct", "relative", "disappear", "stable broken"] {
            let folder = mode == "A directory"
            let f = try Fixture(work, rootName: "Media")
            let first = try f.put("00.wav")
            let second = try f.put(folder ? "B/b.wav" : "b.wav")
            let parent = f.root.path + "/B"
            let outside = f.directory.path + "/outside"
            try fm.createDirectory(atPath: outside, withIntermediateDirectories: true)
            let ref = outside + (folder ? "/alias/b.wav" : "/alias.wav")
            let link: String
            switch mode {
            case "A directory":
                link = outside + "/alias"
            case "B middle", "disappear", "stable broken":
                link = outside + "/middle"
                try fm.createSymbolicLink(atPath: ref, withDestinationPath: link)
            case "relative":
                // Follow "jump" before applying "..", or the changed link will
                // appear to be outside/middle rather than other/middle.
                try fm.createDirectory(atPath: f.directory.path + "/other/sub", withIntermediateDirectories: true)
                try fm.createSymbolicLink(atPath: outside + "/jump", withDestinationPath: "../other/sub")
                try fm.createSymbolicLink(atPath: ref, withDestinationPath: "./jump/../middle")
                link = f.directory.path + "/other/middle"
            default: link = ref
            }
            try fm.createSymbolicLink(atPath: link, withDestinationPath: mode == "relative" ? "missing" : outside + "/missing")
            f.rows.append(row(1, ref, true, list: mode == "relative"))
            let plan = try f.all()
            let expected = folder ? [first, second, parent] : [first, second]
            try check(plan.units.map(\.path) == expected)
            let stable = mode == "stable broken"
            let redirects = !stable && mode != "disappear"
            var op = f.batchOperation
            var reads = 0, matched = false
            op.load = {
                try check(try OrphanTree.referenceIdentity(ref) == nil)
                reads += 1
                return f.snapshot
            }
            let move = op.trash
            op.trash = { source in
                let dest = try move(source)
                if source.path == first && !stable {
                    try fm.moveItem(atPath: link, toPath: outside + "/previous")
                    if redirects {
                        let target = mode == "relative" ? "../Media/b.wav" : (folder ? parent : second)
                        try fm.createSymbolicLink(atPath: link, withDestinationPath: target)
                        guard let via = try OrphanTree.referenceIdentity(ref),
                              let actual = try OrphanTree.referenceIdentity(second) else {
                            throw OrphanError("fixture did not retarget the reference")
                        }
                        matched = via == actual
                    }
                }
                return dest
            }
            let code = try op.run(plan)
            try check(reads == 2 && matched == redirects && f.moves == expected)
            guard code == (stable ? 0 : 1) else { throw OrphanError("unexpected exit \(code) for \(mode)") }
            let events = try f.events()
            let moved = events.filter { $0.status == .moved }
            try check(moved.map(\.path) == expected && events.last?.timings?["index"]?.calls == 2)
            try check(f.messages.contains { $0.contains("batch verified") } == stable)
            try check(f.messages.contains { $0.hasPrefix("ERROR ") } == !stable)
            try check(events.last?.message.contains("batch verified") == stable)
            if stable { continue }
            let reason = "A reference or link changed during batch processing."
            try check(f.messages.contains { $0.hasPrefix("ERROR ") && $0.contains(reason) })
            try check(events.last?.message.contains(reason) == true)
            try check(events.last?.message.contains("Symlink") == true && events.last?.message.contains(ref) == true)
            try check(f.messages.contains { $0.hasPrefix("ERROR ") && $0.contains("Symlink") && $0.contains(ref) })
            try check(f.messages.contains { $0.contains("batch anomaly") })
            try check(events.last?.message.contains("batch anomaly") == true)
            for event in moved {
                guard let dest = event.destination else { throw OrphanError("missing recovery destination") }
                try check(f.messages.contains { $0.contains("Recovery") && $0.contains(event.path) && $0.contains(dest.path) })
                try check(!fm.fileExists(atPath: event.path) && fm.fileExists(atPath: dest.path))
                if event.path != parent { try check(try Data(contentsOf: dest) == wave) }
            }
        }
        print("PASS batch reports changed directory, intermediate, direct, relative and disappearing links even with missing endpoints")

        let live = try Fixture(work)
        let keep = try live.put("keep.wav")
        let move = try live.put("move.wav")
        let alias = live.directory.path + "/alias.wav"
        try fm.createSymbolicLink(atPath: alias, withDestinationPath: "middle")
        try fm.createSymbolicLink(atPath: live.directory.path + "/middle", withDestinationPath: keep)
        live.rows.append(row(1, alias, true, list: true))
        let plan = try live.all()
        try check(plan.units.map(\.path) == [move])
        try check(try live.batchOperation.run(plan) == 0 && live.moves == [move])
        try check(try Data(contentsOf: URL(fileURLWithPath: alias)) == wave)

        // The original plan is valid. A new cycle before the first full read
        // must stop the entire batch, not be interpreted as a missing path.
        let cycle = try Fixture(work)
        let waiting = try cycle.put("song.wav")
        let selected = try cycle.all()
        let loop = cycle.directory.path + "/a"
        try fm.createSymbolicLink(atPath: loop, withDestinationPath: "b")
        try fm.createSymbolicLink(atPath: cycle.directory.path + "/b", withDestinationPath: "a")
        cycle.rows.append(row(1, loop, true))
        try check(try cycle.batchOperation.run(selected) == 1 && cycle.moves.isEmpty && fm.fileExists(atPath: waiting))
        try check(try cycle.events().filter { $0.path == waiting }.map(\.status) == [.pending])
        print("PASS stable broken links, healthy multi-hop protection and refusal of a cycle before moving")
    }

    private static func testInteraction(_ work: URL) throws {
        var screen = [String]()
        func count(_ prefix: String) -> Int { screen.filter { $0.hasPrefix(prefix) }.count }

        // Each fixture starts with no logs. Exhausting the script is a failure,
        // including asking again after an explicit EOF.
        func interact(_ f: Fixture, _ replies: [String?], batch: Bool = false) throws -> OrphanPlan? {
            screen = []
            var queries = 0, index = 0
            let diagnosis = try OrphanDiagnosis.read(path: f.root.path, logs: f.logs) {
                queries += 1
                return f.snapshot
            }
            let plan = try diagnosis.present(logs: f.logs, trash: true, batch: batch, read: { prompt in
                precondition(index < replies.count, "unexpected extra prompt: \(prompt)")
                screen.append(prompt)
                defer { index += 1 }
                return replies[index]
            }, output: { screen.append($0) })
            try check(index == replies.count && queries == 1 && f.moves.isEmpty)
            let logs = try fm.contentsOfDirectory(atPath: f.logs.path)
            try check(logs.count == 1 && logs[0].hasPrefix("diagnosis-"))
            try check(count("INFO Detailed diagnostic log ") == 1 && count("INFO All cleanup candidates") == 1 && count("1 [") == 1)
            try check(count("ABORT ") == (plan == nil ? 1 : 0))
            return plan
        }

        let f = try Fixture(work)
        let first = try f.put("A.wav")
        let second = try f.put("B/Ｂ１，－.wav")
        _ = try f.put("B/note.txt")
        let mistakes = Array<String?>(repeating: "al", count: 30)
        let inputs = mistakes + ["４", "１", " Ｂ ", "３", " ２，３ ", "yse", "a", "　ＹｅＳ "]
        guard let picked = try interact(f, inputs) else { throw OrphanError("missing revised plan") }
        try check(count("Move which candidates?") == mistakes.count + 4 && count("Proceed?") == 4)
        try check(count("Invalid input") == mistakes.count + 1 && screen.filter { $0.hasPrefix("Invalid input") }.allSatisfy { $0.contains("example") })
        try check(count("Enter y to move") == 2 && count("No movable items") == 1)
        try check(count("KEEP Required audio not selected") == 1 && count("Confirm audio") == 2 && count("TRASH planned") == 3)
        try check(screen.contains { $0.hasPrefix("Confirm audio 1 / folders 1 / other files 1 / total 128 bytes") })
        try check(screen.filter { $0.contains("note.txt") }.count == 2)
        try check(picked.units.map(\.path) == [second, f.root.appendingPathComponent("B").path])
        try check(try f.operation.run(picked) == 0 && f.moves == picked.units.map(\.path))
        try check(fm.fileExists(atPath: first))
        print("PASS \(count("Invalid input")) selection errors, \(count("Enter y to move")) confirmation errors, back, missing dependency, 1 diagnosis, 1 log, revised plan only")

        for cancel: String? in ["", "　 ", "n", " No ", "ｎＯ", "cancel", "　ＣＡＮＣＥＬ ", nil] {
            for confirmation in [false, true] {
                let f = try Fixture(work)
                let path = try f.put("song.wav")
                let inputs = confirmation ? ["a", "ye", cancel] : ["all!", cancel]
                try check(try interact(f, inputs) == nil)
                try check(count("Confirm audio") == (confirmation ? 1 : 0) && fm.fileExists(atPath: path))
            }
        }
        let back = try Fixture(work)
        let original = try back.put("original.wav")
        try check(try interact(back, ["a", "b", "y", nil]) == nil)
        try check(count("Proceed?") == 1 && count("Invalid input") == 1 && fm.fileExists(atPath: original))
        print("PASS cancel and EOF at both prompts, no stale approval after back, no moves or journals")

        for newReference in [true, false] {
            let f = try Fixture(work)
            let path = try f.put("song.wav")
            guard let plan = try interact(f, ["0", "1", "?", "y"]) else { throw OrphanError("missing confirmation") }
            if newReference {
                f.rows.append(row(1, path, true))
            } else {
                try Data("replacement".utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
            }
            try check(try f.operation.run(plan) == 0 && f.moves.isEmpty && fm.fileExists(atPath: path))
            try check(try f.events().contains { $0.status == .kept })
        }
        print("PASS new reference and replaced file protected after retry and approval")

        for answer: String? in ["y", "", nil] {
            let f = try Fixture(work)
            let first = try f.put("a.wav")
            let second = try f.put("b.wav")
            let plan = try interact(f, ["a", "b", "2", answer], batch: true)
            let warnings = screen.indices.filter {
                let line = screen[$0]
                return line.contains("batch") && line.contains("Music") && line.contains("add") && line.contains("edit")
            }
            let lists = screen.indices.filter { screen[$0].hasPrefix("Confirm audio") }
            let prompts = screen.indices.filter { screen[$0].hasPrefix("Proceed?") }
            try check(warnings.count == 2 && lists.count == 2 && prompts.count == 2)
            for i in 0..<2 { try check(lists[i] < warnings[i] && warnings[i] < prompts[i]) }
            try check((plan != nil) == (answer == "y"))
            if let plan { try check(try f.batchOperation.run(plan) == 0 && f.moves == [second]) }
            try check(fm.fileExists(atPath: first))
        }
        print("PASS batch warns after each plan, before confirmation, and respects re-selection, approval, cancel and EOF")
    }

    private static func testTerminalInput(_ work: URL) throws {
        let eof = "\u{04}"
        let cases: [(input: String, prompts: Int, approved: Bool)] = [
            (eof, 1, false), ("1" + eof, 1, false), ("1-" + eof, 1, false),
            ("a" + eof, 1, false), ("all" + eof, 1, false), ("1\n" + eof, 2, false),
            ("1\ny" + eof, 2, false), ("a\nyes" + eof, 2, false), ("all\nTRASH" + eof, 2, false),
            ("１\n　ＹｅＳ " + eof, 2, false), ("1\nＴＲＡＳＨ" + eof, 2, false),
            ("0\n1" + eof, 2, false), ("1\n?\ny" + eof, 3, false), ("a\nb\n1" + eof, 3, false),
            ("1\ny\n", 2, true), ("a\nyes\n", 2, true), ("all\nTRASH\n", 2, true),
            ("１\n　ＹｅＳ \n", 2, true)
        ]
        for test in cases {
            var master: Int32 = -1, slave: Int32 = -1
            try check(openpty(&master, &slave, nil, nil, nil) == 0)
            defer { close(master); close(slave) }
            // A later newline must never complete a fragment delivered by Ctrl-D.
            let input = FileHandle(fileDescriptor: master, closeOnDealloc: false)
            try input.write(contentsOf: Data((test.input + "\n").utf8))
            let f = try Fixture(work)
            let path = try f.put("song.wav")
            var prompts = 0, aborted = false
            let plan = try f.diagnose().present(logs: f.logs, trash: true, read: { _ in
                prompts += 1
                precondition(prompts <= test.prompts, "unexpected prompt after EOF")
                return OrphanPlan.readTerminalLine(from: slave)
            }, output: { if $0.hasPrefix("ABORT ") { aborted = true } })
            try check(prompts == test.prompts && aborted == !test.approved)
            try check((plan != nil) == test.approved)
            if let plan { try check(try f.operation.run(plan) == 0) }
            try check(f.moves == (test.approved ? [path] : []))
            try check(fm.fileExists(atPath: path) == !test.approved)
            let logs = try fm.contentsOfDirectory(atPath: f.logs.path)
            try check(logs.filter { $0.hasPrefix("diagnosis-") }.count == 1)
            try check(logs.filter { $0.hasPrefix("trash-") }.count == (test.approved ? 1 : 0))
        }
        print("PASS \(cases.count) pseudo-terminal cases: EOF cancels without journal, only newline confirms")
    }

    private static func testPresentation(_ work: URL) throws {
        let many = try Fixture(work)
        var reads = 0, queries = 0
        func display(_ fixture: Fixture) throws -> ([String], [String]) {
            let metrics = OrphanMetrics()
            var stages = [String]()
            let d = try OrphanDiagnosis.read(path: fixture.root.path, logs: fixture.logs, metrics: metrics,
                                             progress: { stages.append($0) }) {
                queries += 1
                return fixture.snapshot
            }
            var lines = [String]()
            let plan = try d.present(logs: fixture.logs, trash: false, metrics: metrics, read: { _ in reads += 1; return nil },
                                     output: { lines.append($0) })
            try check(plan == nil && reads == 0)
            guard let location = lines.firstIndex(where: { $0.hasPrefix("INFO Detailed diagnostic log ") }) else {
                throw OrphanError("Missing diagnostic log path")
            }
            let file = String(lines[location].dropFirst("INFO Detailed diagnostic log ".count))
            let log = try String(contentsOfFile: file, encoding: .utf8).components(separatedBy: "\n")
            try check(stages.count == 2 && stages.allSatisfy { $0.hasPrefix("INFO ") })
            try check(log.contains { $0.hasPrefix("PERF scan calls=1 ") } && log.contains { $0.hasPrefix("PERF index calls=1 ") })
            try check(!lines.contains { $0.hasPrefix("PERF ") })
            try check(log[1...location].elementsEqual(lines.prefix(location)))
            try check(log.suffix(2) == ["END Scan complete", ""])
            try check(!lines.contains { $0.hasPrefix("REF ") || $0.hasPrefix("KEEP ") })
            return (lines, log)
        }
        let small = try display(many).0
        for n in 1...120 {
            let path = try many.put("曲\(n).wav")
            many.rows += [row(n, path, true), row(n, path, false)]
            many.rows += Array(repeating: row(n, path, true, list: true), count: 40)
        }
        let (screen, details) = try display(many)
        try check(queries == 2 && small.count == screen.count)
        try check(screen.contains { $0.contains("in use 120") })
        try check(screen.contains { $0.contains("Unreferenced audio files 0") && $0.contains("folders including conditional candidates 0") })
        try check(details.filter { $0.hasPrefix("REF ") }.count == many.rows.count)
        try check(details.filter { $0.hasPrefix("KEEP ") }.count == 120)
        try check(details.allSatisfy { !$0.contains("\t") && !$0.contains("\r") })
        let empty = try many.diagnose()
        let noPlan = try empty.present(logs: many.logs, trash: true, read: { _ in reads += 1; return nil }, output: { _ in })
        try check(noPlan == nil && reads == 0)
        print("PASS \(many.rows.count) references, 120 kept items, one snapshot per run, constant screen lines and complete logs")

        let mixed = try Fixture(work)
        let inside = try mixed.put("D/試\n験\u{1B}.wav")
        _ = try mixed.put("D/歌\t詞.txt")
        let outside = mixed.root.path + "-other/missing.wav"
        let other = mixed.root.path + "-other/api.wav"
        let sameName = OrphanReference(id: row(5, nil, true).id, title: row(4, nil, true).title, album: "Album",
                                       disc: 0, track: 4, path: outside, cloud: false, music: true,
                                       playlistID: nil, playlistName: nil, playlistKind: nil)
        mixed.rows += [row(1, inside, false), row(2, other, false), row(3, nil, false),
                       row(4, outside, false), row(4, nil, true),
                       sameName, row(6, nil, true), row(6, nil, false)]
        mixed.rows += Array(repeating: row(4, nil, true, list: true), count: 10)
        let (visible, log) = try display(mixed)
        let text = visible.joined(separator: "\n")
        for phrase in ["API only, inside", "API only, outside", "API only, cloud references with unknown scope",
                       "unknown location 3", "location mismatch 1", "Missing paths 2", "cloud", "kept",
                       "試\\n験\\u{001B}.wav", "歌\\t詞.txt", "Move first", "prerequisite tracks 1"] {
            if !text.contains(phrase) { throw OrphanError("Missing review text: \(phrase)") }
        }
        for n in [1, 2, 4, 5] {
            let id = row(n, nil, false).id
            try check(visible.filter { $0.hasPrefix("  ID=" + id) }.count == 1)
        }
        for n in [3, 6] { try check(!text.contains(row(n, nil, false).id)) }
        try check(visible.contains { $0.contains("iTunesLibrary/library") && $0.contains(outside) && $0.contains("Missing target") })
        try check(visible.contains { $0.contains("Music/library") && $0.contains("Unknown cloud location") })
        try check(visible.contains { $0.contains("References omitted including duplicates 9") })
        try check(log.filter { $0.hasPrefix("REF ") }.count == mixed.rows.count)
        try check(!text.contains("\u{1B}") && !log.joined().contains("\u{1B}"))
        let list = Array(visible.drop(while: { !$0.hasPrefix("1 [") }))
        try check(list.count >= 5 && log.dropLast(2).suffix(list.count).elementsEqual(list))
        let d = try mixed.diagnose()
        try check(d.candidates.map(\.path).first == inside && d.candidates.count == 2)
        var prompts = [String](), answers = ["all", ""]
        let cancelled = try d.present(logs: mixed.logs, trash: true, read: { _ in answers.removeFirst() },
                                      output: { prompts.append($0) })
        try check(cancelled == nil && answers.isEmpty && prompts.last?.hasPrefix("ABORT") == true)
        try check(prompts.filter { $0.contains("歌\\t詞.txt") }.count == 2)
        try check(prompts.filter { $0.contains("Move first") }.count == 2)
        try check(fm.fileExists(atPath: inside))
        answers = ["1-2", "TRASH"]
        let approved = try d.present(logs: mixed.logs, trash: true, read: { _ in answers.removeFirst() }, output: { _ in })
        guard let plan = approved else { throw OrphanError("Missing selection") }
        try check(plan.units.first?.path == inside && plan.units.count == 2)
        try check(try mixed.operation.run(plan) == 0 && mixed.moves == plan.units.map(\.path))
        try check(try mixed.events().filter { $0.status == .moved }.count == 2)
        try check(try fm.contentsOfDirectory(atPath: mixed.logs.path).filter { $0.hasPrefix("diagnosis-") }.count == 3)
        let unicode = try Fixture(work)
        let composed = try unicode.put("ガラス.wav")
        unicode.rows.append(row(9, composed.decomposedStringWithCanonicalMapping, true, list: true))
        let protected = try unicode.diagnose()
        try check(protected.candidates.isEmpty && protected.busy == 1)
        try check(OrphanReport(protected).review.contains { $0.contains("一覧\\tA") })
        print("PASS scope, overlapping issues, units, original control characters, all candidates, cancellation, approval and separate journal")

        let folder = try Fixture(work)
        _ = try folder.put("Folder/memo.txt")
        for n in 1...12 { folder.rows.append(row(n, outside, false)) }
        let (brief, full) = try display(folder)
        try check(brief.contains { $0.hasPrefix("1 [Folder") })
        try check(brief.contains { $0.contains("More track IDs omitted 7") })
        try check(full.filter { $0.hasPrefix("REF ") }.count == 14)
        let invalid = folder.directory.appendingPathComponent("not-a-directory")
        try Data("keep".utf8).write(to: invalid)
        let candidate = try folder.diagnose()
        var shown = [String]()
        for trash in [true, false] {
            try fails {
                _ = try candidate.present(logs: invalid, trash: trash, read: { _ in reads += 1; return nil },
                                          output: { shown.append($0) })
            }
        }
        try check(shown.isEmpty && reads == 0 && folder.moves.isEmpty)
        try check(try Data(contentsOf: invalid) == Data("keep".utf8))
        let incomplete = folder.directory.appendingPathComponent("incomplete")
        do {
            _ = try OrphanDiagnosis.read(path: folder.root.path, logs: incomplete) { throw OrphanError("取得失敗\nテスト") }
            throw OrphanError("unexpected success")
        } catch { try check(error.localizedDescription.contains("incomplete diagnostic log") && error.localizedDescription.contains("取得失敗")) }
        let entries = try fm.contentsOfDirectory(at: incomplete, includingPropertiesForKeys: nil)
        try check(entries.count == 1)
        let failure = try String(contentsOf: entries[0], encoding: .utf8)
        try check(!failure.contains("SUMMARY") && failure.contains("取得失敗\\nテスト") && failure.hasSuffix("END Scan incomplete\n"))
        print("PASS folder alone, truncation count, log failure before selection, no false empty success")
    }

    // Never select an existing file. The two synthetic directories have the same
    // unique name, so only this test can supply the pre-existing Trash target.
    private static func realTrash(_ work: URL) throws {
        let name = "boombox-trash-fixture-" + UUID().uuidString
        var destinations: [URL] = []
        for _ in 0..<2 {
            let fixture = try Fixture(work)
            _ = try fixture.put("\(name)/\(name).wav")
            _ = try fixture.put("\(name)/note.txt")
            var op = fixture.operation
            op.trash = OrphanExecution(support: fixture.support, logs: fixture.logs).trash
            let plan = try fixture.all()
            try check(plan.units.count == 2 && plan.units.last?.extras == 1)
            let rc = try op.run(plan)
            for message in fixture.messages { print(message) }
            try check(rc == 0)
            let targets = try fixture.events().filter { $0.status == .moved }.compactMap(\.destination)
            try check(targets.count == 2)
            destinations += targets
            try check(Set(destinations).count == destinations.count)
            for (i, dest) in destinations.enumerated() {
                let expected = i % 2 == 0 ? wave : Data("memo".utf8)
                try check(try Data(contentsOf: i % 2 == 0 ? dest : dest.appendingPathComponent("note.txt")) == expected)
            }
        }
        print("PASS Foundation Trash, two unique test files and folders, same-name preservation, returned locations and payloads")
    }
}
