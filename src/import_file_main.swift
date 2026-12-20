import Foundation
import Dispatch
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main struct ImportFileMain {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--help"] || arguments == ["-h"] {
            print("使い方: boombox-import-file [--dry-run] [--playlist NAME]")
            return
        }
        func log(_ message: String) { FileHandle.standardError.write(Data((message + "\n").utf8)) }
        do {
            var playlist: String?, dryRun = false, i = 0
            while i < arguments.count {
                switch arguments[i] {
                case "--dry-run" where !dryRun: dryRun = true
                case "--playlist" where playlist == nil:
                    i += 1
                    guard i < arguments.count, !arguments[i].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          !arguments[i].hasPrefix("--") else { log("ERROR プレイリスト名を指定してください"); exit(2) }
                    playlist = arguments[i]
                default: log("ERROR 未対応の引数: " + arguments[i]); exit(2)
                }
                i += 1
            }
            func executable(_ name: String) throws -> URL {
                let fm = FileManager.default
                for path in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
                    let url = URL(fileURLWithPath: String(path)).appendingPathComponent(name)
                    if fm.isExecutableFile(atPath: url.path) { return url }
                }
                throw MusicImportError("必要なコマンドがありません: " + name)
            }
            let cancellation = ImportCancellation()
            ImportProcesses.interrupted = cancellation.requested
            guard let executableURL = Bundle.main.executableURL else { throw MusicImportError("実行パスを確認できません") }
            let bridgeURL = executableURL.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources/music_import_bridge.js")
            let bridge: MusicRequest = { action, params in
                var request = params; request["action"] = action
                let data = try JSONSerialization.data(withJSONObject: request)
                if action != "inspect" { log("INFO Music操作開始: \(action)") }
                do {
                    let result = try ImportProcesses.output(URL(fileURLWithPath: "/usr/bin/osascript"), ["-l", "JavaScript", bridgeURL.path, String(decoding: data, as: UTF8.self)], timeout: 120)
                    let response = try JSONSerialization.jsonObject(with: result, options: [.fragmentsAllowed])
                    if action != "inspect" { log("INFO Music操作完了: \(action)") }
                    return response
                } catch {
                    throw MusicImportError("Music操作 \(action): \(error.localizedDescription)")
                }
            }
            var importer = FileImporter(ffmpeg: try executable("ffmpeg"), ffprobe: try executable("ffprobe"), shasum: URL(fileURLWithPath: "/usr/bin/shasum"), bridge: bridge, log: { message in
                if dryRun && (message.hasPrefix("IMPORT ") || message.hasPrefix("SKIP ")) { print(message) } else { log(message) }
            })
            importer.cancelled = { cancellation.requested() }
            let support = MusicImport.support(in: FileManager.default.homeDirectoryForCurrentUser)
            let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            exit(Int32(try importer.importDirectory(directory, support: support, playlist: playlist, dryRun: dryRun)))
        } catch { log("ERROR " + error.localizedDescription); exit(1) }
    }
}
