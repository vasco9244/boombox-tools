import Foundation
import Darwin

extension Response {
    // One request per gate. Never accept buffered terminal input, an argument
    // or a reply meant for a preceding gate. Revalidate before doing the work.
    @discardableResult func confirmEvent(_ kind:String) throws -> String {
        let nonce = UUID().uuidString
        let stopped = Failure(message:"Approval missing or invalid. Cancelled.",exitCode:130,code:"approval.cancelled")
        var info = stat()
        guard events, approvals, fstat(0,&info) == 0, info.st_mode & S_IFMT == S_IFIFO else { throw stopped }
        send("approval",["kind":kind,"request_id":nonce,"plan":payload])
        var bytes = Data()
        while bytes.count < 4096 {
            try cancellation.check()
            var input = pollfd(fd:0,events:Int16(POLLIN),revents:0)
            let result = poll(&input,1,100)
            if result == 0 || (result < 0 && errno == EINTR) { continue }
            var byte:UInt8 = 0
            guard result > 0, read(0,&byte,1) == 1 else { throw stopped }
            if byte == 10 {
                guard let reply = try? jsonObject(bytes), reply["run_id"] as? String == runID,
                      reply["request_id"] as? String == nonce, reply["kind"] as? String == kind,
                      let value = reply["answer"] as? String,
                      (kind == "choice" ? ["add","empty"].contains(value) : value == "yes") else { throw stopped }
                try cancellation.check()
                return value
            }
            bytes.append(byte)
        }
        throw stopped
    }
}

func printPlan(_ plan:Object) {
    guard let folder = plan["destination"] as? String, let add = plan["add"] as? Object, let empty = plan["empty"] as? Object else { return }
    report("Output folder  \(clean(folder))")
    report("Profile  \(clean(plan["profile"] as? String ?? "")) / \(plan["layout"]!) / \(plan["order"]!)")
    report("Selection  \(plan["selected"]!) / new recordings \(plan["new_recording_count"]!) / seconds \(plan["recording_duration_seconds"]!)")
    report("Add  new \(add["new"]!), verified \(add["existing"]!), convert \(add["conversions"]!). Keep all existing files. \(add["reason"]!)")
    report("Empty and write  delete \(empty["music"]!) audio, \(empty["other"]!) other \(clean(empty["details"] as? String ?? "")), \(empty["folders"]!) folders. Write \(empty["new"]!), convert \(empty["conversions"]!). \(empty["reason"]!)")
    for row in plan["items"] as? [Object] ?? [] {
        let input = (row["input_audio"] as? Object)?["codec"] as? String ?? "?"
        let output = (row["output_audio"] as? Object)?["codec"] as? String ?? "?"
        report(clean("\(row["write_ordinal"]!)  \(row["title"]!)  \(row["action"]!) \(row["reason"]!)  \(input) → \(output)  \(row["operation"] ?? "?") \(row["format_reason"] ?? "?")  \(row["relative_path"] ?? "?")"))
    }
}
