import Foundation
import Darwin

// The receipt is addressed by its own digest. File names are derived from the
// ordered selection, never taken from a reply, a path argument or the receipt.
struct PreparedWrite {
    let id:String, job:String, selection:String, profile:String, seed:String, binding:String
    let hashes:[String]
    static func load(_ id:String) throws -> PreparedWrite {
        guard id.utf8.count == 64, id.allSatisfy(\.isHexDigit),
              let bytes = try readPersonalFile(jobs.appendingPathComponent("ready-"+id+".json")),
              digest(bytes) == id, let row = try? jsonObject(bytes),
              row["commit"] as? String == buildCommit,
              let job = row["job"] as? String, UUID(uuidString:job) != nil,
              let selection = row["selection"] as? String, let profile = row["profile"] as? String,
              let seed = row["seed"] as? String, let binding = row["binding"] as? String,
              let hashes = row["hashes"] as? [String] else { throw changed }
        return Self(id:id,job:job,selection:selection,profile:profile,seed:seed,binding:binding,hashes:hashes)
    }
    static let changed = Failure(message:"Prepared files or inputs changed. Prepare again.",code:"preparation.changed")
}
