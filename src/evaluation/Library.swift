import Foundation
import Darwin
import iTunesLibrary

func resource(_ name:String) throws -> URL {
    guard let exe = Bundle.main.executableURL else { throw Failure(message:"Unknown executable.") }
    let file = exe.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources").appendingPathComponent(name)
    guard (try entryInfo(file)?.st_mode ?? 0) & S_IFMT == S_IFREG else { throw Failure(message:"Missing resource \(name).") }
    return file
}
struct Library {
    let id:String
    let collections:[MusicCollection]
    init(filterMetadata:Bool = true) throws {
        #if EVALUATION_FIXTURES
        let root = try fixtureRoot()
        id = try String(contentsOf:root.appendingPathComponent("library-id"),encoding:.utf8)
        let raw = try loadCollections(fixture:root).map { group in
            let db = root.appendingPathComponent("registered.json")
            guard try entryInfo(db) != nil else { return group }
            let rows = try JSONSerialization.jsonObject(with:Data(contentsOf:db)) as? [Object] ?? []
            var g = group
            g.syntheticTracks = group.syntheticTracks?.map { track in
                guard let path = rows.first(where:{ $0["id"] as? String == track.id })?["location"] as? String,
                      track.location == nil, !track.protected else { return track }
                return Track(title:track.title,id:track.id,protected:false,song:true,location:URL(fileURLWithPath:path),
                             startTime:track.startTime,stopTime:track.stopTime,totalTime:track.totalTime,
                             originalDisc:track.originalDisc,originalTrack:track.originalTrack)
            }
            return g
        }
        #else
        let library = try ITLibrary(apiVersion:"1.0")
        let primary = library.allPlaylists.filter { $0.isPrimary }
        guard primary.count == 1, primary[0].persistentID.uint64Value != 0 else {
            throw Failure(message:"Cannot identify the Music library.",code:"library.unknown")
        }
        id = String(format:"%016llX",primary[0].persistentID.uint64Value)
        let raw = musicCollections(library)
        #endif
        // Apply the same filter before counts, album ordering, pinned positions
        // and planning. The protection scan still sees all original references.
        guard filterMetadata else { collections = raw; return }
        collections = try raw.map { group in
            if let tracks = group.syntheticTracks {
                var result = group
                result.syntheticTracks = try tracks.filter { try !managedSource($0.location) }
                return result
            }
            let items = try group.items.filter { try !managedSource($0.location) }
            guard items.count != group.items.count else { return group }
            return MusicCollection(kind:group.kind,id:group.id,name:group.name,artist:group.artist,
                items:items,complete:group.complete,albumArtist:group.albumArtist)
        }
    }
}
#if EVALUATION_FIXTURES
func fixtureRoot() throws -> URL {
    guard let path = environment["BOOMBOX_FIXTURE"], path.hasPrefix("/"),
          fm.fileExists(atPath:path + "/library-id") else { throw Failure(message:"Synthetic library required.") }
    return URL(fileURLWithPath:path)
}
// Only replace Music's Apple Events. File conversion, registration copy and verification are real.
func musicRequest(_ action:String,_ request:Object) throws -> Any {
    let root = try fixtureRoot(), db = root.appendingPathComponent("registered.json")
    guard request["libraryID"] as? String == (try String(contentsOf:root.appendingPathComponent("library-id"),encoding:.utf8)) else {
        throw MusicImportError("Music library changed.")
    }
    let bytes = try entryInfo(db) == nil ? Data("[]".utf8) : Data(contentsOf:db)
    guard var rows = try JSONSerialization.jsonObject(with:bytes) as? [Object],
          rows.allSatisfy({ ($0["id"] as? String)?.isEmpty == false }) else { throw invalid("Cannot read Music registrations.") }
    let previous = request["previous"] as? String
    let matches = rows.filter { $0["id"] as? String == previous }
    switch action {
    case "inspect":
        return ["mediaFolder":root.path,"tracks":matches] as Object
    case "add":
        guard matches.isEmpty else { throw invalid("Previous registration returned.") }
        var index = rows.count+1
        while String(index) == previous || rows.contains(where:{ $0["id"] as? String == String(index) }) { index += 1 }
        let row:Object = ["location":request["path"]!,"title":request["title"] ?? "Test","id":String(index)]
        rows.append(row)
        try encoded(rows).write(to:db,options:.atomic)
        return row
    case "status": return rows.first { $0["id"] as? String == request["id"] as? String } ?? [:]
    case "playlist": return true
    default: throw invalid("Unexpected Music request.")
    }
}
#else
func musicRequest(_ action:String,_ request:Object) throws -> Any {
    var data = request
    data["action"] = action
    let bytes = try ImportProcesses.output(URL(fileURLWithPath:"/usr/bin/osascript"),
        ["-l","JavaScript",try resource("music_import_bridge.js").path,String(decoding:try encoded(data),as:UTF8.self)],timeout:120)
    return try JSONSerialization.jsonObject(with:bytes,options:.fragmentsAllowed)
}
#endif

