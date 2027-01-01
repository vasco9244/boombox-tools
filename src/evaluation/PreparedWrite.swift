import Foundation
import Darwin

// Only committed receipts confer ownership. A directory name, a PID or a
// matching audio hash alone is never authority to remove a file.
struct PreparedWrite {
    let id:String, job:String, selection:String, profile:String, seed:String, binding:String
    let hashes:[String], files:[String], identities:[String], directory:String
    let session:String, parent:Int32
    static let changed = Failure(message:"Prepared files or inputs changed. Prepare again.",code:"preparation.changed")
    static let owner = environment["BOOMBOX_GUI_SESSION"].flatMap { UUID(uuidString:$0)?.uuidString } ?? ""
    static var pid:Int32 { owner.isEmpty ? 0 : getppid() }
    static func receipt(_ id:String) -> URL { jobs.appendingPathComponent("ready-"+id+".json") }
    static func identity(_ s:stat) -> String { "\(s.st_dev):\(s.st_ino)" }
    static func register(_ data:Object, work:URL, files:[URL]) throws -> String {
        guard let dir = try entryInfo(work) else { throw changed }
        var row = data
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
              let directory = row["directory"] as? String,let files = row["files"] as? [String],
              let identities = row["identities"] as? [String],
              let hashes = row["hashes"] as? [String], !files.isEmpty,
              hashes.count == files.count,identities.count == files.count else { throw changed }
        for (i,file) in files.enumerated() {
            guard ["m4a","mp3","flac"].contains(where:{ file == "output-\(i)."+$0 }) else { throw changed }
        }
        return Self(id:id,job:job,selection:selection,profile:profile,seed:seed,binding:binding,hashes:hashes,
                    files:files,identities:identities,directory:directory,session:session,parent:parent)
    }

    // Caller holds the same lock as output when retiring a receipt.
    func inspect(_ settings:Settings, retire:Bool = false) throws -> Int {
        try settings.checkDrive("work_dir")
        let work = settings.work.appendingPathComponent(job)
        try realDirectory(work)
        let fd = open(work.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard fd >= 0 else { throw Self.changed }
        defer { close(fd) }
        var dir = stat()
        guard fstat(fd,&dir) == 0, Self.identity(dir) == directory else { throw Self.changed }
        var retained = 0
        for i in files.indices {
            try cancellation.check()
            let name = files[i]
            var st = stat()
            func matches() -> Bool {
                fstatat(fd,name,&st,AT_SYMLINK_NOFOLLOW) == 0 && st.st_mode & S_IFMT == S_IFREG &&
                st.st_nlink == 1 && Self.identity(st) == identities[i]
            }
            guard matches(), (try? fingerprint(work.appendingPathComponent(name),parent:fd)) == hashes[i], matches() else {
                if !retire { throw Self.changed }
                retained += 1
                continue
            }
            if retire && unlinkat(fd,name,0) != 0 { throw Self.changed }
        }
        if retire {
            let url = Self.receipt(id)
            guard let bytes = try readPersonalFile(url),digest(bytes) == id,unlink(url.path) == 0 else { throw Self.changed }
            if let s = try entryInfo(work), Self.identity(s) == directory { _ = rmdir(work.path) }
        }
        return retained
    }

    static func report(_ ready:Bool, action:String) {
        response.payload["preparation_state"] = ready ? "ready" : "inactive"
        response.payload["can_retry"] = ready
        response.payload["next_action"] = action
    }

    static func reconcile(_ settings:Settings, mode:String, updated:Settings? = nil) throws {
        var retired = 0, retained = 0, active = [String]()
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
                    shouldRemove = try settings.storageID() != updated.storageID() || settings.artist != updated.artist ||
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
                } else if !owner.isEmpty && entry.mine && (try? entry.inspect(settings)) != nil {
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
