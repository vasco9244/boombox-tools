import Foundation
import Darwin

struct Preferences: Codable, Equatable {
    var language: String?
    var playlist_album_artist: String?

    var artist: String { playlist_album_artist ?? "Various Artists" }
    static func parse(_ root: [String: Any]) throws -> Preferences {
        var values = Preferences()
        if let raw = root["language"] {
            guard let value = raw as? String, ["ja", "en", "auto"].contains(value) else {
                throw PreferenceError("language: auto / ja / en")
            }
            values.language = value
        }
        if let raw = root["playlist_album_artist"] {
            guard let value = raw as? String, valid(value) else {
                throw PreferenceError(ui("playlist_album_artist の名前を確認してください"))
            }
            values.playlist_album_artist = value
        }
        return values
    }
    static func valid(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 255 &&
        name.trimmingCharacters(in:.whitespacesAndNewlines) == name &&
        name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }
    static func current() throws -> Preferences {
        guard let bytes = try readPersonalFile(personalURL) else { return Preferences() }
        guard let fields = try JSONSerialization.jsonObject(with:bytes) as? [String:Any],
              fields["schema_version"] as? Int == 1 else { throw PreferenceError(ui("設定形式を確認してください")) }
        return try parse(fields)
    }
}
struct PreferenceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    let denied: Bool
    init(_ value:String, denied:Bool = false) { message = value; self.denied = denied }
}
var personalURL: URL {
    let environment = ProcessInfo.processInfo.environment
    let home = environment["HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory()
    let base = environment["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? home + "/.config"
    let configDir = URL(fileURLWithPath: base).appendingPathComponent("boombox-tools")
    return configDir.appendingPathComponent("config.json")
}
func readPersonalFile(_ file: URL) throws -> Data? {
    var st = stat()
    if lstat(file.deletingLastPathComponent().path, &st) == 0, st.st_mode & S_IFMT != S_IFDIR { throw PreferenceError(ui("設定ディレクトリがリンクです")) }
    let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    if fd == -1 && errno == ENOENT { return nil }
    guard fd >= 0 else {
        if errno == EACCES || errno == EPERM { throw PreferenceError(ui("設定の読み取り権限を確認してください"),denied:true) }
        throw PreferenceError(ui("設定ファイルを開けません"))
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= 1048576 else { throw PreferenceError(ui("設定は1MiB以下の通常ファイルにしてください")) }
    return try handle.readToEnd() ?? Data()
}
