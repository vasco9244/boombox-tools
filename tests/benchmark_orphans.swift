import Foundation
import JavaScriptCore

// Only instrument disposable benchmark builds (see benchmark_orphans.sh).
enum Probe {
    static var lookups = 0
    static var scannedPaths = 0
    static var volumeChecks = 0
    static var indexes = 0
    static var bindings = 0
    static var linkChecks = 0
    static var linksRead = 0
    static var journalMS = 0.0

    static func identity(_ path: String) {
        // Fixture references are nested. Direct children are mount probes.
        let prefix = "/Volumes/"
        if path.hasPrefix(prefix) && !path.dropFirst(prefix.count).contains("/") {
            volumeChecks += 1
        } else {
            lookups += 1
        }
    }
}

// Run the complete product JXA for every request, with synthetic collections.
// No Music, user library, system Trash or external runtime is used.
private final class SyntheticMusic {
    private let query: JSValue
    private let api: [OrphanReference]
    private let root: String
    private let metrics = OrphanMetrics()
    private(set) var loads = 0
    private(set) var rechecks = 0
    var scanned: Int { Int(query.forProperty("scanned").toInt32()) }
    var passes: Int { metrics.samples["playlistPass"]?.calls ?? 0 }

    init(_ snapshot: OrphanSnapshot, source: String) throws {
        struct Fixture: Encodable {
            let lists: [String]
            let rows: [OrphanReference]
        }
        let data = try JSONEncoder().encode(Fixture(lists: snapshot.musicLists, rows: snapshot.references.filter(\.music)))
        let context = JSContext()!
        context.exceptionHandler = { _, error in fatalError(error?.toString() ?? "Fixture error") }
        context.evaluateScript(try String(contentsOfFile: source, encoding: .utf8))
        context.evaluateScript(try String(contentsOfFile: "tests/benchmark_orphans.js", encoding: .utf8))
        query = context.objectForKeyedSubscript("benchmarkMusic").call(withArguments: [String(decoding: data, as: UTF8.self)])
        api = snapshot.references.filter { !$0.music }
        root = snapshot.mediaRoot
    }

    private func reply(_ check: Bool) -> Data {
        let result = query.call(withArguments: [check])!
        precondition(result.isString)
        return Data(result.toString().utf8)
    }

    func load() throws -> OrphanSnapshot {
        loads += 1
        return try OrphanReferences.joined(api: api, mediaRoot: root, reply: reply(false), metrics: metrics)
    }

    func recheck(_ snapshot: OrphanSnapshot) throws {
        rechecks += 1
        try OrphanReferences.validateCurrent(snapshot, mediaRoot: root, reply: reply(true), metrics: metrics)
    }
}

@main
enum OrphanBenchmark {
    private static let fm = FileManager.default
    // 10 ms of unsigned mono silence at 8 kHz.
    private static let wave = Data([
        82,73,70,70, 116,0,0,0, 87,65,86,69, 102,109,116,32, 16,0,0,0,
        1,0,1,0, 64,31,0,0, 64,31,0,0, 1,0,8,0, 100,97,116,97, 80,0,0,0
    ]) + Data(repeating: 128, count: 80)

