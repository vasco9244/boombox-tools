import Foundation
import Darwin

func testDiagnosticLog(_ root: URL) throws {
    let fm = FileManager.default
    let base = root.appendingPathComponent(UUID().uuidString)
    let target = base.appendingPathComponent("input")
    let media = base.appendingPathComponent("media")
    let logs = base.appendingPathComponent("private/orphans")
    for folder in [target, media] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
    let lines = ["INFO 対象 \(orphanDisplay(target.path))", "REF \(orphanDisplay("改行\nタブ\t名"))", "SUMMARY 1"]
    func check(_ ok: @autoclosure () throws -> Bool, _ line: Int = #line) throws {
        guard try ok() else { throw OrphanError("FAIL tests/test_orphan_log.swift:\(line)") }
    }
    func refused(_ body: () throws -> URL, _ line: Int = #line) throws {
        do { _ = try body() }
        catch { try check(error.localizedDescription.contains("iagnostic log"), line); return }
        throw OrphanError("診断ログの異常を検出できませんでした \(line)")
    }
    func save(_ folder: URL, _ id: UUID = UUID()) throws -> URL {
        try OrphanDiagnosticLog.save(directory: folder, root: target.path, mediaRoot: media.path, lines: lines, runID: id)
    }
    for folder in [target, media] {
        try refused { try save(folder.appendingPathComponent("new/logs")) }
        try check(try fm.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    let id = UUID()
    let first = try save(logs, id)
    let before = try String(contentsOf: first, encoding: .utf8)
    try check(first.lastPathComponent == "diagnosis-\(id.uuidString).log")
    try check(before.hasPrefix("INFO Scan ") && before.hasSuffix("run \(id.uuidString)\n" + lines.joined(separator: "\n") + "\nEND Scan complete\n"))
    for (url, mode) in [(logs, 0o700), (first, 0o600)] {
        var info = stat()
        try check(lstat(url.path, &info) == 0 && info.st_uid == geteuid() && info.st_mode & 0o777 == mode_t(mode))
    }
    let journal = logs.appendingPathComponent("trash-\(id.uuidString).jsonl")
    try Data("journal".utf8).write(to: journal)
    let failed = try OrphanDiagnosticLog.save(directory: logs, root: target.path, mediaRoot: nil,
                                              lines: ["ERROR 読取失敗"], completed: false)
    try check(try String(contentsOf: failed, encoding: .utf8).hasSuffix("ERROR 読取失敗\nEND Scan incomplete\n"))
    try check(try save(logs) != first)
    try refused { try save(logs, id) }
    let link = base.appendingPathComponent("alias")
    try fm.createSymbolicLink(at: link, withDestinationURL: logs)
    try refused { try save(link.appendingPathComponent("child")) }
    try check(!fm.fileExists(atPath: logs.appendingPathComponent("child").path))
    let linkID = UUID()
    try fm.createSymbolicLink(at: logs.appendingPathComponent("diagnosis-\(linkID.uuidString).log"), withDestinationURL: first)
    try refused { try save(logs, linkID) }
    let shared = base.appendingPathComponent("shared")
    try fm.createDirectory(at: shared, withIntermediateDirectories: false)
    try check(chmod(shared.path, 0o755) == 0)
    try refused { try save(shared) }

    try refused {
        try OrphanDiagnosticLog.save(directory: logs, root: target.path, mediaRoot: media.path, lines: lines,
                                     write: { _, _ in throw POSIXError(.ENOSPC) })
    }
    try refused {
        try OrphanDiagnosticLog.save(directory: logs, root: target.path, mediaRoot: media.path, lines: lines,
                                     write: { try $0.write(contentsOf: $1.dropLast()) })
    }
    // Even an exact copy at the expected path is not the file that was opened.
    let swappedID = UUID()
    let swapped = logs.appendingPathComponent("diagnosis-\(swappedID.uuidString).log")
    let moved = base.appendingPathComponent("moved.log")
    try refused {
        try OrphanDiagnosticLog.save(directory: logs, root: target.path, mediaRoot: media.path, lines: lines,
                                     runID: swappedID, write: { stream, bytes in
            try stream.write(contentsOf: bytes)
            try fm.moveItem(at: swapped, to: moved)
            try fm.copyItem(at: moved, to: swapped)
        })
    }
    try check(try Data(contentsOf: moved) == Data(contentsOf: swapped))
    try check(try String(contentsOf: first, encoding: .utf8) == before)
    try check(try String(contentsOf: journal, encoding: .utf8) == "journal")
    print("PASS diagnostic logs: private, unique, isolated, checked writes, no overwrite or link traversal")
}
