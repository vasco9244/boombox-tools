import Foundation

// One vocabulary for free-form iTunes items, Vorbis comments and ID3 text.
// Only field names and flag values are normalized, never unrelated tag data.
enum CompilationFlag {
    private static let padding = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0\u{feff}"))

    static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: padding).uppercased()
    }

    static func matches(_ name: String) -> Bool {
        let key = normalized(name)
        return key == "TCMP" || key == "COMPILATION"
    }

    static func active(_ value: String) -> Bool {
        ["1", "TRUE", "YES"].contains(normalized(value))
    }

    // Split at an encoding-aligned terminator. The value may have its own BOM.
    static func userText(_ payload: Data) throws -> (name: String, value: Data, codec: String.Encoding) {
        guard let encoding = payload.first else { throw CocoaError(.fileReadCorruptFile) }
        let codec: String.Encoding
        let width: Int
        switch encoding {
        case 0: codec = .isoLatin1; width = 1
        case 1: codec = .utf16; width = 2
        case 2: codec = .utf16BigEndian; width = 2
        case 3: codec = .utf8; width = 1
        default: throw CocoaError(.fileReadCorruptFile)
        }
        let start = payload.startIndex + 1
        var end = start
        while end + width <= payload.endIndex {
            if payload[end] == 0 && (width == 1 || payload[end + 1] == 0) {
                guard let name = String(data: payload[start..<end], encoding: codec) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let value = payload[(end + width)...]
                // Some v2.3 writers place the byte order mark on the
                // description only. Respect the same byte order for its value.
                let inheritLE = encoding == 1 && payload[start..<end].starts(with: [255,254]) &&
                    !value.starts(with: [255,254]) && !value.starts(with: [254,255])
                return (normalized(name),
                        value, inheritLE ? .utf16LittleEndian : codec)
            }
            end += width
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    static func id3Value(_ id: String, _ payload: Data) throws -> Bool? {
        if id == "TXXX" {
            let field = try userText(payload)
            guard matches(field.name) else { return nil }
            return active(String(data: field.value, encoding: field.codec) ?? "")
        }
        guard id == "TCMP" else { return nil }
        let codecs: [String.Encoding] = [.isoLatin1, .utf16, .utf16BigEndian, .utf8]
        guard let code = payload.first, code < 4 else { return false }
        return active(String(data: payload.dropFirst(), encoding: codecs[Int(code)]) ?? "")
    }
}
