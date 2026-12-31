import Darwin
import Foundation

// Query the held destination, not the staging disk. f_iosize is an I/O hint.
struct OutputSpace {
    static let unknown = Failure(message:"Cannot determine output allocation. Check the destination and retry.",code:"capacity.unknown")
    let unit:Int64, free:Int64, filesystem:String
    init(fd:Int32) throws {
        var fs = statfs()
        guard fstatfs(fd,&fs) == 0, fs.f_bsize > 0, fs.f_bavail <= fs.f_blocks,
              let blocks = Int64(exactly:fs.f_bavail) else { throw Self.unknown }
        unit = Int64(fs.f_bsize)
        filesystem = withUnsafeBytes(of:&fs.f_fstypename) { String(decoding:$0.prefix(while:{$0 != 0}),as:UTF8.self) }
        guard !filesystem.isEmpty, blocks <= Int64.max/unit else { throw Self.unknown }
        free = blocks*unit
        #if EVALUATION_FIXTURES
        if environment["BB_TEST_UNKNOWN_ALLOCATION"] == "1" { throw Self.unknown }
        #endif
    }
    static func sum(_ a:Int64,_ b:Int64) throws -> Int64 {
        guard a >= 0, b >= 0, a <= Int64.max-b else { throw unknown }
        return a+b
    }
    func allocated(_ size:Int64) throws -> Int64 {
        guard size >= 0 else { throw Self.unknown }
        return try Self.sum(size,(unit-size%unit)%unit)
    }
    // Only count ordinary, unique allocations on non-sharing volumes.
    // APFS clones/snapshots and remote quotas make st_blocks unsafe credit.
    func credit(_ st:stat) throws -> Int64 {
        guard filesystem == "exfat" || filesystem == "msdos",
              st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
              st.st_blocks > 0, st.st_blocks <= Int64.max/512 else { return 0 }
        return try min(allocated(st.st_size),st.st_blocks*512/unit*unit)
    }
    func check(fd:Int32, required:Int64, recovered:Int64 = 0) throws {
        let live = try OutputSpace(fd:fd)
        guard live.unit == unit, live.filesystem == filesystem else { throw Self.unknown }
        // Do not count a concurrent increase in free space twice.
        let usable = try Self.sum(min(live.free,free),recovered)
        response.payload["available_bytes"] = usable
        response.payload["reclaimable_bytes"] = recovered
        guard usable >= required else {
            throw Failure(message:"Insufficient usable space. Free space or choose another folder.",code:"capacity.insufficient")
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
