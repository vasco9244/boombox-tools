import Foundation
import Darwin
struct Failure:Error { let message:String, code:String }
struct Result { var payload = [String:Int64]() }
var response = Result()
@main struct SpaceChecks {
    static func main() throws {
        let fd = open(CommandLine.arguments[1],O_RDONLY|O_DIRECTORY)
        defer { close(fd) }
        let fs = try OutputSpace(fd:fd)
        let u = Int64(CommandLine.arguments[2])!
        precondition(u == fs.unit)
        for value:Int64 in [0,1,u-1,u,u+1,2*u-1,2*u,2*u+1,1<<40] {
            let bytes = try fs.allocated(value)
            precondition(bytes >= value && bytes-value < u && bytes%u == 0)
            print(value,bytes)
        }
        precondition((try? fs.allocated(Int64.max)) == nil)
        precondition((try? OutputSpace.sum(Int64.max,1)) == nil)
        var budget = OutputBudget(fs)
        for i in 0..<2000 { try budget.include(size:1,parts:["A",String(i)]) }
        precondition(budget.audio == 2000*u)
        print("PASS",u,budget.audio,try budget.total())
    }
}
