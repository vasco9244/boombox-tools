import Foundation

@main struct TestReferences {
    static func main() throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let cases = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let api = OrphanReference(id: try OrphanReferences.apiID(NSNumber(value: UInt64.max)),
                                  title: "A", album: "", disc: 0, track: 1, path: "/fixture/音\n源.m4a",
                                  cloud: false, music: false, playlistID: nil, playlistName: nil, playlistKind: nil)
        func data(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
        func joined(_ value: Any) throws -> OrphanSnapshot {
            try OrphanReferences.joined(api: [api], mediaRoot: "/fixture", reply: data(value))
        }
        func rejects(_ expected: String, _ body: () throws -> Void) {
            do { try body(); fatalError("Expected refusal: \(expected)") }
            catch { precondition(error.localizedDescription.localizedCaseInsensitiveContains(expected), error.localizedDescription) }
        }
        let snap = try joined(cases["full"]!)
        precondition(snap.references.count == 3 && snap.references[1].id == "FFFFFFFFFFFFFFFF")
        precondition(snap.references[1].path == api.path && snap.references[1].title == "曲\n名")
        precondition(snap.references[2].id == "FFFFFFFFFFFFFFFE" && snap.references[2].playlistName == "List")
        let light = try data(cases["light"]!)
        let metrics = OrphanMetrics()
        try OrphanReferences.validateCurrent(snap, mediaRoot: "/fixture", reply: light, metrics: metrics)
        precondition(metrics.samples["playlistPass"]?.calls == 2 && metrics.samples["fileColumn"]?.calls == 4)
        rejects("changed") { try OrphanReferences.validateCurrent(snap, mediaRoot: "/different", reply: light) }
        for (key, reason) in ["denied": "denied", "timeout": "timed out", "missing": "incomplete", "failed": "failed", "changed": "changed"] {
            rejects(reason) { _ = try joined(cases[key]!) }
        }
        let mixed = try joined(cases["mixed"]!)
        precondition(mixed.references.suffix(3).map(\.path) == ["/fixture/a.mp3", nil, "/fixture/b.mp3"])
        precondition(mixed.references[mixed.references.count - 2].id == "FFFFFFFFFFFFFFFC")
        let remote = try joined(cases["remote"]!)
        precondition(remote.references.last?.path == nil && remote.references.last?.playlistID != nil)
        rejects("changed") { _ = try joined(cases["mismatch"]!) }
        rejects("incomplete") { _ = try joined(cases["partial"]!) }
        var reply = cases["full"] as! [String: Any]
        var groups = reply["groups"] as! [[String: Any]]
        var rows = groups[0]["rows"] as! [[String: Any]]
        rows[0]["id"] = "00000000000000AB"
        groups[0]["rows"] = rows
        reply["groups"] = groups
        rejects("common") { _ = try joined(reply) }
        groups[0]["rows"] = []
        groups[0]["count"] = 0
        reply["groups"] = groups
        rejects("incomplete") { _ = try joined(reply) }
        rejects("incomplete") { _ = try joined(["status":"ok", "groups":[]]) }
        rejects("differ") {
            _ = try OrphanReferences.root(api: url.deletingLastPathComponent(), configured: url.deletingLastPathComponent().deletingLastPathComponent().absoluteString)
        }
        print("PASS API and JXA origins, high-bit IDs, partial reads, permission, timeout, instability and library mismatch")
    }
}
