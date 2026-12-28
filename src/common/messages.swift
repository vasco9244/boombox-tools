import Foundation

enum UIMessage {
    static let quiet = ProcessInfo.processInfo.environment["BOOMBOX_DETAIL"] == "quiet"
    static let verbose = ProcessInfo.processInfo.environment["BOOMBOX_DETAIL"] == "verbose"
}

// Presentation only. Session, event and log status codes are independent.
struct TrackResults {
    var saved = 0
    var verified = 0
    var excluded = 0
    var failed = 0
    var pending = 0
    var interrupted = 0
    var uncertain = 0
    var sample = false

    var summary: String {
        var text = "SUMMARY \(sample ? "SAMPLE" : "SAVED") \(saved) / VERIFIED \(verified) / EXCLUDED \(excluded) / FAILED \(failed) / PENDING \(pending)"
        if interrupted > 0 { text += " / INTERRUPTED \(interrupted)" }
        if uncertain > 0 { text += " / UNCONFIRMED \(uncertain)" }
        return text
    }

    func retry(session: String?) -> String? {
        if sample { return "INFO Samples are not completed tracks. Check the cause and retry with --test or your original --seconds options. --resume records full tracks." }
        guard let session else { return nil }
        return "INFO Check the cause. Preview with --dry-run --resume before resuming full recording with --resume. Session: \(session)"
    }

    static func stoppedRecording(targets: [Int], width: Int, saved: Set<Int>, verified: Set<Int>,
                                 skipped: Int, stopped: Int?, cancelled: Bool, uncertain: Bool,
                                 samples: Bool, details: String?, session: String?, report: (String) -> Void) {
        func number(_ n: Int) -> String { String(format: "%0*d", width, n) }
        func ranges(_ ordinals: [Int]) -> String {
            var result = [String]()
            var rest = ordinals[...]
            while let first = rest.popFirst() {
                var last = first
                while rest.first == last + 1 { last = rest.removeFirst() }
                result.append(first == last ? number(first) : number(first) + "-" + number(last))
            }
            return result.isEmpty ? "-" : result.joined(separator: ", ")
        }
        guard !targets.isEmpty else { return }
        let rest = targets.filter { !verified.contains($0) && !saved.contains($0) && $0 != stopped }
        let active = stopped.map { !verified.contains($0) && !saved.contains($0) } ?? false
        let results = TrackResults(saved: saved.count, verified: verified.count, excluded: skipped,
            failed: active && !cancelled && !uncertain ? 1 : 0, pending: rest.count,
            interrupted: active && cancelled && !uncertain ? 1 : 0, uncertain: active && uncertain ? 1 : 0, sample: samples)
        report(results.summary)
        report("INFO \(samples ? "SAMPLE" : "SAVED") [\(ranges(saved.sorted()))] / PENDING [\(ranges(rest))]")
        if !verified.isEmpty { report("INFO Previously completed and verified on resume [\(ranges(verified.sorted()))]") }
        if let details { report("INFO Detailed log: \(details)") }
        if uncertain || session == nil {
            report("WARN Save status uncertain. Keep the audio, log and session. Check them before retrying.")
        }
        if let hint = results.retry(session: session) {
            report(hint)
        }
    }
}
