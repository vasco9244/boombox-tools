import Foundation
import Darwin
import AVFoundation
import SQLite3

struct RecordingStore {
    let settings:Settings
    private var db:URL { cacheDir.appendingPathComponent("cache.sqlite3") }
    private let conflict = Failure(message:"Check recording cache consistency. No automatic repair.",code:"cache.review")
    private let unavailable = Failure(message:"Check recording storage and permissions.",code:"cache.unavailable")

    private func database<T>(write:Bool, _ body:(OpaquePointer)throws->T) throws -> T {
        guard (try entryInfo(db)?.st_mode ?? S_IFREG) & S_IFMT == S_IFREG else { throw conflict }
        for suffix in ["-journal","-wal","-shm"] where try entryInfo(URL(fileURLWithPath:db.path+suffix)) != nil { throw conflict }
        var pointer:OpaquePointer?
        let flags = write ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
        let result = sqlite3_open_v2(write ? db.path : db.absoluteString+"?immutable=1",&pointer,flags | SQLITE_OPEN_NOFOLLOW,nil)
        defer { sqlite3_close(pointer) }
        guard result == SQLITE_OK, let conn = pointer else { throw unavailable }
        guard sqlite3_exec(conn,"PRAGMA trusted_schema=OFF",nil,nil,nil) == SQLITE_OK else { throw conflict }
        return try body(conn)
    }

    private func location() throws -> String {
        let dir = settings.recordings
        try realDirectory(dir)
        guard let info = try entryInfo(dir),
              let uuid = try dir.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString else { throw unavailable }
        return "\(uuid):\(info.st_ino)"
    }
    private func validate(_ file:URL) throws {
        guard let st = try entryInfo(file),st.st_mode & S_IFMT == S_IFREG,st.st_nlink == 1,
              let audio = try? AVAudioFile(forReading:file), audio.length > 0 else { throw conflict }
        let f = audio.fileFormat.streamDescription.pointee
        guard f.mFormatID == kAudioFormatAppleLossless,f.mFormatFlags == kAppleLosslessFormatFlag_24BitSourceData else { throw conflict }
    }
    func find(_ key:String) throws -> URL? {
        try settings.checkDrive("recording_cache_dir")
        let dir = settings.recordings
        if try entryInfo(dir) != nil {
            try realDirectory(dir)
            guard access(dir.path,R_OK | X_OK) == 0 else { throw unavailable }
        } else if settings.root["recording_cache_dir"] != nil { throw unavailable }
        guard try entryInfo(db) != nil else {
            if try entryInfo(dir) != nil, try !fm.contentsOfDirectory(atPath:dir.path).isEmpty { throw conflict }
            return nil
        }
        try realDirectory(cacheDir)
        return try database(write:false) { conn in
            // Import can create its own table first. A missing takes table
            // must never mask the loss of the index for a nonempty directory.
            var schema:OpaquePointer?
            defer { sqlite3_finalize(schema) }
            guard sqlite3_prepare_v2(conn,"SELECT name FROM sqlite_master WHERE type='table' AND name IN ('takes','imports') ORDER BY name DESC",-1,&schema,nil) == SQLITE_OK,
                  sqlite3_step(schema) == SQLITE_ROW, let table = sqlite3_column_text(schema,0) else { throw conflict }
            if String(cString:table) == "imports" {
                guard sqlite3_step(schema) == SQLITE_DONE else { throw conflict }
                if try entryInfo(dir) != nil, try !fm.contentsOfDirectory(atPath:dir.path).isEmpty { throw conflict }
                return nil
            }
            return try verifiedFile(key, in:conn)
        }
    }

    // Use the same read-back checks inside the write transaction, while a
    // failed replacement can still roll back to the previous verified row.
    private func verifiedFile(_ key:String, in conn:OpaquePointer) throws -> URL? {
        var q:OpaquePointer?
        defer { sqlite3_finalize(q) }
        guard sqlite3_prepare_v2(conn,"SELECT file,hash,store,inode,verified FROM takes WHERE id=?",-1,&q,nil) == SQLITE_OK,
              sqlite3_bind_text(q,1,key,-1,transient) == SQLITE_OK else { throw conflict }
        let step = sqlite3_step(q)
        if step == SQLITE_DONE { return nil }
        // Untrusted rows remain review-only. An absent or damaged take in a
        // known location can be recorded again, without deleting the old file.
        guard step == SQLITE_ROW, sqlite3_column_type(q,4) == SQLITE_INTEGER,
              sqlite3_column_int64(q,4) == 1, let f = sqlite3_column_text(q,0), let h = sqlite3_column_text(q,1),
              let s = sqlite3_column_text(q,2), let i = sqlite3_column_text(q,3) else { throw conflict }
        let name = String(cString:f)
        guard let uuid = UUID(uuidString:String(name.dropLast(4))), name == uuid.uuidString+".m4a",
              try location() == String(cString:s) else { throw conflict }
        let url = settings.recordings.appendingPathComponent(name)
        let expected = String(cString:h), inode = String(cString:i)
        guard expected.count == 64, expected.allSatisfy(\.isHexDigit), sqlite3_step(q) == SQLITE_DONE else { throw conflict }
        guard let info = try entryInfo(url) else { return nil }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, String(info.st_ino) == inode else { throw conflict }
        guard try fingerprint(url) == expected else { return nil }
        try validate(url)
        return url
    }
    private var transient:sqlite3_destructor_type { unsafeBitCast(-1,to:sqlite3_destructor_type.self) }

