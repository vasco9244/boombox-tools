import Foundation

// Capture placeholders before evaluating the translation. Values such as paths,
// titles and labels are inserted once, never searched for translatable text.
struct UIMessage: ExpressibleByStringInterpolation, StringInterpolationProtocol {
    typealias StringInterpolation = UIMessage
    var key = ""
    var arguments: [String] = []
    init(literalCapacity:Int, interpolationCount:Int) { arguments.reserveCapacity(interpolationCount) }
    init(stringLiteral text:String) { key = text }
    init(stringInterpolation value:UIMessage) { self = value }
    mutating func appendLiteral(_ text:String) { key += text }
    mutating func appendInterpolation<T>(_ value:T) {
        key += "{\(arguments.count)}"
        arguments.append(String(describing:value))
    }

    private static let english: [String:String] = {
        let env = ProcessInfo.processInfo.environment
        guard env["BOOMBOX_UI"] == "en", let path = env["BOOMBOX_MESSAGES"],
              let bytes = try? Data(contentsOf:URL(fileURLWithPath:path)),
              let map = try? JSONDecoder().decode([String:String].self,from:bytes) else { return [:] }
        return map
    }()
    static var machineTable = false
    static let quiet = ProcessInfo.processInfo.environment["BOOMBOX_DETAIL"] == "quiet"
    static let verbose = ProcessInfo.processInfo.environment["BOOMBOX_DETAIL"] == "verbose"
    func render() -> String {
        let singular = arguments.first == "1" ? Self.english[key + "#one"] : nil
        let translation = Self.machineTable ? nil : (singular ?? Self.english[key])
        let pattern = translation ?? key
        if arguments.isEmpty { return pattern }
        var result = "", rest = pattern[...]
        while let brace = rest.firstIndex(of:"{"), let close = rest[brace...].firstIndex(of:"}"),
              let n = Int(rest[rest.index(after:brace)..<close]), arguments.indices.contains(n) {
            result += rest[..<brace]
            result += arguments[n]
            rest = rest[rest.index(after:close)...]
        }
        return result + rest
    }
}
func ui(_ message:UIMessage) -> String { message.render() }
