import Foundation
import CryptoKit

// Occurrences are scoped to the complete ordered selection, including playback
// ranges. Item IDs, on the other hand, have no meaning outside a single run.
extension Events {
    func selection(_ selected: MusicCollection, _ tracks: [Track]) throws {
        let rows: [[Any]] = tracks.map { t in
            [t.id,t.title,t.song,t.protected,t.location?.absoluteString ?? "",t.startTime,t.stopTime,t.totalTime]
        }
        let bytes = try JSONSerialization.data(withJSONObject:[selected.kind.rawValue,selected.id,rows] as [Any])
        let key = SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
        summary["selection"] = key
        send("plan",["selection":key,"collection_id":selected.id,"kind":selected.kind.rawValue,"tracks":tracks.count])
    }
    func occurrence(_ n: Int) -> String { "\(summary["selection"] as? String ?? id):\(n)" }
    func trackPlan(_ n: Int, _ id: String, _ title: String, _ action: String, _ reason: String) {
        send("plan",["item_id":itemID(n),"ordinal":n,"occurrence":occurrence(n),
                     "id":id,"title":title,"action":action,"reason_code":reason])
    }
    func complete() throws {
        try cancellation.check()
        finish(0)
    }
    func fail(_ error: Error, _ code: Int32) {
        if code == 130 || code == 143 {
            send("stop_requested",["signal":Int(code - 128)])
        } else if !reportedError {
            issue(reason ?? (code == 2 ? "usage.invalid":"operation.failed"),error.localizedDescription)
        }
        finish(code)
    }
    func coverWarning(_ code: String) {
        issue(code,"Could not apply artwork. Keeping original audio and image.",warning:true)
    }
}
