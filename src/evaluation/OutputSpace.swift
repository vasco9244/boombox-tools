import Darwin
import Foundation

// Query the held destination, not the staging disk. f_iosize is an I/O hint.
struct OutputSpace {
    static let unknown = Failure(message:"Cannot determine output allocation. Check the destination and retry.",code:"capacity.unknown")
    let unit:Int64, total:Int64?, free:Int64?, filesystem:String
    init(fd:Int32, afterErase:Bool = false) throws {
        var fs = statfs()
        guard fstatfs(fd,&fs) == 0, fs.f_bsize > 0 else { throw Self.unknown }
        unit = Int64(fs.f_bsize)
        filesystem = withUnsafeBytes(of:&fs.f_fstypename) { String(decoding:$0.prefix(while:{$0 != 0}),as:UTF8.self) }
        guard !filesystem.isEmpty else { throw Self.unknown }
        func bytes(_ blocks:UInt64, _ size:Int64) -> Int64? {
            guard let n = Int64(exactly:blocks), n <= Int64.max/size else { return nil }
            return n*size
        }
        var t = fs.f_blocks > 0 ? bytes(fs.f_blocks,unit) : nil
        var f = fs.f_bavail <= fs.f_blocks ? bytes(fs.f_bavail,unit) : nil
        #if EVALUATION_FIXTURES
        if environment["BB_TEST_UNKNOWN_ALLOCATION"] == "1" { throw Self.unknown }
        // Fixture limits can only reduce reported capacity, never grant extra space.
        if let v = environment["BB_TEST_TOTAL"] { t = Int64(v).flatMap { $0 >= 0 && $0 <= (t ?? -1) ? $0 : nil } }
        if let v = environment[afterErase ? "BB_TEST_AFTER_FREE":"BB_TEST_FREE"] {
            f = Int64(v).flatMap { $0 >= 0 && $0 <= (f ?? -1) ? $0 : nil }
        }
        #endif
        total = t
        free = f
    }
    static func sum(_ a:Int64,_ b:Int64) throws -> Int64 {
        guard a >= 0, b >= 0, a <= Int64.max-b else { throw unknown }
        return a+b
    }
    func allocated(_ size:Int64) throws -> Int64 {
        guard size >= 0 else { throw Self.unknown }
        return try Self.sum(size,(unit-size%unit)%unit)
    }
    struct Balance {
        let remaining:Int64?
        var shortfall:Int64? { remaining.map { max(0,-$0) } }
        var reason:String {
            guard let remaining else { return "capacity.unknown" }
            return remaining < 0 ? "capacity.insufficient" : ""
        }
        init(_ available:Int64?, required:Int64) { remaining = available.map { $0-required } }
    }
    func check(fd:Int32, required:Int64, phase:String) throws {
        let before = phase == "before_erase"
        response.payload["capacity_phase"] = phase
        response.payload["available_bytes"] = nil
        response.payload["shortfall_bytes"] = nil
        let live = try OutputSpace(fd:fd,afterErase:phase == "after_erase")
        guard live.unit == unit, live.filesystem == filesystem else { throw Self.unknown }
        guard let value = before ? live.total : live.free else { throw Self.unknown }
        let balance = Balance(value,required:required)
        if before {
            response.payload["total_bytes"] = value
            response.payload["total_remaining_bytes"] = balance.remaining
        } else {
            response.payload["available_bytes"] = value
        }
        response.payload["shortfall_bytes"] = balance.shortfall
        guard balance.reason.isEmpty else {
            throw Failure(message:"Insufficient capacity. Choose another folder and retry.",code:balance.reason)
        }
    }
}

struct OutputBudget {
    let space:OutputSpace
    private(set) var audio:Int64 = 0
    private(set) var overhead:Int64 = 0
    private var folders = Set<[String]>()
    init(_ space:OutputSpace) { self.space = space }
    mutating func include(size:Int64, parts:[String]) throws {
        audio = try OutputSpace.sum(audio,space.allocated(size))
        // Reserve a directory growth unit and room for an AppleDouble sidecar
        // per new entry, plus the directory itself for each distinct parent.
        let entry = try OutputSpace.sum(space.unit,space.allocated(4096))
        overhead = try OutputSpace.sum(overhead,entry)
        for depth in 1..<parts.count where folders.insert(Array(parts.prefix(depth))).inserted {
            overhead = try OutputSpace.sum(overhead,OutputSpace.sum(space.unit,entry))
        }
    }
    func total() throws -> Int64 { try OutputSpace.sum(audio,overhead) }
}
