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
        // Darwin poll may time out on a closed named FIFO. Probe with a
        // nonblocking read so EOF and an open, idle writer stay distinct.
        let flags = fcntl(0,F_GETFL)
        guard flags >= 0, fcntl(0,F_SETFL,flags | O_NONBLOCK) == 0 else { throw stopped }
        defer { _ = fcntl(0,F_SETFL,flags) }
        send("approval",["kind":kind,"request_id":nonce,"plan":payload])
        var bytes = Data()
        while bytes.count < 4096 {
            try cancellation.check()
            var byte:UInt8 = 0
            let count = read(0,&byte,1)
            if count < 0 && errno == EINTR { continue }
            if count < 0 && errno == EAGAIN {
                var input = pollfd(fd:0,events:Int16(POLLIN),revents:0)
                if poll(&input,1,100) < 0 && errno != EINTR { throw stopped }
                continue
            }
            guard count == 1 else { throw stopped }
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
    for option in [add,empty] {
        for key in ["required_bytes","total_bytes","total_remaining_bytes","available_bytes","shortfall_bytes"] {
            if let v = option[key], !(v is NSNull) { report("\(key)  \(v)") }
        }
    }
    report("Add  new \(add["new"]!), verified \(add["existing"]!), convert \(add["conversions"]!). Keep all existing files. \(add["reason"]!)")
    if plan["choice_required"] as? Bool == true {
        report("Empty and write  write \(empty["new"]!), convert \(empty["conversions"]!). \(empty["reason"]!)")
    }
    for row in plan["items"] as? [Object] ?? [] {
        let input = (row["input_audio"] as? Object)?["codec"] as? String ?? "?"
        let output = (row["output_audio"] as? Object)?["codec"] as? String ?? "?"
        report(clean("\(row["write_ordinal"]!)  \(row["title"]!)  \(row["action"]!) \(row["reason"]!)  \(input) → \(output)  \(row["operation"] ?? "?") \(row["format_reason"] ?? "?")  \(row["relative_path"] ?? "?")"))
    }
}
