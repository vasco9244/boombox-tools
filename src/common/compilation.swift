import Foundation
import Darwin

// Edit only metadata in a private, unpublished copy. Do not remux the audio:
// even a stream copy can replace gapless headers, timing or packet boundaries.
struct Compilation: Codable, Equatable {
    let album, artist: String
    let count: Int

    private static func bytes(_ number:Int, _ length:Int = 4, little:Bool = false, sync:Bool = false) throws -> Data {
        let bits = sync ? 7 : 8
        guard number >= 0, number >> (bits * length) == 0 else { throw Cover.Issue.invalid }
        return Data((0..<length).map {
            UInt8((number >> (bits * (little ? $0 : length - 1 - $0))) & (sync ? 127 : 255))
        })
    }
    private static func int(_ data:Data, at:Int, length:Int = 4, little:Bool = false, sync:Bool = false) throws -> Int {
        guard at >= 0, at <= data.count - length else { throw Cover.Issue.invalid }
        var n = 0
        for i in 0..<length {
            let byte = data[at + (little ? length - i - 1 : i)]
            if sync && byte > 127 { throw Cover.Issue.invalid }
            n = n << (sync ? 7 : 8) | Int(byte)
        }
        return n
    }
    private func movie(_ input:Data, _ ordinal:Int, originalItems:Data?) throws -> Data {
        func text(_ value:String) throws -> Data { try Self.bytes(1) + Self.bytes(0) + Data(value.utf8) }
        func pair(_ pos:Int,_ total:Int) throws -> Data {
            try Data(repeating:0,count:10) + Self.bytes(pos,2) + Self.bytes(total,2)
        }
        let fields:[Data:Data] = try [
            Data([169,97,108,98]):text(album), Data("aART".utf8):text(artist),
            Data("cpil".utf8):Self.bytes(21) + Self.bytes(0) + Data([1]),
            Data("trkn".utf8):pair(ordinal,count) + Self.bytes(0,2),
            Data("disk".utf8):pair(1,1)
        ]
        guard let result = try Cover.movie(input,{ _ in throw Cover.Issue.invalid },fields:fields,originalItems:originalItems) else {
            throw Cover.Issue.unsupported
        }
        return result
    }

    private func unsupportedMovie(_ file: URL) -> Failure {
        return Failure(message:ui("M4Aのメタデータ形式（mdtaなど）には対応していないため、コンピレーションタグを保存できません: \(file.lastPathComponent)"))
    }

    @discardableResult
    func checkLayout(_ file: URL, preserveItems: Bool = false, input: FileHandle? = nil) throws -> Data? {
        guard ["mp4", "m4a", "alac"].contains(file.pathExtension.lowercased()) else { return nil }
        let bytes: Data
        if let input {
            bytes = try input.readToEnd() ?? Data()
            try input.seek(toOffset: 0)
        } else {
            bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        }
        do {
            let layout = try Cover.movieMetadata(bytes)
            guard preserveItems, let items = layout.items else { return nil }
            return bytes.subdata(in: items)
        }
        catch { throw unsupportedMovie(file) }
    }

    func verifyRecording(_ file: URL, ordinal: Int) throws {
        try checkLayout(file)
        do { try verifyTags(file, ordinal, demuxer: "mov") }
        catch {
            try cancellation.check()
            throw Failure(message:ui("録音済み音源のコンピレーションタグを確認できません: \(file.lastPathComponent)。元の音源と記録を復元するか、別の空の保存先を指定してください"))
        }
    }

