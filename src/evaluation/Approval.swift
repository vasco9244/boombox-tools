import Foundation
import Darwin

extension Response {
    // One request per gate. Never accept buffered terminal input, an argument
    // or a reply meant for a preceding gate. Revalidate before doing the work.
    func confirmEvent(_ kind:String, label:String? = nil) throws {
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
                      value.utf8.elementsEqual((label ?? "yes").utf8) else { throw stopped }
                try cancellation.check()
                return
            }
            bytes.append(byte)
        }
        throw stopped
    }
}
