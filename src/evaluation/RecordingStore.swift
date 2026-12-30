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
            var q:OpaquePointer?
            defer { sqlite3_finalize(q) }
            guard sqlite3_prepare_v2(conn,"SELECT file,hash,store,inode,verified FROM takes WHERE id=?",-1,&q,nil) == SQLITE_OK,
                  sqlite3_bind_text(q,1,key,-1,transient) == SQLITE_OK else { throw conflict }
            let step = sqlite3_step(q)
            if step == SQLITE_DONE { return nil }
            // Only a genuinely absent key means that a recording is missing.
            guard step == SQLITE_ROW, sqlite3_column_type(q,4) == SQLITE_INTEGER,
                  sqlite3_column_int64(q,4) == 1, let f = sqlite3_column_text(q,0), let h = sqlite3_column_text(q,1),
                  let s = sqlite3_column_text(q,2), let i = sqlite3_column_text(q,3) else { throw conflict }
            let name = String(cString:f)
            guard let uuid = UUID(uuidString:String(name.dropLast(4))), name == uuid.uuidString+".m4a",
                  try location() == String(cString:s) else { throw conflict }
            let url = dir.appendingPathComponent(name)
            try validate(url)
            guard let info = try entryInfo(url), String(info.st_ino) == String(cString:i),
                  try fingerprint(url) == String(cString:h), sqlite3_step(q) == SQLITE_DONE else { throw conflict }
            return url
        }
    }
    private var transient:sqlite3_destructor_type { unsafeBitCast(-1,to:sqlite3_destructor_type.self) }

    // Commit the verified copy last. A failed transaction never replaces the previous take.
    func store(_ key:String, _ file:URL) throws {
        try settings.unchanged()
        try settings.checkDrive("recording_cache_dir")
        try realDirectory(cacheDir,create:true)
        try realDirectory(settings.recordings,create:settings.root["recording_cache_dir"] == nil)
        let root = try location()
        let dest = settings.recordings.appendingPathComponent(UUID().uuidString+".m4a")
        let hash = try fingerprint(file)
        try fm.copyItem(at:file,to:dest)
        try validate(dest)
        guard try fingerprint(dest) == hash, let info = try entryInfo(dest), try location() == root else { throw conflict }
        try cancellation.check()
        try database(write:true) { conn in
            var stmt:OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            let sql = "CREATE TABLE IF NOT EXISTS takes(id TEXT PRIMARY KEY,file TEXT,hash TEXT,store TEXT,inode TEXT,verified INTEGER)"
            guard sqlite3_exec(conn,sql,nil,nil,nil) == SQLITE_OK,
                  sqlite3_prepare_v2(conn,"INSERT OR REPLACE INTO takes VALUES(?,?,?,?,?,1)",-1,&stmt,nil) == SQLITE_OK else { throw conflict }
            for (idx,value) in [key,dest.lastPathComponent,hash,root,String(info.st_ino)].enumerated() {
                guard sqlite3_bind_text(stmt,Int32(idx+1),value,-1,transient) == SQLITE_OK else { throw conflict }
            }
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw conflict }
        }
        guard try find(key)?.path == dest.path else { throw conflict }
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
    let fixture = try fixtureRoot().appendingPathComponent("take.m4a")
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
