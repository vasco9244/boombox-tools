import Foundation
import Darwin

// Only committed receipts confer ownership. A directory name, a PID or a
// matching audio hash alone is never authority to remove a file.
struct PreparedWrite {
    let id:String, job:String, selection:String, profile:String, seed:String, binding:String
    let hashes:[String], files:[String], identities:[String], directory:String
    let storage:[String:String]
    let session:String, parent:Int32
    static let changed = Failure(message:"Prepared files or inputs changed. Prepare again.",code:"preparation.changed")
    static let unreadable = Failure(message:"Cannot read prepared files. Check access and recheck.",code:"preparation.unavailable")
    static let owner = environment["BOOMBOX_GUI_SESSION"].flatMap { UUID(uuidString:$0)?.uuidString } ?? ""
    static var pid:Int32 { owner.isEmpty ? 0 : getppid() }
    static func receipt(_ id:String) -> URL { jobs.appendingPathComponent("ready-"+id+".json") }
    static func identity(_ s:stat) -> String { "\(s.st_dev):\(s.st_ino)" }
    private static func storageBindings(_ settings:Settings) throws -> [String:String] {
        var bindings = [String:String]()
        for url in [stateDir, jobs, cacheDir, settings.work, settings.recordings, cacheDir.appendingPathComponent("cache.sqlite3")] {
            if let info = try entryInfo(url) { bindings[url.path] = identity(info) }
        }
        return bindings
    }
    static func register(_ data:Object, settings:Settings, work:URL, files:[URL]) throws -> String {
        guard let dir = try entryInfo(work) else { throw changed }
        var row = data
        row["storage"] = try storageBindings(settings)
        row["commit"] = buildCommit
        row["job"] = runID
        row["directory"] = identity(dir)
        row["files"] = files.map(\.lastPathComponent)
        row["identities"] = try files.map {
            guard let s = try entryInfo($0),s.st_nlink == 1 else { throw changed }
            return identity(s)
        }
        row["session"] = owner
        row["parent"] = Int(pid)
        let bytes = try encoded(row)
        let id = digest(bytes)
        try privateFile(bytes,receipt(id))
        return id
    }
    static func load(_ id:String) throws -> PreparedWrite {
        let value = try decode(id)
        guard value.mine else { throw changed }
        return value
    }
    var mine:Bool { session == Self.owner && parent == Self.pid }
    private static func decode(_ id:String) throws -> PreparedWrite {
        guard id.utf8.count == 64, id.allSatisfy(\.isHexDigit),
              let bytes = try readPersonalFile(receipt(id)),
              digest(bytes) == id, let row = try? jsonObject(bytes),
              row["commit"] as? String == buildCommit,
              let job = row["job"] as? String, UUID(uuidString:job) != nil,
              let selection = row["selection"] as? String, let profile = row["profile"] as? String,
              let seed = row["seed"] as? String, let binding = row["binding"] as? String,
              let session = row["session"] as? String,let parent = row["parent"] as? Int32,
              (session == "" && parent == 0) || (UUID(uuidString:session) != nil && parent > 1),
              let storage = row["storage"] as? [String:String],
              let directory = row["directory"] as? String,let files = row["files"] as? [String],
              let identities = row["identities"] as? [String],
              let hashes = row["hashes"] as? [String], !files.isEmpty,
              hashes.count == files.count,identities.count == files.count else { throw changed }
        for (i,file) in files.enumerated() {
            guard ["m4a","mp3","flac"].contains(where:{ file == "output-\(i)."+$0 }) else { throw changed }
        }
        return Self(id:id,job:job,selection:selection,profile:profile,seed:seed,binding:binding,hashes:hashes,
                    files:files,identities:identities,directory:directory,storage:storage,session:session,parent:parent)
    }

    // A matching digest authorizes use, never deletion. Compare identities
    // across this read only; the recorded identity is for cleanup alone.
    private func checked(_ i:Int, in work:URL, fd:Int32, deleting:Bool) throws {
        let name = files[i]
        func current() throws -> stat {
            var st = stat()
            guard fstatat(fd,name,&st,AT_SYMLINK_NOFOLLOW) == 0 else {
                throw errno == ENOENT || errno == ENOTDIR ? Self.changed : Self.unreadable
            }
            guard st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
                  !deleting || Self.identity(st) == identities[i] else { throw Self.changed }
            return st
        }
        let before = try current()
        let value:String
        do { value = try fingerprint(work.appendingPathComponent(name),parent:fd) }
        catch {
            try cancellation.check()
            _ = try current()
            throw Self.unreadable
        }
        guard value == hashes[i], try stamp(current()) == stamp(before) else { throw Self.changed }
    }

