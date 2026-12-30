import Foundation
import SQLite3
import Darwin

// One operation, one library, no link to the external recording volume.
// A write reservation spans the final duplicate check and registration.
// Music and SQLite cannot commit atomically: never undo a Music registration.
final class ImportHistory {
    static let table = """
        CREATE TABLE IF NOT EXISTS imports(
          library_id TEXT NOT NULL, kind TEXT NOT NULL, input_key TEXT NOT NULL,
          track_id TEXT NOT NULL, registered_at INTEGER NOT NULL,
          PRIMARY KEY(library_id,kind,input_key)) WITHOUT ROWID
        """
    private let library:String
    private let url = cacheDir.appendingPathComponent("cache.sqlite3")
    private var db:OpaquePointer?
    private var keys = [String]()
    private var identity:(dev_t,ino_t)?
    private var available = false
    private let failure = MusicImportError("Cannot verify import history. Check the cache, permissions and concurrent operations.")
    private let dry:Bool
    private(set) var previous:String?
    private var transient:sqlite3_destructor_type { unsafeBitCast(-1,to:sqlite3_destructor_type.self) }

    init(library:String,dry:Bool) throws {
        self.library = library
        self.dry = dry
        guard !library.isEmpty, !library.utf8.contains(0) else { throw failure }
        if try entryInfo(cacheDir) == nil && dry { return }
        try realDirectory(cacheDir,create:!dry)
        let prior = try entryInfo(url)
        for suffix in ["-journal","-wal","-shm"] where try entryInfo(URL(fileURLWithPath:url.path+suffix)) != nil {
            throw failure
        }
        if let st = prior {
            guard st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1, st.st_size >= 100 else { throw failure }
            // Reject WAL before opening: even a read could create -shm.
            let file = try FileHandle(forReadingFrom:url)
            defer { try? file.close() }
            guard let header = try file.read(upToCount:20), header.count == 20, header[18] == 1, header[19] == 1 else { throw failure }
        } else if dry { return }
        let flags = dry ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(url.path,&db,flags | SQLITE_OPEN_NOFOLLOW,nil) == SQLITE_OK,
              let info = try entryInfo(url), info.st_nlink == 1,
              prior == nil || prior?.st_dev == info.st_dev && prior?.st_ino == info.st_ino else { throw failure }
        identity = (info.st_dev,info.st_ino)
        try execute("PRAGMA trusted_schema=OFF")
        guard try scalar("PRAGMA quick_check(1)") == "ok" else { throw failure }
        if prior != nil {
            if let type = try scalar("SELECT type FROM sqlite_master WHERE name='imports'") {
                guard type == "table",
                      try scalar("SELECT group_concat(name,',') FROM (SELECT name FROM pragma_table_info('imports') WHERE pk>0 ORDER BY pk)") == "library_id,kind,input_key"
                else { throw failure }
                available = true
            } else {
                guard try scalar("SELECT type FROM sqlite_master WHERE name='takes'") == "table" else { throw failure }
            }
        }
        if !dry && !available {
            try execute("BEGIN IMMEDIATE")
            try execute(Self.table)
            try execute("COMMIT")
            available = true
        }
    }
    deinit { sqlite3_close(db) }

    private func execute(_ sql:String) throws {
        guard sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK else { throw failure }
    }
    private func scalar(_ sql:String, _ values:[String] = []) throws -> String? {
        var q:OpaquePointer?
        defer { sqlite3_finalize(q) }
        guard sqlite3_prepare_v2(db,sql,-1,&q,nil) == SQLITE_OK else { throw failure }
        for (i,value) in values.enumerated() {
            guard !value.isEmpty,!value.utf8.contains(0),
                  sqlite3_bind_text(q,Int32(i+1),value,-1,transient) == SQLITE_OK else { throw failure }
        }
        let step = sqlite3_step(q)
        if step == SQLITE_DONE { return nil }
        guard step == SQLITE_ROW, sqlite3_column_type(q,0) == SQLITE_TEXT,
              let bytes = sqlite3_column_text(q,0),let value = String(bytes:UnsafeBufferPointer(start:bytes,count:Int(sqlite3_column_bytes(q,0))),encoding:.utf8),
              !value.isEmpty, value.utf8.count == sqlite3_column_bytes(q,0),
              sqlite3_step(q) == SQLITE_DONE else { throw failure }
        return value
    }
    private func checkFile() throws {
        guard let info = try entryInfo(url), info.st_nlink == 1,
              info.st_dev == identity?.0, info.st_ino == identity?.1 else { throw failure }
    }
    private func lookup() throws -> String? {
        try checkFile()
        return try scalar("""
            SELECT CASE WHEN typeof(registered_at)='integer' AND registered_at>0 THEN track_id END
            FROM imports WHERE library_id=? AND kind=? AND input_key=?
            """,keys)
    }
    func select(kind:String,key:String) throws {
        if let db, sqlite3_get_autocommit(db) == 0 { try execute("ROLLBACK") }
        keys = [library,kind,key]
        previous = available ? try lookup() : nil
        if let id = previous {
            #if EVALUATION_FIXTURES
            guard let value = UInt64(id), value > 0, String(value) == id else { throw failure }
            #else
            guard id.utf8.count == 16, let value = UInt64(id,radix:16), value > 0 else { throw failure }
            #endif
        }
    }
    func reserve() throws {
        guard !dry, available, keys.count == 3 else { throw failure }
        try execute("BEGIN IMMEDIATE")
        guard try lookup() == previous else { throw failure }
    }
    func confirm(_ id:String) throws {
        guard let db, !dry, sqlite3_get_autocommit(db) == 0 else { throw failure }
        try checkFile()
        _ = try scalar("""
            INSERT INTO imports(library_id,kind,input_key,track_id,registered_at)
            VALUES(?,?,?,?,unixepoch()) ON CONFLICT(library_id,kind,input_key)
            DO UPDATE SET track_id=excluded.track_id,registered_at=excluded.registered_at
            """,keys+[id])
        guard sqlite3_changes(db) == 1, try lookup() == id else { throw failure }
        try execute("COMMIT")
        try checkFile()
    }
}
