// Match ffprobe's eligible picture codecs to the embedded bytes, independently
// of the APIC description and any inaccurate MIME label supplied by a tagger.
enum CoverCodec: String {
    case mjpeg, png, webp

    init?<Bytes: Collection>(image: Bytes) where Bytes.Element == UInt8 {
        if image.starts(with: [0xff, 0xd8]) { self = .mjpeg }
        else if image.starts(with: [137,80,78,71,13,10,26,10]) { self = .png }
        else if image.starts(with: "RIFF".utf8) && image.dropFirst(8).starts(with: "WEBP".utf8) { self = .webp }
        else { return nil }
    }
}

// The stream mapper and the independent ID3 reader must pick the same cover.
// Count every picture, including back covers. "Other" is a fallback only
// when it is the only picture, never a reason to ignore a later front cover.
struct CoverSelection<Value> {
    enum Role { case front, other, unrelated }

    private(set) var count = 0
    private(set) var front: Value?
    private var other: Value?

    mutating func consider(_ role: Role, _ value: @autoclosure () -> Value? = nil) {
        count += 1
        switch role {
        case .front where front == nil: front = value()
        case .other where count == 1: other = value()
        default: break
        }
    }

    var selected: Value? { front ?? (count == 1 ? other : nil) }
}