    // Commit the verified copy last. A failed transaction never replaces the previous take.
    func store(_ key:String, _ file:URL) throws {
        try settings.unchanged()
        try settings.checkDrive("recording_cache_dir")
        try validate(file)
        let hash = try fingerprint(file)
        try realDirectory(cacheDir,create:true)
        try realDirectory(settings.recordings,create:settings.root["recording_cache_dir"] == nil)
        let root = try location()
        let dest = settings.recordings.appendingPathComponent(UUID().uuidString+".m4a")
        let dir = open(settings.recordings.path,O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard dir >= 0 else { throw unavailable }
        defer { close(dir) }
        let name = dest.lastPathComponent
        let fd = openat(dir,name,O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw unavailable }
        var committed = false
        // Never sweep unindexed files. Keep both descriptors open so a
        // replacement at either path cannot be mistaken for our new copy.
        defer {
            var owned = stat(), current = stat()
            if !committed, fstat(fd,&owned) == 0,
               fstatat(dir,name,&current,AT_SYMLINK_NOFOLLOW) == 0,
               owned.st_dev == current.st_dev, owned.st_ino == current.st_ino {
                _ = unlinkat(dir,name,0)
            }
            close(fd)
        }
        let src = open(file.path,O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard src >= 0 else { throw unavailable }
        defer { close(src) }
        var owned = stat()
        guard fcopyfile(src,fd,nil,copyfile_flags_t(COPYFILE_DATA)) == 0,
              fsync(fd) == 0, fstat(fd,&owned) == 0 else { throw unavailable }
        try validate(dest)
        guard try fingerprint(dest) == hash, let info = try entryInfo(dest),
              owned.st_dev == info.st_dev, owned.st_ino == info.st_ino, try location() == root else { throw conflict }
        try cancellation.check()
        try database(write:true) { conn in
            let sql = "CREATE TABLE IF NOT EXISTS takes(id TEXT PRIMARY KEY,file TEXT,hash TEXT,store TEXT,inode TEXT,verified INTEGER)"
            guard sqlite3_exec(conn,sql,nil,nil,nil) == SQLITE_OK,
                  sqlite3_exec(conn,"BEGIN IMMEDIATE",nil,nil,nil) == SQLITE_OK else { throw conflict }
            defer { if !committed { sqlite3_exec(conn,"ROLLBACK",nil,nil,nil) } }
            var stmt:OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(conn,"INSERT OR REPLACE INTO takes VALUES(?,?,?,?,?,1)",-1,&stmt,nil) == SQLITE_OK else { throw conflict }
            for (idx,value) in [key,dest.lastPathComponent,hash,root,String(info.st_ino)].enumerated() {
                guard sqlite3_bind_text(stmt,Int32(idx+1),value,-1,transient) == SQLITE_OK else { throw conflict }
            }
            guard sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(conn) == 1,
                  try verifiedFile(key,in:conn)?.path == dest.path else { throw conflict }
            try settings.unchanged()
            try settings.checkDrive("recording_cache_dir")
            try cancellation.check()
            guard sqlite3_exec(conn,"COMMIT",nil,nil,nil) == SQLITE_OK else { throw conflict }
            committed = true
        }
    }
}

func capture(_ row:Occurrence, settings:Settings, sample:Double?) throws -> URL {
    let dir = settings.work.appendingPathComponent(UUID().uuidString)
    try realDirectory(dir,create:true)
    for child in ["raw","logs"] { try MusicImport.privateDirectory(dir.appendingPathComponent(child)) }
    let t = row.track
    let song = Song(ordinal:row.ordinal,title:t.title,id:t.id,artist:t.mediaItem?.artist?.name ?? row.collection.artist,
                    album:t.mediaItem?.album.title ?? "",planned:PlaybackBounds(t),musical:t.song,mediaItem:t.mediaItem,
                    protection:.protected,originalDisc:t.originalDisc,originalTrack:t.originalTrack)
    let file = dir.appendingPathComponent("take \(safeTitle(t.title)).m4a")
    #if EVALUATION_FIXTURES
    let fixture = try fixtureRoot().appendingPathComponent(row.bounds.duration == 360 ? "take-360.m4a" : "take.m4a")
    try fm.copyItem(at:fixture,to:file)
    #else
    let music = MusicControl(playlistID:row.collection.kind == .playlist ? row.collection.id : nil)
    let encoder = try executable("ffmpeg")
    try withRecordingSettings(music:music) {
        _ = try recordSong(song,prefix:"take",ffmpeg:encoder.path,music:music,output:dir,testSeconds:sample)
    }
    #endif
    return file
}