func activityLock() throws -> RecordingLock {
    try realDirectory(stateDir,create:true)
    return try RecordingLock(path:stateDir.appendingPathComponent("operation.lock").path)
}

// Apply the same registration checks to both importers before either can
// accept a duplicate or modify a playlist. Never fetch a URL on retry.
private func checkedImportBridge(_ input:URL?, ffmpeg:URL, dry:Bool) throws -> MusicRequest {
    #if EVALUATION_FIXTURES
    let libraryID = try String(contentsOf:fixtureRoot().appendingPathComponent("library-id"),encoding:.utf8)
    #else
    let primary = try ITLibrary(apiVersion:"1.0").allPlaylists.filter { $0.isPrimary }
    guard primary.count == 1, primary[0].persistentID.uint64Value != 0 else { throw invalid("Unknown Music library.") }
    let libraryID = String(format:"%016llX",primary[0].persistentID.uint64Value)
    #endif
    let history = try ImportHistory(library:libraryID,dry:dry)
    var registered:String?
    return { action, request in
        if action == "confirmed" {
            guard let id = registered, request["id"] as? String == id else { throw invalid("Cannot confirm registration.") }
            do { try history.confirm(id) }
            catch {
                throw MusicImportError("Registered in Music but import history could not be saved. Retrying may create a duplicate.")
            }
            return true
        }
        try cancellation.check()
        if action == "inspect" {
            registered = nil
            guard let kind = request["kind"] as? String, let key = request["inputKey"] as? String else {
                throw invalid("Missing import identity.")
            }
            try history.select(kind:kind,key:key)
        }
        // Only Music IDs cross the bridge. Never send a digest or a URL key.
        var fields = request.filter { ["id","name","title","path","playlist"].contains($0.key) }
        fields["libraryID"] = libraryID
        fields["previous"] = history.previous
        if action == "add" { try history.reserve() }
        let result = try musicRequest(action,fields)
        if action == "add" {
            registered = try MusicImport.object(result)["id"] as? String
            guard registered?.isEmpty == false else { throw invalid("Cannot verify Music registration.") }
        }
        guard action == "inspect" else { return result }
        let snapshot = try MusicImport.object(result)
        guard let path = snapshot["mediaFolder"] as? String, path.hasPrefix("/"),
              let tracks = snapshot["tracks"] as? [Object], tracks.allSatisfy({ $0["id"] as? String == history.previous && history.previous != nil }) else {
            throw MusicImportError("Cannot determine Music state.")
        }
        let media = MusicImport.canonical(URL(fileURLWithPath:path))
        if let input, overlap(input,media.appendingPathComponent("File Imports")) {
            throw MusicImportError("The input overlaps the Music registration directory. Choose a separate source.")
        }
        if tracks.count == 1 {
            do {
                let file = try MusicImport.verifyTrack(tracks[0],media:media)
                guard let id = tracks[0]["id"] as? String, !id.isEmpty,
                      let st = try entryInfo(file), st.st_size > 0 else { throw invalid("Empty registration.") }
                let before = try fingerprint(file)
                _ = try inspect(file)
                _ = try ImportProcesses.output(ffmpeg,["-nostdin","-v","error","-xerror","-abort_on","empty_output",
                    "-i",file.path,"-map","0:a:0","-f","null","-"],timeout:3600)
                guard try fingerprint(file) == before else { throw invalid("Registration changed.") }
            } catch {
                try cancellation.check()
                throw MusicImportError("Cannot verify registered audio. Check the existing Music entry before retrying.")
            }
        }
        return result
    }
}