    // Caller holds the activity lock on every mutating path.
    func inspect(_ settings:Settings, retire:Bool = false) throws -> Int {
        try settings.checkDrive("work_dir")
        let work = settings.work.appendingPathComponent(job)
        if !retire {
            let live = try Self.storageBindings(settings)
            guard storage.allSatisfy({ live[$0.key] == $0.value }) else { throw Self.changed }
        }
        guard let folder = try entryInfo(work), folder.st_mode & S_IFMT == S_IFDIR,
              Self.identity(folder) == directory else { throw Self.changed }
        try realDirectory(work)
        let fd = open(work.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard fd >= 0 else { throw Self.unreadable }
        defer { close(fd) }
        var dir = stat()
        guard fstat(fd,&dir) == 0, Self.identity(dir) == directory else { throw Self.changed }
        var retained = 0
        for i in files.indices {
            try cancellation.check()
            do { try checked(i,in:work,fd:fd,deleting:retire) }
            catch {
                guard retire else { throw error }
                try cancellation.check()
                retained += 1
                continue
            }
            if retire && unlinkat(fd,files[i],0) != 0 { retained += 1 }
        }
        guard let last = try entryInfo(work), Self.identity(last) == directory else { throw Self.changed }
        if retire {
            let url = Self.receipt(id)
            guard let bytes = try readPersonalFile(url),digest(bytes) == id,unlink(url.path) == 0 else { throw Self.changed }
            if retained == 0 && rmdir(work.path) != 0 { retained += 1 }
        }
        return retained
    }

    enum State:String {
        case ready, inactive, unavailable
        func report(complete:Bool = false) {
            response.payload["preparation_state"] = rawValue
            response.payload["can_retry"] = self == .ready
            response.payload["next_action"] = complete ? "complete" : self == .ready ? "preview" : self == .unavailable ? "recheck" : "prepare"
        }
    }
    static func failure(_ code:String?) {
        switch code {
        case unreadable.code: State.unavailable.report()
        case changed.code: State.inactive.report()
        default: if response.payload["can_retry"] == nil { State.inactive.report() }
        }
    }

    static func reconcile(_ settings:Settings, mode:String, updated:Settings? = nil) throws {
        var retired = 0, retained = 0, active = [String]()
        let storageChanged = try updated.map { try settings.storageID() != $0.storageID() } ?? false
        if try entryInfo(jobs) != nil {
            try realDirectory(jobs)
            for file in try fm.contentsOfDirectory(at:jobs,includingPropertiesForKeys:nil)
                where file.lastPathComponent.hasPrefix("ready-") && file.pathExtension == "json" {
                let id = String(file.deletingPathExtension().lastPathComponent.dropFirst(6))
                guard let entry = try? decode(id) else { continue }
                let shouldRemove:Bool
                if let updated {
                    // A settings change can retire this client's sets only. Other
                    // owners must revalidate the binding before their next write.
                    guard entry.mine else { continue }
                    let changedDefault = settings.root["default_profile"] as? String != updated.root["default_profile"] as? String
                    shouldRemove = storageChanged || settings.artist != updated.artist ||
                        (changedDefault && settings.root["default_profile"] as? String == entry.profile) ||
                        !(NSDictionary(dictionary:settings.profiles[entry.profile] ?? [:]).isEqual(to:updated.profiles[entry.profile] ?? [:]))
                } else {
                    guard !entry.session.isEmpty else { continue }
                    shouldRemove = mode == "end" ? entry.mine :
                        (kill(entry.parent,0) != 0 && errno == ESRCH)
                }
                if shouldRemove {
                    do { retained += try entry.inspect(settings,retire:true); retired += 1 }
                    catch { retained += 1 }
                } else if !owner.isEmpty && entry.mine {
                    active.append(id)
                }
            }
        }
        response.payload["ready_ids"] = active
        response.payload["discarded_sets"] = retired
        response.payload["cleanup_pending"] = retained
    }

    static func lifecycle(_ settings:Settings, mode:String) throws {
        guard !owner.isEmpty, ["start","end"].contains(mode) else { throw invalid("Expected a GUI session.") }
        guard try entryInfo(jobs) != nil else { return }
        let lock = try activityLock()
        defer { lock.release() }
        try MusicImport.withLock(stateDir) { try reconcile(settings,mode:mode) }
    }
}
