import Foundation
import Darwin
import iTunesLibrary

struct Failure: LocalizedError {
    let message: String
    var exitCode: Int32 = 1
    var code = "query.failed"
    var candidates: [MusicCollection] = []
    var errorDescription: String? { message }
}

func report(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
let fm = FileManager.default
let runID = UUID().uuidString.lowercased()

func json(_ value: Any?) -> Any { value ?? NSNull() }
func collectionData(_ value: MusicCollection) -> [String: Any] {
    ["kind": value.kind.rawValue, "id": value.id, "name": value.name,
     "artist": json(value.albumArtist), "display_artist": json(value.artist.isEmpty ? nil : value.artist),
     "count": value.count]
}

func collectionText(_ value: MusicCollection) -> String {
    guard value.kind == .album else { return value.description }
    return value.description + " / Album artist: " + clean(value.albumArtist ?? "unknown")
}

let sourceHeadings = ["元音源の周波数", "ビット深度", "サンプル形式"]
func seconds(_ value: Double?) -> String { value.map { String($0) } ?? "unknown" }
func duration(_ track: Track) -> Double? { track.totalTime > 0 ? track.totalTime : nil }
func referenceColumns(_ track: Track) -> [String] {
    [track.originalDisc > 0 ? String(track.originalDisc) : "unknown",
     track.originalTrack > 0 ? String(track.originalTrack) : "unknown"]
}
func printColumns(_ columns: [String]) { print(columns.joined(separator: "\t")) }

func trackData(_ track: Track, ordinal: Int, source: SourceFormat) -> [String: Any] {
    ["id": track.id, "title": track.title, "ordinal": ordinal,
     "disc": json(track.originalDisc > 0 ? track.originalDisc : nil),
     "track": json(track.originalTrack > 0 ? track.originalTrack : nil),
     "duration_seconds": json(duration(track)),
     "source_sample_rate_hz": json(source.rate), "source_bit_depth": json(source.depth),
     "source_sample_format": json(source.format?.rawValue)]
}

func emit(_ type: String, _ data: [String: Any]) throws {
    let envelope: [String: Any] = ["schema_version": "1.0", "command": "boombox-tracks",
                                   "run_id": runID, "type": type, "data": data]
    var bytes = try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
    bytes.append(10)
    try FileHandle.standardOutput.write(contentsOf: bytes)
}

enum ProcessingAction: String, CaseIterable {
    case export, record, excluded, review

    var label: String {
        switch self {
        case .export: return "Export"
        case .record: return "Record"
        case .excluded: return "Excluded"
        case .review: return "Review"
        }
    }
}

enum TrackOutput: String { case text, tsv, json }

func clockTime(_ seconds: Double?) -> String {
    guard let seconds, seconds >= 0, let whole = Int(exactly: seconds.rounded(.down)) else { return "unknown" }
    let minutes = whole / 60
    let tail = String(format: "%02d", whole % 60)
    if minutes < 60 { return "\(minutes):\(tail)" }
    return "\(minutes / 60):" + String(format: "%02d", minutes % 60) + ":\(tail)"
}

struct ProcessingRow {
    let ordinal: Int
    let plan: Plan
    let action: ProcessingAction
    let reason: String
    let source: SourceFormat

    init(ordinal: Int, plan: Plan, source: SourceFormat) {
        self.ordinal = ordinal
        self.plan = plan
        self.source = source
        if plan.source != nil {
            do { try validateBounds(plan.track); action = .export; reason = "" }
            catch { action = .review; reason = error.localizedDescription }
        } else if plan.recordingProtection.recordingSkipReason(musical: plan.track.song) == nil {
            action = .record; reason = plan.reason
        } else {
            action = plan.needsReview || (plan.track.song && plan.protection.isProtected) ? .review : .excluded
            reason = plan.reason
        }
    }
    var data: [String: Any] {
        var row = trackData(plan.track, ordinal: ordinal, source: source)
        row["action"] = action.rawValue
        row["reason"] = json(reason.isEmpty ? nil : reason)
        return row
    }
}

func trackQuery(_ tracks: [Track], collection: MusicCollection, output: TrackOutput, lookup: inout SourceFormatLookup) throws {
    try Events.active?.selection(collection,tracks)
    let rows = try makePlans(tracks).enumerated().map { index, plan in
        try cancellation.check()
        Events.active?.progress("source_format",index,tracks.count,"tracks")
        return ProcessingRow(ordinal: index + 1, plan: plan, source: try lookup.read(plan.track))
    }
    var counts = Dictionary(uniqueKeysWithValues: ProcessingAction.allCases.map { ($0.rawValue, 0) })
    var total: Double? = 0, recording: Double? = 0
    for row in rows {
        counts[row.action.rawValue, default: 0] += 1
        let track = row.plan.track
        total = total.flatMap { track.totalTime > 0 ? $0 + track.totalTime : nil }
        if row.action == .record {
            let end = track.trimEnd ?? track.totalTime
            let duration = end - track.startTime
            let valid = (try? validateBounds(track)) != nil && duration > 0
            recording = recording.flatMap { valid ? $0 + duration : nil }
        }
    }
    if let e = Events.active {
        e.progress("source_format",tracks.count,tracks.count,"tracks")
        for row in rows {
            try cancellation.check()
            var data = row.data
            data["occurrence"] = e.occurrence(row.ordinal)
            e.item(row.ordinal,"planned",row.plan.source != nil && row.action == .review ? "audio.bounds" : row.plan.reasonCode,data)
        }
        e.summary["actions"] = counts
        e.summary["duration_seconds"] = json(total)
        e.summary["recording_seconds"] = json(recording)
        return
    }
    switch output {
    case .json:
        try emit("query", ["operation": "tracks", "collection": collectionData(collection), "items": rows.map(\.data),
                           "counts": counts, "track_count": tracks.count, "total_duration_seconds": json(total),
                           "recording_duration_seconds": json(recording)])
    case .text:
        try printTrackTable(rows, counts: counts, total: total, recording: recording)
        if UIMessage.verbose {
            for row in rows {
                report("INFO [\(row.ordinal)] ID \(clean(row.plan.track.id)) / \(row.action.rawValue) / \(clean(row.reason))")
            }
        }
    case .tsv:
        let album = collection.kind == .album
        let prefix = album ? ["No", "Disc", "Track", "Title"] : ["No", "Title"]
        printColumns(prefix + sourceHeadings + ["演奏時間（秒）", "ID"] + (album ? [] : ["Disc", "Track"]) + ["Action", "判定理由"])
        for row in rows {
            let track = row.plan.track
            var columns = [String(row.ordinal)]
            if album { columns += [String(track.originalDisc), String(track.originalTrack)] }
            columns += [clean(track.title)] + row.source.textColumns + [seconds(duration(track)), track.id]
            if !album { columns += referenceColumns(track) }
            printColumns(columns + [row.action.rawValue, clean(row.reason)])
        }
        report("Tracks\t\(tracks.count)")
        for action in ProcessingAction.allCases { report("\(action.rawValue) (tracks)\t\(counts[action.rawValue, default: 0])") }
        report("Total seconds\t" + seconds(total))
        report("Recording seconds\t" + seconds(recording))
    }
}

func run(jsonMode: inout Bool) throws {
    var args = Array(CommandLine.arguments.dropFirst())
    if args.first == "--events" {
        args.removeFirst()
        Events.start("tracks","selection")
        guard !args.prefix(while: { $0 != "--" }).contains(where: { ["--format","--list","--self-test"].contains($0) }) else {
            throw Failure(message:"Cannot combine selection events with a list or format option.",exitCode:2)
        }
    }
    if args == ["--self-test"] { try testCollectionSelection(); return }
    let fixture = try takeFixtureDirectory(&args)
    // Recognize the requested response format even if another option is invalid.
    let flags = Array(args.prefix { $0 != "--" })
    jsonMode = zip(flags, flags.dropFirst()).contains { $0.0 == "--format" && $0.1 == "json" }
    var kind: CollectionKind?, id: String?, format: TrackOutput?
    var list = false, literal = false, nonInteractive = false
    while let flag = args.first, flag.hasPrefix("--") {
        args.removeFirst()
        if flag == "--" { literal = true; break }
        switch flag {
        case "--album","--playlist","--album-id","--playlist-id":
            try parseCollectionSelector(flag, &args, kind: &kind, id: &id)
        case "--list" where !list: list = true
        case "--non-interactive" where !nonInteractive: nonInteractive = true
        case "--format":
            guard format == nil, let value = args.first, let requested = TrackOutput(rawValue: value) else {
                throw Failure(message: "Specify one --format text/tsv/json.", exitCode: 2)
            }
            format = requested
            args.removeFirst()
        default: throw Failure(message: "Unknown option \(flag)", exitCode: 2)
        }
    }
    let name = try collectionName(args, id: id, literal: literal)
    guard !list || format != .tsv else { throw Failure(message: "TSV requires a track list.", exitCode: 2) }
    if jsonMode, let id, id.range(of: #"^[0-9A-F]{16}$"#, options: .regularExpression) == nil {
        throw Failure(message: "Persistent IDs contain 16 hexadecimal digits.", exitCode: 2)
    }
    Events.active?.progress("library")
    let collections = try loadCollections(fixture: fixture)
    let matches = filteredCollections(collections, kind: kind, id: id, name: name)
    if list {
        if jsonMode { try emit("query", ["operation": "collections", "items": matches.map(collectionData)]) }
        else { for collection in matches { print(collectionText(collection)) } }
        return
    }
    guard !matches.isEmpty else { throw Failure(message: "No matching album or playlist.", code: "selection.not_found") }
    if (jsonMode || nonInteractive || Events.active != nil) && matches.count > 1 {
        throw Failure(message: "Multiple matches. Specify an ID.", code: "selection.ambiguous", candidates: matches)
    }
    let choice = matches[try collectionChoice(matches.map { $0.description })]
    let (selected, tracks) = try choice.resolved(in: collections)
    if !jsonMode { report("INFO Selection:  " + collectionText(selected)) }
    var lookup = SourceFormatLookup()
    try trackQuery(tracks, collection: selected, output: format ?? .text, lookup: &lookup)
}

var jsonMode = false
do { try run(jsonMode: &jsonMode); try Events.active?.complete() }
catch {
    let failure = error as? Failure
    let interrupted = cancellation.signalNumber
    let code = interrupted.map { 128 + $0 } ?? failure?.exitCode ?? 1
    if let out = Events.active {
        out.reason = failure?.code
        out.fail(error,code)
    } else if jsonMode {
        var issue: [String: Any] = ["code": code == 2 ? "usage.invalid" : failure?.code ?? "query.failed",
                                     "message": error.localizedDescription, "retryable": false]
        if let candidates = failure?.candidates, !candidates.isEmpty {
            issue["details"] = ["candidates": candidates.map(collectionData)]
        }
        try? emit("result", ["status": interrupted != nil ? "cancelled" : "failed",
                             "reason": interrupted == SIGTERM ? "sigterm" : (code == 130 ? "sigint" : (code == 2 ? "usage" : "failed")), "exit_code": code,
                             "counts": ["succeeded": 0, "skipped": 0, "failed": 0, "cancelled": 0, "pending": 0],
                             "items": [], "artifacts": [], "effects": [], "errors": [issue]])
    } else { report("ERROR \(error.localizedDescription)") }
    exit(code)
}
