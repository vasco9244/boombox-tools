import Foundation

struct Catalog {
    var values = [String:String]()
    var errors = [String]()
    var missing = [String]()
    static func language(_ name:String) -> Bool {
        name.range(of:"^[a-zA-Z]{2,3}(-[a-zA-Z]{4})?(-[a-zA-Z]{2}|-[0-9]{3})?(-[A-Za-z0-9]{5,8})*$",options:.regularExpression) != nil
    }
    // Locale files are flat string dictionaries. Count JSON member names
    // before deserialization can merge duplicate keys (including escapes).
    static func members(_ string:String) -> [String] {
        let re = try! NSRegularExpression(pattern:#""(?:[^"\\]|\\.)*"\s*:"#)
        return re.matches(in:string,range:NSRange(string.startIndex...,in:string)).compactMap {
            guard let range = Range($0.range,in:string) else { return nil }
            return try? JSONDecoder().decode(String.self,from:Data(string[range].dropLast().utf8))
        }
    }
    static func variables(_ string:String) -> [String] {
        let pattern = try! NSRegularExpression(pattern:#"\{[a-z_]+\}"#)
        return pattern.matches(in:string,range:NSRange(string.startIndex...,in:string)).compactMap {
            Range($0.range,in:string).map { String(string[$0]) }
        }.sorted()
    }
    init(_ file:URL,base:[String:String]? = nil) {
        let tag = file.deletingPathExtension().lastPathComponent
        guard Self.language(tag) else { errors = ["invalid language tag"]; return }
        guard let info = try? file.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),
              info.isRegularFile == true, (info.fileSize ?? Int.max) <= 1048576,
              let d = try? Data(contentsOf:file),let s = String(data:d,encoding:.utf8),
              let parsed = try? JSONDecoder().decode([String:String].self,from:d) else {
            errors = ["invalid UTF-8 JSON"]; return
        }
        let keys = Self.members(s)
        guard Set(keys).count == keys.count, keys.count == parsed.count else { errors = ["duplicate key"]; return }
        for (key,text) in parsed {
            if let base, base[key] == nil { errors.append("unknown key \(key)"); continue }
            let vars = Self.variables(text)
            let target = base.map { Self.variables($0[key] ?? "") } ?? (key.hasPrefix("tracks.") ? ["{count}"] : [])
            guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,vars == target,
                  text.filter({ $0 == "{" || $0 == "}" }).count == 2*vars.count,
                  !text.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0) || (0x202a...0x202e).contains($0.value)}) else {
                errors.append("invalid value or placeholders \(key)"); continue
            }
            values[key] = text
        }
        if values.keys.contains(where:{$0.hasPrefix("tracks.")}) &&
            (!values.keys.contains("tracks.other") || !values.keys.contains("tracks.one")) {
            errors.append("incomplete plural")
            values = values.filter { !$0.key.hasPrefix("tracks.") }
        }
        if let base { missing = Set(base.keys).subtracting(values.keys).sorted() }
    }
}
