import Foundation
import Dispatch
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main struct ImportVideoMain {
    static func main() {
        func log(_ message: String) { FileHandle.standardError.write(Data((message + "\n").utf8)) }
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--help"] || args == ["-h"] { print("Usage: boombox-import-ytdlp [--best] [--dry-run] [--cookies-from-browser BROWSER[:PROFILE]] [--playlist NAME] [--title TITLE] [--artist ARTIST] [--album ALBUM] URL"); return }
        let options: VideoOptions
        do { options = try VideoOptions.parse(args) } catch { log("ERROR " + error.localizedDescription); exit(2) }
        let cancellation = ImportCancellation()
        ImportProcesses.interrupted = cancellation.requested
        do {
            func executable(_ name: String) throws -> URL {
                for path in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
                    let url = URL(fileURLWithPath: String(path)).appendingPathComponent(name)
                    if FileManager.default.isExecutableFile(atPath: url.path) { return url }
                }
                throw MusicImportError("Missing command  " + name)
            }
            let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/yt-dlp/config")
            let ffmpeg = try executable("ffmpeg"), ffprobe = try executable("ffprobe")
            let downloader = VideoDownload(configFile: FileManager.default.fileExists(atPath: config.path) ? config : nil,
                cookiesFromBrowser: options.cookiesFromBrowser, executable: try executable("yt-dlp"), ffmpeg: ffmpeg, run: { exe, args, dir, input in
                try ImportProcesses.output(exe, args, directory: dir, input: input, timeout: dir == nil ? 120 : 3600)
            }, log: log)
            let audio = VideoAudio(ffmpeg: ffmpeg, ffprobe: ffprobe, log: log)
            guard let executableURL = Bundle.main.executableURL else { throw MusicImportError("Cannot verify executable path.") }
            let bridgeURL = executableURL.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources/music_import_bridge.js")
            let bridge: MusicRequest = { action, params in
                var request = params; request["action"] = action
                let data = try JSONSerialization.data(withJSONObject: request)
                if action != "inspect" { log("INFO Music operation started.  " + action) }
                let response = try ImportProcesses.output(URL(fileURLWithPath: "/usr/bin/osascript"), ["-l", "JavaScript", bridgeURL.path, String(decoding: data, as: UTF8.self)], timeout: 120)
                let value = try JSONSerialization.jsonObject(with: response, options: [.fragmentsAllowed])
                if action != "inspect" { log("INFO Music operation complete.  " + action) }
                return value
            }
            let importer = VideoImporter(extract: downloader.extract, download: { try downloader.download(info: $0, selected: $1, work: $2) },
                prepare: { try audio.prepare(source: $0.audio, thumbnail: $0.thumbnail, work: $1, tags: $2, best: $3, expectedCodec: $0.codec) },
                verify: { try AudioMediaTools.verifyStoredCopy(ffmpeg: ffmpeg, ffprobe: ffprobe, source: $0, result: $1) },
                bridge: bridge, log: log, output: { print($0) }, cancelled: cancellation.requested)
            let support = MusicImport.support(in: FileManager.default.homeDirectoryForCurrentUser)
            try importer.run(options, support: support)
            if cancellation.requested() { exit(130) }
        } catch {
            if cancellation.requested() { log("ABORT Interrupted."); exit(130) }
            log("ERROR " + error.localizedDescription); exit(1)
        }
    }
}