    private static func measure(_ directory: URL, count: Int) throws {
        let mode = CommandLine.arguments[3]
        let compareLinks = mode == "before" || mode == "after"
        let batch = mode == "C" || compareLinks
        let root = directory.appendingPathComponent("Media")
        let active = root.appendingPathComponent("Active")
        try fm.createDirectory(at: active, withIntermediateDirectories: true)
        let library = "AAAAAAAAAAAAAAAA", list = "BBBBBBBBBBBBBBBB", other = "CCCCCCCCCCCCCCCC"
        var rows = [OrphanReference]()
        func add(_ n: Int, _ path: String, music: Bool, playlist: String? = nil) {
            rows.append(OrphanReference(id: String(format: "%016llX", UInt64(n)), title: "Track \(n)",
                album: "Demo", disc: 1, track: n, path: path, cloud: false, music: music,
                playlistID: playlist, playlistName: playlist, playlistKind: playlist == nil ? nil : "user"))
        }
        // Keep all links outside the scanned Media tree. Refer to three
        // active tracks through one, two and three independent link hops.
        var aliases = [Int: String]()
        if compareLinks {
            func link(_ name: String, _ target: String) throws {
                try fm.createSymbolicLink(atPath: directory.appendingPathComponent(name).path,
                                          withDestinationPath: target)
            }
            try link("direct", active.path)
            try link("via", "Media/Active")
            try link("head", "via")
            try link("through", "Media/Active")
            try link("next.wav", "through/3.wav")
            try link("first.wav", "next.wav")
            for (i, name) in ["direct/1.wav", "head/2.wav", "first.wav"].enumerated() {
                aliases[i + 1] = directory.appendingPathComponent(name).path
            }
        }
        for n in 1...3500 {
            let file = active.appendingPathComponent("\(n).wav")
            try wave.write(to: file, options: .withoutOverwriting)
            let path = aliases[n] ?? file.path
            add(n, path, music: false)
            if n <= 3260 { add(n, path, music: true) }
            add(n, path, music: true, playlist: list)
            if n.isMultiple(of: 2) { add(n, path, music: true, playlist: other) }
        }

        // The nested variant has the same 14 + 8 candidates but four redundant
        // children. The largest run extends the same layout to 92 audio files.
        let nested = count == 18
        let top = (1...(nested ? 4 : 8)).map { root.appendingPathComponent("Group\($0)") }
        let folders = nested ? top + top.map { $0.appendingPathComponent("Child") } : top
        for dir in folders { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        let gif = Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==")!
        try gif.write(to: folders[0].appendingPathComponent("cover.gif"))
        try Data("合成メモ".utf8).write(to: folders[1].appendingPathComponent("note.txt"))
        var files = [String]()
        for n in 1...max(14, count - 8) {
            let file = folders[2].appendingPathComponent("Candidate\(n).wav")
            try wave.write(to: file, options: .withoutOverwriting)
            files.append(file.path)
        }
        // Keep the reference workload constant, including 50 and 100 units.
        // Only the first 14 candidates have stale API rows.
        for n in 0..<60 {
            let path = n < 14 ? files[n] : active.appendingPathComponent("\(n).wav").path
            add(4000 + n, path, music: false)
        }
        let snapshot = OrphanSnapshot(references: rows, libraryID: library, mediaRoot: root.path,
                                      musicLists: [library, list, other])
        let diagnosis = try OrphanDiagnosis(OrphanTree.scan(root.path, mediaRoot: root.path), snapshot)
        let selection = count <= 10 ? "1-\(count)" : "all"
        var plan = try OrphanPlan(diagnosis, selection: selection)
        let expected = files.sorted() + top.map(\.path).sorted()
        precondition(diagnosis.busy == 3500 && diagnosis.index.playlistOnly.count == 240)
        precondition(diagnosis.index.onlyAPI.count == 60)
        precondition(diagnosis.candidates.map(\.path) == files.sorted() + folders.map(\.path).sorted())
        precondition(plan.units.map(\.path) == Array(expected.prefix(count)) && plan.omitted.isEmpty)

        // Outside the timed region, run the same safety assertions on both
        // revisions, including the move-time (non-display) index.
        if count == 22 {
            let hard = directory.appendingPathComponent("hard.wav").path
            let link = directory.appendingPathComponent("link.wav").path
            try fm.linkItem(atPath: files[1], toPath: hard)
            try fm.createSymbolicLink(atPath: link, withDestinationPath: files[2])
            add(5000, files[0], music: true, playlist: list)
            add(5001, hard, music: true)
            add(5002, link, music: true, playlist: other)
            add(5003, top[0].appendingPathComponent("missing.wav").path, music: true)
            let changed = OrphanSnapshot(references: rows)
            let index = try OrphanIndex(changed, describe: false)
            let display = try OrphanIndex(changed)
            for unit in plan.units {
                let reason = index.status(unit.item)
                precondition(reason == display.status(unit.item))
                if files.prefix(3).contains(unit.path) { precondition(reason == "In use") }
                else if unit.path == top[0].path || unit.path == top[2].path { precondition(reason != nil) }
                else { precondition(reason == nil) }
            }
            try fm.removeItem(atPath: link)
            try fm.removeItem(atPath: hard)
            // Link creation changed ctime. Re-diagnose before the timed run.
            let refreshed = try OrphanDiagnosis(OrphanTree.scan(root.path, mediaRoot: root.path), snapshot)
            plan = try OrphanPlan(refreshed, selection: selection)
            precondition(plan.units.map(\.path) == expected)
        }

        let music = try SyntheticMusic(snapshot, source: CommandLine.arguments[2])
        var moved = [String]()
        var moveMS = 0.0
        let original = OrphanExecution(
            support: directory.appendingPathComponent("support"), logs: directory.appendingPathComponent("logs"),
            load: music.load, recheck: music.recheck,
            trash: { source in
                let start = OrphanMetrics.now
                defer { moveMS += OrphanMetrics.now - start }
                let target = directory.appendingPathComponent("moved-\(moved.count)")
                try fm.moveItem(at: source, to: target)
                moved.append(source.path)
                return target
            }, output: { if $0.hasPrefix("ERROR") { print($0) } })
        #if HAS_BATCH
        precondition(mode == "B" || mode == "C" || compareLinks)
        var operation = original
        operation.batch = batch
        #else
        precondition(mode == "A")
        let operation = original
        #endif
        Probe.lookups = 0
        Probe.scannedPaths = 0
        Probe.volumeChecks = 0
        Probe.indexes = 0
        Probe.bindings = 0
        Probe.linkChecks = 0
        Probe.linksRead = 0
        Probe.journalMS = 0
        let start = OrphanMetrics.now
        let code = try operation.run(plan)
        let elapsed = OrphanMetrics.now - start
        precondition(code == 0 && moved == plan.units.map(\.path))
        let remaining = try fm.contentsOfDirectory(atPath: active.path)
        precondition(remaining.count == 3500)

        let queries = music.loads + music.rechecks
        let expectedIndexes = batch ? 2 : count + 1
        let distinctPaths = Set(snapshot.references.compactMap(\.path)).count
        precondition(distinctPaths == 3514 && music.scanned == 8510 * music.passes)
        precondition(music.loads == 2 && music.rechecks == (batch ? 0 : count))
        precondition(music.passes == 2 * queries)
        precondition(Probe.indexes == expectedIndexes && Probe.lookups == expectedIndexes * distinctPaths)
        precondition(Probe.lookups == Probe.scannedPaths)
        // A stale API-only reference becomes missing after its candidate moves.
        // Only /Volumes fixtures also query the volume root on later scans.
        let stale = Set(files.prefix(14))
        var expectedVolumes = 0
        if root.path.hasPrefix("/Volumes/") {
            for (i, path) in moved.enumerated() where stale.contains(path) {
                expectedVolumes += batch ? 1 : count - i
            }
        }
        precondition(Probe.volumeChecks == expectedVolumes)
        precondition(Probe.bindings == (batch ? 3500 * expectedIndexes : 0))
        if mode == "before" {
            // The comparison build inspects only missing targets. These links resolve.
            precondition(Probe.linkChecks == 0 && Probe.linksRead == 0)
        } else if mode == "after" {
            precondition(Probe.linkChecks >= Probe.bindings && Probe.linksRead >= 6 * expectedIndexes)
        }
        precondition(Probe.journalMS > 0 && moveMS > 0)
        precondition(music.scanned == snapshot.references.filter(\.music).count * music.passes)
        let counts = [count, diagnosis.candidates.count, moved.count, music.loads, music.rechecks, queries,
                      music.passes, music.scanned, Probe.lookups, Probe.indexes]
        let times = [elapsed, moveMS, Probe.journalMS].map { String(format: "%.6f", $0 / 1000) }
        let probes = [Probe.volumeChecks, Probe.bindings, Probe.linkChecks, Probe.linksRead]
        let row = [CommandLine.arguments[4], mode] + counts.map(String.init) + times + probes.map(String.init)
        print(row.joined(separator: "\t"))
    }

    static func main() throws {
        let work = MusicImport.canonical(URL(fileURLWithPath: CommandLine.arguments[1]))
        // Also exercise the mount probe on hosts whose build is on the
        // internal drive. No volume is mounted or written for this check.
        let missing = "/Volumes/" + UUID().uuidString + "/absent.wav"
        let offline = [false, true].map {
            OrphanReference(id: "0123456789ABCDEF", title: "Offline", album: "", disc: 0, track: 1,
                            path: missing, cloud: false, music: $0, playlistID: nil,
                            playlistName: nil, playlistKind: nil)
        }
        let index = try OrphanIndex(OrphanSnapshot(references: offline), describe: false)
        precondition(index.offline.contains(missing) && Probe.lookups == 1 && Probe.volumeChecks == 1)

        var firstBatch: (Int, Int)?
        for count in [1, 10, 18, 22, 50, 100] {
            let directory = work.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: directory) }
            try autoreleasepool { try measure(directory, count: count) }
            if Probe.bindings != 0 {
                let counts = (Probe.linkChecks, Probe.linksRead)
                if let firstBatch { precondition(counts == firstBatch) }
                else { firstBatch = counts }
            }
            fflush(stdout)
        }
    }
}