    // Rewriting twice cannot detect a second source of metadata. Check what an
    // independent demuxer actually reads from the unpublished file instead.
    private func verifyTags(_ file:URL, _ ordinal:Int, demuxer:String) throws {
        let name = "ffprobe"
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator:":")
        guard let probe = paths.lazy.filter({ $0.hasPrefix("/") })
            .map({ URL(fileURLWithPath:String($0)).appendingPathComponent(name) })
            .first(where:{ FileManager.default.isExecutableFile(atPath:$0.path) }) else {
            throw Failure(message:ui("\(name)が必要です。Homebrew等でFFmpegを導入してください"))
        }
        let output = try ImportProcesses.output(probe, [
            "-v","quiet","-protocol_whitelist","file","-format_whitelist",demuxer,
            "-show_entries","format_tags=album,album_artist,compilation,track,disc","-of","json","-i",file.path
        ], timeout:15, cancelled:{ cancellation.requested })
        let expected = ["album":album,"album_artist":artist,"compilation":"1","track":"\(ordinal)/\(count)","disc":"1/1"]
        guard let result = try JSONSerialization.jsonObject(with:output) as? [String:Any],
              let format = result["format"] as? [String:Any], format["tags"] as? [String:String] == expected
        else { throw Cover.Issue.invalid }
    }

    // FFmpeg can serialize a field as a user-defined text frame (for
    // example TXXX:TCMP). It can then mask the native frame on readback.
    // Inspect only the description. Preserve unrelated frames byte for byte.
    private static func userText(_ payload: Data) throws -> (name: String, value: Data, codec: String.Encoding) {
        guard let encoding = payload.first else { throw Cover.Issue.invalid }
        let codec: String.Encoding
        let width: Int
        switch encoding {
        case 0: codec = .isoLatin1; width = 1
        case 1: codec = .utf16; width = 2
        case 2: codec = .utf16BigEndian; width = 2
        case 3: codec = .utf8; width = 1
        default: throw Cover.Issue.unsupported
        }
        let start = payload.startIndex + 1
        var end = start
        while end + width <= payload.endIndex {
            if payload[end] == 0 && (width == 1 || payload[end + 1] == 0) {
                guard let name = String(data: payload[start..<end], encoding: codec) else {
                    throw Cover.Issue.invalid
                }
                let value = payload[(end + width)...]
                // Some v2.3 writers place the byte order mark on the
                // description only. Respect the same byte order for its value.
                let inheritLE = encoding == 1 && payload[start..<end].starts(with: [255,254]) &&
                    !value.starts(with: [255,254]) && !value.starts(with: [254,255])
                return (name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                        value, inheritLE ? .utf16LittleEndian : codec)
            }
            end += width
        }
        throw Cover.Issue.invalid
    }

    private func id3(_ data:Data, _ position:Int, checkingLegacy: Bool = false) throws -> Data {
        let tags = ["TALB":album, "TPE2":artist, "TCMP":"1", "TRCK":"\(position)/\(count)", "TPOS":"1/1"]
        let aliases: Set<String> = ["ALBUM","ALBUM ARTIST","ALBUMARTIST","ALBUM_ARTIST","COMPILATION",
                                    "TRACK","TRACKNUMBER","TRACKTOTAL","TOTALTRACKS",
                                    "DISC","DISCNUMBER","DISCTOTAL","TOTALDISCS"]
        let present = data.starts(with:"ID3".utf8)
        guard !present || data.count >= 10 else { throw Cover.Issue.invalid }
        let version: UInt8 = present ? data[3] : 3
        guard [3,4].contains(version), !present || data[5] == 0 else { throw Cover.Issue.unsupported }
        let end = present ? try 10 + Self.int(data,at:6,sync:true) : 0
        guard end <= data.count else { throw Cover.Issue.invalid }
        var offset = present ? 10 : 0
        var body = Data()
        while offset < end && data[offset] != 0 {
            let size = try Self.int(data,at:offset+4,sync:version == 4)
            let next = offset + 10 + size
            guard size > 0, next <= end else { throw Cover.Issue.invalid }
            let key = String(decoding:data[offset..<offset+4],as:UTF8.self)
            var replace = tags[key] != nil
            if key == "TXXX" {
                guard data[offset+9] == 0 else { throw Cover.Issue.unsupported }
                let field = try Self.userText(data[offset+10..<next])
                replace = tags[field.name] != nil || aliases.contains(field.name)
                // Previous builds could leave a second, matching "1".
                // Accept that on recovery, but never emit it in a new file.
                if checkingLegacy && ["TCMP","COMPILATION"].contains(field.name),
                   let text = String(data:field.value, encoding:field.codec),
                   text.trimmingCharacters(in:CharacterSet(charactersIn:"\0")) == "1" {
                    replace = false
                }
            }
            if !replace { body += data[offset..<next] }
            offset = next
        }
        guard data[offset..<end].allSatisfy({$0 == 0}) else { throw Cover.Issue.invalid }
        for key in tags.keys.sorted() {
            let payload = Data([1,255,254]) + Data(tags[key]!.utf16.flatMap { [UInt8($0 & 255),UInt8($0 >> 8)] })
            body += Data(key.utf8)
            body += try Self.bytes(payload.count,sync:version == 4)
            body += Data([0,0]) + payload
        }
        return try Data("ID3".utf8) + Data([version,0,0]) + Self.bytes(body.count,sync:true) + body + data[end...]
    }

    private func chunks(_ data:Data,_ ordinal:Int) throws -> Data {
        let wave = data.starts(with:"RIFF".utf8)
        guard wave || data.starts(with:"FORM".utf8), data.count >= 12,
              try Self.int(data,at:4,little:wave) == data.count - 8 else { throw Cover.Issue.unsupported }
        var pos = 12, result = Data(data.prefix(12)), embedded: Data?
        while pos < data.count {
            let size = try Self.int(data,at:pos+4,little:wave)
            let next = pos + 8 + size + size%2
            guard next <= data.count else { throw Cover.Issue.invalid }
            let type = String(decoding:data[pos..<pos+4],as:UTF8.self)
            if type.uppercased() == "ID3 " {
                guard embedded == nil else { throw Cover.Issue.unsupported }
                embedded = data.subdata(in:pos+8..<pos+8+size)
            } else { result += data[pos..<next] }
            pos = next
        }
        let tag = try id3(embedded ?? Data(),ordinal)
        result += Data("ID3 ".utf8)
        result += try Self.bytes(tag.count,little:wave)
        result += tag
        if tag.count % 2 != 0 { result.append(0) }
        result.replaceSubrange(4..<8, with:try Self.bytes(result.count-8,little:wave))
        return result
    }

    private func flac(_ data:Data,_ ordinal:Int) throws -> Data {
        guard data.starts(with:"fLaC".utf8) else { throw Cover.Issue.invalid }
        let tags = ["ALBUM":album, "ALBUMARTIST":artist, "COMPILATION":"1", "TRACKNUMBER":"\(ordinal)/\(count)",
                    "TRACKTOTAL":"\(count)", "DISCNUMBER":"1/1", "DISCTOTAL":"1"]
        let replace = Set(tags.keys).union(["ALBUM ARTIST","ALBUM_ARTIST","TOTALTRACKS","TOTALDISCS","TRACK","DISC"])
        var pos = 4, comment = false, output = Data(data.prefix(4))
        while pos < data.count {
            let type = data[pos], last = type & 128 != 0
            let end = pos + 4 + (try Self.int(data,at:pos+1,length:3))
            guard end <= data.count else { throw Cover.Issue.invalid }
            if type & 127 == 4 || (last && !comment) {
                var vendor = Data("Boombox Tools".utf8), values = [Data]()
                if type & 127 == 4 {
                    guard !comment else { throw Cover.Issue.invalid }
                    var cursor = pos + 4
                    func field() throws -> Data {
                        let size = try Self.int(data,at:cursor,little:true)
                        cursor += 4
                        guard size <= end - cursor else { throw Cover.Issue.invalid }
                        defer { cursor += size }
                        return data.subdata(in:cursor..<cursor+size)
                    }
                    vendor = try field()
                    let n = try Self.int(data,at:cursor,little:true)
                    cursor += 4
                    for _ in 0..<n {
                        let item = try field()
                        let key = String(decoding:item.prefix(while:{$0 != 61}),as:UTF8.self).uppercased()
                        if !replace.contains(key) { values.append(item) }
                    }
                    guard cursor == end else { throw Cover.Issue.invalid }
                } else {
                    output.append(type & 127)
                    output += data[pos+1..<end]
                }
                comment = true
                for key in tags.keys.sorted() { values.append(Data("\(key)=\(tags[key]!)".utf8)) }
                var body = try Self.bytes(vendor.count,little:true) + vendor + Self.bytes(values.count,little:true)
                for item in values { body += try Self.bytes(item.count,little:true) + item }
                output.append(last ? 132 : 4)
                output += try Self.bytes(body.count,3) + body
            } else { output += data[pos..<end] }
            if last && end < data.count { return output + data[end...] }
            pos = end
        }
        throw Cover.Issue.invalid
    }

    // CAF stores a counted list of NUL-terminated UTF-8 key/value pairs.
    // Keep the description first and insert info before a possibly open-ended data chunk.
    private func caf(_ data:Data,_ ordinal:Int) throws -> Data {
        guard data.starts(with:[99,97,102,102,0,1,0,0]), data.count >= 20 else { throw Cover.Issue.invalid }
        let tags = ["album":album,"album_artist":artist,"compilation":"1","track":"\(ordinal)/\(count)","disc":"1/1"]
        var pos = 8, result = Data(data.prefix(8)), values = [String](), insertion:Int?
        var foundAudio = false
        while pos < data.count {
            guard pos <= data.count-12 else { throw Cover.Issue.invalid }
            let key = String(decoding:data[pos..<pos+4],as:UTF8.self)
            let size = try Self.int(data,at:pos+4,length:8)
            let remaining = data.count-pos-12
            guard (size >= 0 && size <= remaining) || (size == -1 && key == "data") else { throw Cover.Issue.invalid }
            let end = size == -1 ? data.count : pos+12+size
            if key == "data" { foundAudio = true }
            if key == "info" {
                let n = try Self.int(data,at:pos+12)
                var i = pos+16
                func item() throws -> String {
                    guard i < end, let j = data[i..<end].firstIndex(of:0),
                          let text = String(data:data[i..<j],encoding:.utf8) else { throw Cover.Issue.invalid }
                    i = j+1
                    return text
                }
                for _ in 0..<n {
                    let k = try item(), v = try item()
                    if tags[k.lowercased()] == nil { values += [k,v] }
                }
                guard i == end else { throw Cover.Issue.invalid }
            } else { result += data[pos..<end] }
            if pos == 8 {
                guard key == "desc" else { throw Cover.Issue.invalid }
                insertion = result.count
            }
            pos = end
        }
        guard foundAudio, let insertion else { throw Cover.Issue.invalid }
        for k in tags.keys.sorted() { values += [k,tags[k]!] }
        let body = try Self.bytes(values.count/2) + Data((values.joined(separator:"\0")+"\0").utf8)
        let info = try Data("info".utf8) + Self.bytes(body.count,8) + body
        result.insert(contentsOf:info,at:insertion)
        return result
    }

    private func rewrite(_ data:Data, ext:String, ordinal:Int, restoring:Data? = nil) throws -> Data {
        if ["mp4","m4a","alac"].contains(ext.lowercased()) { return try movie(data,ordinal,originalItems:restoring) }
        switch ext.lowercased() {
        case "caf": return try caf(data,ordinal)
        case "flac": return try flac(data,ordinal)
        case "mp3","aac": return try id3(data,ordinal)
        case "aif","aiff","aifc","wav": return try chunks(data,ordinal)
        default: throw Cover.Issue.unsupported
        }
    }

    // Old TXXX and native frames may produce duplicate JSON keys. Check
    // the ID3 header itself as well as the five values exposed by ffprobe.
    private func verifyMP3(_ file: URL, ordinal: Int) throws {
        let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
        guard bytes.starts(with: "ID3".utf8) else { throw Cover.Issue.invalid }
        let end = 10 + (try Self.int(bytes, at: 6, sync: true))
        guard end < bytes.count, try id3(bytes.prefix(end), ordinal, checkingLegacy: true) == bytes.prefix(end)
        else { throw Cover.Issue.invalid }
        try verifyTags(file, ordinal, demuxer: "mp3")
    }

    // Recovery cannot trust a hash alone. Check the five fields in the
    // published file, including copies from journals without an owner.
    func verifyCopy(_ file:URL, ordinal:Int) throws {
        let ext = file.pathExtension.lowercased()
        do {
            if ["mp3","mp4","m4a","alac"].contains(ext) {
                try verifyCompleted(file, ordinal: ordinal)
            } else {
                let bytes = try Data(contentsOf:file, options:.uncached)
                guard try rewrite(bytes,ext:ext,ordinal:ordinal) == bytes else { throw Cover.Issue.invalid }
            }
        } catch {
            try cancellation.check()
            throw Failure(message:ui("保存待ちのコピーと出力計画が異なります。別の出力先を指定してください"))
        }
    }

    // A previous development build could have completed a file whose hash
    // is correct but whose album, artist or compilation flag is not.
    func verifyCompleted(_ file: URL, ordinal: Int) throws {
        let ext = file.pathExtension.lowercased()
        guard ["mp3","m4a","mp4","alac"].contains(ext) else { return }
        try checkLayout(file)
        do {
            if ext == "mp3" { try verifyMP3(file, ordinal: ordinal) }
            else { try verifyTags(file, ordinal, demuxer: "mov") }
        }
        catch {
            try cancellation.check()
            throw Failure(message: ui("コンピレーションタグを保存・照合できません: \(file.lastPathComponent)"))
        }
    }

    func apply(_ file:URL, ext:String, ordinal:Int, expected:stat? = nil, originalItems:Data? = nil) throws -> stat {
        func failure() -> Failure { Failure(message:ui("コンピレーションタグを保存・照合できません: \(file.lastPathComponent)")) }
        let isMovie = ["mp4","m4a","alac"].contains(ext.lowercased())
        func inspect(_ url:URL) throws -> stat {
            var s = stat()
            guard lstat(url.path,&s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_nlink == 1, s.st_size > 0 else { throw failure() }
            return s
        }
        guard ordinal > 0, ordinal <= count, !album.isEmpty, !album.utf8.contains(0) else { throw failure() }
        let original = try inspect(file)
        func unchanged(_ current:stat) -> Bool {
            current.st_dev == original.st_dev && current.st_ino == original.st_ino &&
            current.st_size == original.st_size && current.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec &&
            current.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec
        }
        if let expected, !unchanged(expected) { throw failure() }
        let before = try Data(contentsOf:file,options:.uncached)
        let tagged:Data
        do {
            tagged = try rewrite(before,ext:ext,ordinal:ordinal,restoring:originalItems)
            // A second parse must find a complete, stable set of fields.
            guard try rewrite(tagged,ext:ext,ordinal:ordinal) == tagged else { throw failure() }
        } catch Cover.Issue.unsupported where isMovie {
            throw unsupportedMovie(file)
        } catch { throw failure() }
        let stage = file.deletingLastPathComponent().appendingPathComponent(".tags-" + UUID().uuidString)
        try tagged.write(to:stage,options:.withoutOverwriting)
        let own = try inspect(stage)
        defer { if (try? inspect(stage))?.st_ino == own.st_ino { _ = unlink(stage.path) } }
        if isMovie || ext.lowercased() == "mp3" {
            do { try verifyTags(stage, ordinal, demuxer: isMovie ? "mov" : "mp3") }
            catch let error as Failure { throw error }
            catch { throw failure() }
        }
        guard unchanged(try inspect(file)), try Data(contentsOf:file,options:.mappedIfSafe) == before,
              try Data(contentsOf:stage,options:.mappedIfSafe) == tagged,
              try inspect(stage).st_ino == own.st_ino, rename(stage.path,file.path) == 0 else { throw failure() }
        let saved = try inspect(file)
        guard saved.st_ino == own.st_ino, try Data(contentsOf:file,options:.mappedIfSafe) == tagged else { throw failure() }
        return saved
    }
}
