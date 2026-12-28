import Foundation
import ImageIO
import CoreGraphics
import iTunesLibrary

// Edit metadata on a private staged copy. No remuxing: retain sample tables,
// packet bytes, purchase metadata and unrelated illustrations verbatim.
enum Cover {
    enum Issue: String, Error {
        case invalid = "artwork.invalid", unsupported = "artwork.unsupported"
        case missing = "artwork.unavailable", write = "artwork.write"
    }
    struct Picture {
        let bytes: Data
        let width: Int
        let height: Int
    }
    static func jpeg(_ data: Data) throws -> Picture {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(src) == 1,
              let type = CGImageSourceGetType(src) as String?,
              let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString:Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 64_000_000 / h,
              CGImageSourceGetStatus(src) == .statusComplete else { throw Issue.invalid }
        if type == "public.jpeg" {
            guard CGImageSourceCreateImageAtIndex(src,0,[kCGImageSourceShouldCacheImmediately:true] as CFDictionary) != nil,
                  CGImageSourceGetStatusAtIndex(src,0) == .statusComplete else { throw Issue.invalid }
            return Picture(bytes:data,width:w,height:h)
        }
        guard ["public.png","org.webmproject.webp"].contains(type) else { throw Issue.unsupported }
        let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true, kCGImageSourceThumbnailMaxPixelSize:max(w,h)]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src,0,options as CFDictionary),
              image.width * image.height == w * h,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:0,
                                  space:space,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { throw Issue.invalid }
        let rect = CGRect(x:0,y:0,width:image.width,height:image.height)
        ctx.setFillColor(red:1,green:1,blue:1,alpha:1)
        ctx.fill(rect)
        ctx.draw(image,in:rect)
        let bytes = NSMutableData()
        guard let rgb = ctx.makeImage(), let dst = CGImageDestinationCreateWithData(bytes,"public.jpeg" as CFString,1,nil)
            else { throw Issue.invalid }
        CGImageDestinationAddImage(dst,rgb,[kCGImageDestinationLossyCompressionQuality:0.95] as CFDictionary)
        guard CGImageDestinationFinalize(dst) else { throw Issue.invalid }
        return Picture(bytes:bytes as Data,width:image.width,height:image.height)
    }

    static func library(_ item: ITLibMediaItem?, id:String) -> Data? {
        guard let item, String(format:"%016llX",item.persistentID.uint64Value) == id else { return nil }
        if let data = item.artwork?.imageData, !data.isEmpty { return data }
        // Exact persistent ID only. Never query Music for a synthetic catalog.
        let script = """
        tell application "Music"
          set hits to (every track of library playlist 1 whose persistent ID is "\(id)")
          if (count hits) is not 1 then return missing value
          set t to item 1 of hits
          if (count artworks of t) is 0 then return missing value
          return raw data of artwork 1 of t
        end tell
        """
        var error: NSDictionary?
        guard let result = NSAppleScript(source:script)?.executeAndReturnError(&error),
              error == nil, result.descriptorType != 0x6d736e67 else { return nil }
        return result.data
    }

    struct Changed: LocalizedError {
        var errorDescription: String? { "[audio.changed] The staged audio changed during artwork processing. Nothing saved." }
    }

    // Hold the original inode across callbacks. A failed artwork lookup is
    // recoverable only while this exact audio file is still in place.
    @discardableResult
    static func update(_ file:URL, ext:String, id:String, load:() -> Data?, log:(String)->Void, warning: (String)->Void = { _ in }) throws -> stat {
        let fd = open(file.path,O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Changed() }
        defer { close(fd) }
        var expected = stat()
        guard fstat(fd,&expected) == 0, expected.st_mode & S_IFMT == S_IFREG,
              expected.st_nlink == 1, expected.st_size > 0 else { throw Changed() }
        let original = try Data(contentsOf:file,options:.uncached)
        func require(_ identity: stat, bytes: Data) throws {
            var now = stat()
            guard lstat(file.path,&now) == 0, now.st_mode & S_IFMT == S_IFREG, now.st_nlink == 1,
                  now.st_dev == identity.st_dev, now.st_ino == identity.st_ino,
                  now.st_size == identity.st_size, now.st_mtimespec.tv_sec == identity.st_mtimespec.tv_sec,
                  now.st_mtimespec.tv_nsec == identity.st_mtimespec.tv_nsec,
                  (try? Data(contentsOf:file, options:.mappedIfSafe)) == bytes else { throw Changed() }
        }
        var expectedBytes = original
        do {
            var state = "artwork.preserved"
            func prepare(_ existing: Data?) throws -> Picture {
                guard let raw = existing ?? load() else { throw Issue.missing }
                let picture = try jpeg(raw)
                if existing == nil { state = "artwork.added" }
                else if picture.bytes != existing { state = "artwork.jpeg" }
                return picture
            }
            let result:Data?
            switch ext.lowercased() {
            case "m4a","mp4": result = try movie(original,prepare)
            case "mp3": result = try mp3(original,prepare)
            case "flac": result = try flac(original,prepare)
            default: throw Issue.unsupported
            }
            if let result {
                // Only a replacement we created can become the publication baseline.
                let fresh = file.deletingLastPathComponent().appendingPathComponent(".cover-" + UUID().uuidString)
                try result.write(to:fresh,options:.withoutOverwriting)
                defer { _ = unlink(fresh.path) }
                var created = stat()
                guard lstat(fresh.path,&created) == 0, created.st_mode & S_IFMT == S_IFREG,
                      created.st_nlink == 1, created.st_size == result.count else { throw Changed() }
                try require(expected,bytes:original)
                guard rename(fresh.path,file.path) == 0 else { throw Issue.write }
                expected = created
                expectedBytes = result
            }
            try require(expected,bytes:expectedBytes)
            log("INFO [\(state)] \(id) Artwork \(state == "artwork.preserved" ? "kept" : "saved as JPEG").")
        } catch is Changed {
            throw Changed()
        } catch {
            try require(expected,bytes:original)
            let issue = error as? Issue ?? .write
            warning(issue.rawValue)
            log("WARN [\(issue.rawValue)] \(id) Could not retrieve, convert or safely store artwork. Keeping the original audio and image.")
        }
        return expected
    }
    typealias Prepare = (Data?) throws -> Picture
    private static func number(_ n:Int,_ count:Int = 4, sync:Bool = false) throws -> Data {
        let shift = sync ? 7 : 8
        guard n >= 0, n < (1 << (count*shift)) else { throw Issue.unsupported }
        return Data((0..<count).reversed().map { UInt8((n >> ($0*shift)) & (sync ? 127:255)) })
    }
    private static func read(_ data:Data,_ offset:Int,_ count:Int = 4,sync:Bool = false) throws -> Int {
        guard offset >= 0, offset <= data.count-count else { throw Issue.invalid }
        var n = 0
        for b in data[offset..<offset+count] {
            guard (!sync || b < 128), n <= Int.max >> 8 else { throw Issue.invalid }
            n = (n << (sync ? 7:8)) + Int(b)
        }
        return n
    }
    struct Atom { let type:String; let range:Range<Int> }
    private static func atoms(_ data:Data,_ region:Range<Int>) throws -> [Atom] {
        var pos = region.lowerBound, list = [Atom]()
        guard region.upperBound <= data.count else { throw Issue.invalid }
        while pos < region.upperBound {
            let n = try read(data,pos)
            guard n >= 8, n <= region.upperBound-pos else { throw Issue.unsupported }
            let type = String(decoding:data[pos+4..<pos+8],as:UTF8.self)
            list.append(Atom(type:type,range:pos..<pos+n))
            pos += n
        }
        return list
    }
    private static func atom(_ name:String,_ body:Data) throws -> Data {
        try number(body.count+8) + Data(name.utf8) + body
    }
    // A keyed mdta list cannot be updated by appending iTunes FourCCs.
    // Inspect the original container before a trim can discard that evidence.
    static func movieMetadata(_ data: Data) throws -> (moov: Atom, items: Range<Int>?) {
        func single(_ name: String, in list: [Atom]) throws -> Range<Int>? {
            let matches = list.filter { $0.type == name }
            guard matches.count <= 1 else { throw Issue.unsupported }
            return matches.first?.range
        }
        let top = try atoms(data,0..<data.count)
        guard top.filter({$0.type=="moov"}).count == 1, let moov = top.first(where:{$0.type=="moov"}),
              top.contains(where:{$0.type=="mdat"}), !top.contains(where:{$0.type=="moof" || $0.type=="meta"}) else { throw Issue.unsupported }
        let movie = try atoms(data, moov.range.lowerBound+8..<moov.range.upperBound)
        guard !movie.contains(where: { $0.type == "meta" }) else { throw Issue.unsupported }
        guard let user = try single("udta", in: movie),
              let meta = try single("meta", in: atoms(data, user.lowerBound+8..<user.upperBound))
        else { return (moov, nil) }
        guard meta.count >= 12, try read(data, meta.lowerBound+8) == 0 else { throw Issue.unsupported }
        let children = try atoms(data, meta.lowerBound+12..<meta.upperBound)
        guard !children.contains(where: { $0.type == "keys" }),
              let handler = try single("hdlr", in: children), handler.count >= 20,
              data[handler.lowerBound+16..<handler.lowerBound+20].elementsEqual("mdir".utf8)
        else { throw Issue.unsupported }
        return (moov, try single("ilst", in: children).map { $0.lowerBound+8..<$0.upperBound })
    }
    // FFmpeg exposes an iTunes free-form item by its name, regardless of
    // domain. Inspect only the item's immediate children, never its artwork.
    private static func movieFlagAlias(_ data: Data, _ item: Atom) throws -> Bool? {
        guard item.type == "----" else { return nil }
        let fields = try atoms(data, item.range.lowerBound+8..<item.range.upperBound)
        let names = fields.filter { $0.type == "name" }
        guard let name = names.first, names.count == 1, name.range.count >= 12,
              let key = String(data: data[name.range.lowerBound+12..<name.range.upperBound], encoding: .utf8)
        else { throw Issue.invalid }
        guard CompilationFlag.matches(key) else { return nil }
        let values = fields.filter { $0.type == "data" }
        return !values.isEmpty && values.allSatisfy {
            let range = $0.range
            guard range.count > 16,
                  let text = String(data: data[range.lowerBound+16..<range.upperBound], encoding: .utf8)
            else { return false }
            return CompilationFlag.active(text)
        }
    }

    // A demuxer can hide duplicate fields. Inspect saved playlist items
    // directly, including copies recovered from an older development build.
    static func verifyMovieFlag(_ data: Data, items: Range<Int>?) throws {
        guard let items else { throw Issue.invalid }
        var found = false
        for item in try atoms(data, items) {
            if item.type == "cpil" {
                let values = try atoms(data, item.range.lowerBound+8..<item.range.upperBound)
                guard !found, values.count == 1, let value = values.first, value.type == "data",
                      value.range.count == 17, data[value.range.upperBound-1] == 1 else { throw Issue.invalid }
                found = true
            } else if try movieFlagAlias(data, item) == false {
                throw Issue.invalid
            }
        }
        guard found else { throw Issue.invalid }
    }

    static func movie(_ data:Data,_ prepare:Prepare, fields: [Data:Data]? = nil,
                      originalItems: Data? = nil) throws -> Data? {
        let moov = try movieMetadata(data).moov
        func rewrite(_ region:Range<Int>,_ names:ArraySlice<String>) throws -> Data? {
            let name = names.first!
            let list = try atoms(data,region)
            let found = list.filter { $0.type == name }
            guard found.count <= 1 else { throw Issue.unsupported }
            let old = found.first?.range ?? region.upperBound..<region.upperBound
            let body:Data
            if name == "ilst", let fields {
                // FourCCs such as ©alb use single-byte Mac Roman, not UTF-8.
                let start = old.isEmpty ? old.upperBound : old.lowerBound + 8
                var items = Data()
                let current = try atoms(data,start..<old.upperBound)
                if let originalItems {
                    // Stream copy may drop or reinterpret arbitrary iTunes
                    // items (including repeated ---- keys). Restore them from
                    // the source, except for fields we own and prepared art.
                    let covers = current.filter { $0.type == "covr" }
                    for item in try atoms(originalItems,0..<originalItems.count) {
                        if item.type == "covr" && !covers.isEmpty { continue }
                        let key = originalItems.subdata(in:item.range.lowerBound+4..<item.range.lowerBound+8)
                        if fields[key] == nil, try movieFlagAlias(originalItems, item) == nil {
                            items += originalItems[item.range]
                        }
                    }
                    for cover in covers { items += data[cover.range] }
                } else {
                    for item in current {
                        let key = data.subdata(in:item.range.lowerBound+4..<item.range.lowerBound+8)
                        if fields[key] == nil, try movieFlagAlias(data, item) == nil { items += data[item.range] }
                    }
                }
                for key in fields.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                    let entry = try atom("data",fields[key]!)
                    items += try number(entry.count+8) + key + entry
                }
                body = items
            } else if name == "covr" {
                let children = old.isEmpty ? [] : try atoms(data,old.lowerBound+8..<old.upperBound)
                guard children.isEmpty || children.first?.type == "data" else { throw Issue.unsupported }
                let first = children.first?.range
                var raw:Data?
                if let first {
                    guard first.count > 16 else { throw Issue.invalid }
                    raw = data.subdata(in:first.lowerBound+16..<first.upperBound)
                }
                let image = try prepare(raw)
                if let first, image.bytes == raw, try read(data,first.lowerBound+8) == 13 { return nil }
                let field = try atom("data",number(13) + number(0) + image.bytes)
                body = field + data[(first?.upperBound ?? old.upperBound)..<old.upperBound]
            } else {
                let prefix = name == "meta" ? 4 : 0
                guard old.isEmpty || old.count >= 8+prefix else { throw Issue.invalid }
                let start = old.isEmpty ? old.upperBound : old.lowerBound+8+prefix
                var header = Data()
                if name == "meta" {
                    header = old.isEmpty ? try number(0) + atom("hdlr",Data(repeating:0,count:8) + Data("mdirappl".utf8) + Data(repeating:0,count:9)) : data.subdata(in:start-4..<start)
                }
                guard let changed = try rewrite(start..<old.upperBound,names.dropFirst()) else { return nil }
                body = header + changed
            }
            return try data.subdata(in:region.lowerBound..<old.lowerBound) + atom(name,body) + data[old.upperBound..<region.upperBound]
        }
        guard let new = try rewrite(moov.range,["moov","udta","meta","ilst","covr"][...]) else { return nil }
        // Keep every mdat at its original offset even in a fast-start file.
        var result = data
        if moov.range.upperBound == data.count { result.replaceSubrange(moov.range,with:new) }
        else {
            result.replaceSubrange(moov.range,with:try atom("free",Data(repeating:0,count:moov.range.count-8)))
            result.append(new)
        }
        return result
    }
    private static func flac(_ data:Data,_ prepare:Prepare) throws -> Data? {
        guard data.starts(with:"fLaC".utf8) else { throw Issue.unsupported }
        var pos = 4, last = 0, front:Range<Int>?, raw:Data?, declared = false
        repeat {
            last = pos
            let size = try read(data,pos+1,3)
            pos += 4
            guard size <= data.count-pos else { throw Issue.invalid }
            if data[last] & 127 == 6, size >= 32, try read(data,pos) == 3, front == nil {
                let mime = try read(data,pos+4)
                guard mime <= size-32 else { throw Issue.invalid }
                let description = try read(data,pos+8+mime)
                let offset = pos+32+mime+description
                guard offset <= pos+size, try read(data,offset-4) == pos+size-offset else { throw Issue.invalid }
                raw = data.subdata(in:offset..<pos+size)
                declared = data[pos+8..<pos+8+mime].elementsEqual("image/jpeg".utf8)
                front = last..<pos+size
            }
            pos += size
        } while data[last] & 128 == 0
        let image = try prepare(raw)
        if image.bytes == raw && declared { return nil }
        var payload = try number(3) + number(10) + Data("image/jpeg".utf8)
        for n in [0,image.width,image.height,24,0,image.bytes.count] { payload += try number(n) }
        payload += image.bytes
        var result = data
        if front == nil { result[last] &= 127 }
        let flag:UInt8 = front == nil || front?.lowerBound == last ? 134 : 6
        result.replaceSubrange(front ?? pos..<pos,with:try Data([flag]) + number(payload.count,3) + payload)
        return result
    }
    private static func mp3(_ data:Data,_ prepare:Prepare) throws -> Data? {
        let tagged = data.starts(with:"ID3".utf8)
        guard !tagged || data.count >= 10 else { throw Issue.invalid }
        let v:UInt8 = tagged ? data[3] : 3
        guard [3,4].contains(v), !tagged || data[5] == 0 else { throw Issue.unsupported }
        let end = tagged ? try 10 + read(data,6,sync:true) : 0
        guard end < data.count else { throw Issue.invalid }
        var pos = tagged ? 10 : 0, front:Range<Int>?, raw:Data?, declared = false
        while pos < end && data[pos] != 0 {
            let n = try read(data,pos+4,sync:v==4)
            guard n > 0, n <= end-pos-10 else { throw Issue.invalid }
            let next = pos+10+n
            if data[pos..<pos+4].elementsEqual("APIC".utf8), front == nil {
                guard data[pos+9] == 0, let zero = data[pos+11..<next].firstIndex(of:0), zero+2 < next else { throw Issue.unsupported }
                if data[zero+1] == 3 {
                    declared = data[pos+11..<zero].elementsEqual("image/jpeg".utf8)
                    let step = [1,2].contains(data[pos+10]) ? 2 : 1
                    var cursor = zero+2
                    while cursor+step <= next && data[cursor..<cursor+step].contains(where:{$0 != 0}) { cursor += step }
                    guard cursor+step < next else { throw Issue.invalid }
                    raw = data.subdata(in:cursor+step..<next)
                    front = pos..<next
                }
            }
            pos = next
        }
        let image = try prepare(raw)
        if raw == image.bytes && declared { return nil }
        let payload = Data([0]) + Data("image/jpeg".utf8) + Data([0,3,0]) + image.bytes
        let frame = try Data("APIC".utf8) + number(payload.count,sync:v==4) + Data([0,0]) + payload
        var tags = tagged ? data.subdata(in:10..<end) : Data()
        if let front { tags.replaceSubrange(front.lowerBound-10..<front.upperBound-10,with:frame) }
        else { tags.insert(contentsOf:frame,at:0) }
        let header = try Data("ID3".utf8) + Data([v,0,0]) + number(tags.count,sync:true)
        return header + tags + data[end...]
    }
}