func importMedia(_ a:Arguments,_ settings:Settings) throws {
    guard a.words.count == 1 else { throw invalid(Operation.import.usage) }
    let source = a.words[0]
    let remote = source.range(of:"^[a-zA-Z][a-zA-Z0-9+.-]*:",options:.regularExpression) != nil
    var inputs = [URL]()
    var inputRoot:URL?
    if remote {
        guard let url = URL(string:source,encodingInvalidCharacters:false), ["http","https"].contains(url.scheme?.lowercased()),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { throw invalid("Invalid HTTP(S) URL.") }
    } else {
        guard a["best"] == nil, a["title"] == nil, a["artist"] == nil, a["album"] == nil, a["cookies-from-browser"] == nil else { throw invalid("URL option on a local path.") }
        let file = URL(fileURLWithPath:source)
        guard let st = try entryInfo(file), !overlap(file,settings.work), !overlap(file,settings.recordings),!overlap(file,stateDir) else { throw invalid("Missing or unsafe input.") }
        let directory = st.st_mode & S_IFMT == S_IFDIR
        inputRoot = file
        let files = directory ? try fm.contentsOfDirectory(at:file,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) : [file]
        inputs = try files.filter {
            guard FileImporter.extensions.contains($0.pathExtension.lowercased()), let info = try entryInfo($0) else { return false }
            guard info.st_mode & S_IFMT == S_IFREG else { return false }
            return try !managedSource($0)
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !inputs.isEmpty else { throw invalid("No supported regular files.") }
        response.payload["input_kind"] = directory ? "directory" : "file"
    }
    response.payload["source"] = source
    let ffmpeg = try requireTool("ffmpeg"), probe = try requireTool("ffprobe")
    let videoTool = remote ? try requireTool("yt-dlp") : nil
    var rows = [Object]()
    func add(_ title:String,_ action:String,_ reason:String) {
        rows.append(["ordinal":rows.count+1,"title":title,"action":action,"reason":reason])
        response.progress("import",rows.count,max(1,inputs.count))
    }
    // Serialize writers even if the work directory changes between launches.
    let lock = try a.dry ? nil : activityLock()
    defer { lock?.release() }
    if !a.dry {
        try settings.checkDrive("work_dir")
        try realDirectory(settings.work,create:true)
        try settings.unchanged()
    }
    let bridge = try checkedImportBridge(inputRoot,ffmpeg:ffmpeg,dry:a.dry)
    response.progress("import",0,max(1,inputs.count))
    if let videoTool {
        response.payload["input_kind"] = "url"
        let opts = VideoOptions(cookiesFromBrowser:a["cookies-from-browser"],url:source,playlist:a["playlist"],
            title:a["title"],artist:a["artist"],album:a["album"],best:a["best"] != nil,dryRun:a.dry)
        #if EVALUATION_FIXTURES
        // Exercise the selected dependency offline. Never pass it a fixture URL.
        _ = try ImportProcesses.output(videoTool,["--ignore-config","--version"],timeout:15)
        let extract: (String)throws->Object = { _ in try jsonObject(Data(contentsOf:fixtureRoot().appendingPathComponent("video.json"))) }
        let download: (Object,Object,URL)throws->VideoDownloadResult = { _,format,_ in
            let input = try fixtureRoot().appendingPathComponent("video.m4a")
            guard try entryInfo(input).map({ $0.st_mode & S_IFMT == S_IFREG }) == true else {
                throw invalid("No network in fixtures.")
            }
            return VideoDownloadResult(audio:input,thumbnail:nil,codec:format["acodec"] as? String)
        }
        #else
        let downloader = VideoDownload(configFile:nil,cookiesFromBrowser:opts.cookiesFromBrowser,
            executable:videoTool,ffmpeg:ffmpeg,run:{ exe,args,dir,data in
                try ImportProcesses.output(exe,args,directory:dir,input:data,timeout:dir == nil ? 120 : 3600)
            },log:report)
        let extract = downloader.extract
        let download = downloader.download
        #endif
        let audio = VideoAudio(ffmpeg:ffmpeg,ffprobe:probe,log:report)
        let importer = VideoImporter(extract:extract,download:download,prepare:{
            var tags = $2
            tags["comment"] = try inspect($0.audio).comment
            return try audio.prepare(source:$0.audio,thumbnail:$0.thumbnail,work:$1,tags:tags,best:$3,expectedCodec:$0.codec)
        },verify:{ try AudioMediaTools.verifyStoredCopy(ffmpeg:ffmpeg,ffprobe:probe,source:$0,result:$1) },
        bridge:bridge,log:report,output:report,cancelled:{ cancellation.requested })
        try importer.run(opts,support:settings.work) { add("URL",$0,$1) }
    } else {
        let importer = FileImporter(ffmpeg:ffmpeg,ffprobe:probe,shasum:URL(fileURLWithPath:"/usr/bin/shasum"),
            bridge:bridge,log:report,cancelled:{ cancellation.requested })
        _ = try importer.importDirectory(URL(fileURLWithPath:source),support:settings.work,playlist:a["playlist"],dryRun:a.dry,inputs:inputs) {
            add($0.lastPathComponent,$1,$2)
        }
    }
    response.payload["items"] = rows
    for key in ["imported","planned","existing","failed","skipped"] { response.payload[key] = rows.filter { $0["action"] as? String == key }.count }
    try cancellation.check()
    guard !rows.contains(where:{ $0["action"] as? String == "failed" }) else {
        guard rows.contains(where:{ ["imported","planned","existing"].contains($0["action"] as? String ?? "") }) else {
            throw Failure(message:"Import failed. No inputs succeeded.",code:"import.failed")
        }
        response.payload["status"] = "partial"
        throw Failure(message:"Import incomplete.",code:"import.partial")
    }
}

func diagnose(_ a:Arguments,_ settings:Settings) throws {
    guard a.words.count == 1 else { throw invalid(Operation.orphans.usage) }
    let trash = a["trash"] != nil
    guard !trash || (!response.machine && isatty(0) == 1 && isatty(1) == 1) else { throw invalid("Trash requires an interactive terminal.") }
    let root = URL(fileURLWithPath:a.words[0])
    try realDirectory(root)
    guard ![stateDir,cacheDir,settings.work,settings.recordings].contains(where:{ overlap($0,root) }) else {
        throw Failure(message:"Choose a media folder separate from managed storage.",code:"storage.protected")
    }
    #if EVALUATION_FIXTURES
    let media = try fixtureRoot()
    let data = try readPersonalFile(media.appendingPathComponent("registered.json")) ?? Data("[]".utf8)
    guard let rows = try JSONSerialization.jsonObject(with:data) as? [Object] else { throw invalid("Invalid simulated Music data.") }
    var references = [OrphanReference]()
    for row in rows {
        guard let path = row["location"] as? String, let id = row["id"] as? String else { throw invalid("Incomplete simulated Music reference.") }
        for music in [true,false] {
            references.append(OrphanReference(id:id,title:row["title"] as? String ?? "",album:"",disc:0,track:0,
                                               path:path,cloud:false,music:music,playlistID:nil,playlistName:nil,playlistKind:nil))
        }
    }
    let snapshot = OrphanSnapshot(references:references,libraryID:try Library().id,mediaRoot:media.path)
    #else
    let snapshot = try OrphanReferences.load()
    #endif
    let diagnosis = try OrphanDiagnosis(OrphanTree.scan(root.path,mediaRoot:snapshot.mediaRoot),snapshot,metrics:OrphanMetrics())
    response.payload["candidates"] = diagnosis.candidates.enumerated().map { i,entry -> Object in
        let reason = !entry.isFolder ? "audio.unreferenced" : (entry.requires.isEmpty ? "folder.empty_audio" : "folder.requires_moves")
        let contents = entry.contents.map { ["path":$0.path,"folder":$0.kind == .folder,"bytes":$0.size] as Object }
        return ["ordinal":i+1, "path":entry.path,"folder":entry.isFolder,"bytes":entry.bytes,
                "reason":reason,"requires":entry.requires,"contents":contents]
    }
    response.payload["busy"] = diagnosis.busy
    response.payload["held"] = diagnosis.heldReasons
    guard trash else { return }
    #if EVALUATION_FIXTURES
    throw invalid("Trash disabled for fixtures.")
    #else
    let logs = home.appendingPathComponent("Library/Logs/boombox-tools/orphans")
    guard let plan = try diagnosis.present(logs:logs,trash:true,read:{ prompt in
        report(prompt); return OrphanPlan.readTerminalLine(from:STDIN_FILENO)
    },output:report) else { throw Failure(message:"Cancelled.",exitCode:130) }
    let lock = try activityLock()
    defer { lock.release() }
    try settings.unchanged()
    let action = OrphanExecution(support:settings.work,logs:logs,cancelled:{cancellation.requested},output:report,batch:false)
    guard try action.run(plan) == 0 else { throw Failure(message:"Trash operation incomplete.") }
    #endif
}
