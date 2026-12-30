import Foundation
import CoreFoundation

struct VideoIdentity {
    let canonicalURL: String
    let marker: String
    let expectedVideoID: String?
}

enum VideoPolicy {
    private static func identifier(_ site:String,_ id:String) -> String {
        #if BOOMBOX_UNIFIED
        // The validated extractor name cannot contain a colon. IDs may.
        return site + ":" + id
        #else
        return "boombox-tools:" + site + ":" + id
        #endif
    }
    static func watchVideoID(_ url: URLComponents) throws -> String {
        let hosts = ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"]
        guard let host = url.host?.lowercased(), url.port == nil else { throw MusicImportError("Invalid video URL.") }
        var value = ""
        if host == "youtu.be" {
            value = String(url.path.dropFirst())
        } else if hosts.contains(host) {
            if url.path == "/watch" {
                let ids = (url.queryItems ?? []).filter { $0.name == "v" }
                if ids.count == 1 { value = ids[0].value ?? "" }
            } else {
                let parts = url.path.components(separatedBy: "/")
                if parts.count == 3, ["shorts", "live"].contains(parts[1]) { value = parts[2] }
            }
        }
        guard value.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil, value.count == 11 else {
            throw MusicImportError("Enter a single-video URL.")
        }
        return value
    }
    static func identity(_ address: String, extract: (String) throws -> [String: Any]) throws -> (VideoIdentity, [String: Any]?) {
        guard !address.contains(where: { $0.isWhitespace }), let url = URLComponents(string: address),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil else {
            throw MusicImportError("Specify one HTTP(S) video URL.")
        }
        if ["youtu.be", "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com"].contains(host) {
            let id = try watchVideoID(url)
            // Use the same identity for all URL forms of a video.
            return (VideoIdentity(canonicalURL: "https://www.youtube.com/watch?v=" + id, marker: identifier("youtube",id), expectedVideoID: id), nil)
        }
        let info = try extract(address)
        if info["entries"] != nil || ["playlist", "multi_video"].contains(info["_type"] as? String ?? "") { throw MusicImportError("Multiple videos unsupported.") }
        let site = (info["extractor_key"] as? String ?? info["extractor"] as? String ?? "").lowercased()
        guard !site.isEmpty, !site.contains(":"), site != "file", let id = info["id"] as? String, !id.isEmpty, !site.contains(where: { $0.isNewline }), !id.contains(where: { $0.isNewline }) else { throw MusicImportError("Cannot verify video ID.") }
        return (VideoIdentity(canonicalURL: address, marker: identifier(site,id), expectedVideoID: nil), info)
    }
    static func number(_ value: Any?) -> Double {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite, n.doubleValue > 0 else { return 0 }
        return n.doubleValue
    }
    static func format(_ info: [String: Any], best: Bool) throws -> [String: Any] {
        let candidates = (info["formats"] as? [[String: Any]] ?? []).filter {
            $0["vcodec"] as? String == "none" && ($0["acodec"] as? String ?? "none") != "none" && ($0["has_drm"] as? Bool != true) && ($0["format_id"] as? String)?.isEmpty == false
        }
        if best {
            guard let last = candidates.last else { throw MusicImportError("No audio-only format available.") }
            return last
        }
        func score(_ f: [String: Any]) -> [Double] {
            let abr = number(f["abr"]), size = number(f["filesize"])
            return [abr > 0 ? abr : number(f["tbr"]), number(f["asr"]), size > 0 ? size : number(f["filesize_approx"])]
        }
        let aac = candidates.filter {
            let codec = ($0["acodec"] as? String ?? "").lowercased()
            return (codec.hasPrefix("mp4a") || codec.hasPrefix("aac")) && score($0)[0] > 0
        }
        guard var selected = aac.first else { throw MusicImportError("No AAC audio with a known bitrate.") }
        for item in aac.dropFirst() where score(selected).lexicographicallyPrecedes(score(item)) { selected = item }
        return selected
    }
    static func date(_ info: [String: Any]) -> String {
        if let n = info["timestamp"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite,
           n.doubleValue >= -62135596800, n.doubleValue < 253402268400 {
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = TimeZone(secondsFromGMT: 9 * 3600)
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.string(from: Date(timeIntervalSince1970: floor(n.doubleValue)))
        }
        guard let day = info["upload_date"] as? String, day.count == 8,
              day.range(of: "^[0-9]{8}$", options: .regularExpression) != nil else { return "" }
        let parser = DateFormatter(); parser.calendar = Calendar(identifier: .gregorian); parser.locale = Locale(identifier: "en_US_POSIX"); parser.timeZone = TimeZone(secondsFromGMT: 0); parser.dateFormat = "yyyyMMdd"; parser.isLenient = false
        guard let parsed = parser.date(from: day), parser.string(from: parsed) == day else { return "" }
        parser.dateFormat = "yyyy-MM-dd"; return parser.string(from: parsed)
    }
    static func tags(_ info: [String: Any], marker: String, title: String?, artist: String?, album: String?) -> [String: String] {
        func clean(_ s: String?) -> String { (s ?? "").replacingOccurrences(of: "\0", with: "") }
        let uploader = info["uploader"] as? String
        let trackTitle = clean(title ?? info["title"] as? String)
            .trimmingCharacters(in: CharacterSet(charactersIn: " \u{3000}"))
        return ["title": trackTitle, "artist": clean(artist ?? ((uploader?.isEmpty == false) ? uploader : info["channel"] as? String)), "album": clean(album ?? info["album"] as? String), "date": date(info), "comment": marker]
    }
}
