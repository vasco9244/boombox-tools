import Foundation

struct VideoDownloadResult {
    let audio: URL
    let thumbnail: VideoArtwork?
    var codec: String? = nil
}

// Only acquisition is delegated to yt-dlp; no Python plugins or audio postprocessors.
struct VideoDownload {
    var configFile: URL?
    var cookiesFromBrowser: String?
    let executable: URL
    let ffmpeg: URL
    let run: (URL, [String], URL?, Data?) throws -> Data
    let log: (String) -> Void

    private var baseArguments: [String] {
        var args = ["--ignore-config", "--no-cache-dir", "--no-playlist", "--no-plugin-dirs", "--no-exec"]
        if let configFile { args += ["--config-locations", configFile.path] }
        if let cookiesFromBrowser { args += ["--cookies-from-browser", cookiesFromBrowser] }
        return args
    }

    func extract(_ address: String) throws -> [String: Any] {
        let data = try run(executable, baseArguments + ["--dump-single-json", "--skip-download", "--", address], nil, nil)
        guard let info = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              info["entries"] == nil, !["playlist", "multi_video"].contains(info["_type"] as? String ?? "") else {
            throw MusicImportError("Cannot obtain metadata for one video.")
        }
        return info
    }

    // yt-dlp supplies candidates in preference order, best last. Nominal
    // dimensions do not tell us how much of each image is usable.
    private func artworkRequest(_ info: [String: Any]) -> (info: [String: Any], count: Int) {
        guard let thumbnails = info["thumbnails"] as? [[String: Any]], thumbnails.count > 1 else { return (info, 0) }
        var used = Set<String>()
        let distinct = thumbnails.reversed().filter {
            guard let url = $0["url"] as? String, !url.isEmpty else { return false }
            return used.insert(url).inserted
        }
        var candidates = Array(distinct.reversed())
        for i in candidates.indices {
            candidates[i]["preference"] = i
            candidates[i]["id"] = String(i)
        }
        var request = info
        request["thumbnails"] = candidates
        return (request, candidates.count)
    }

    private func largestCover(_ covers: [URL], candidateCount: Int) throws -> VideoArtwork? {
        guard !covers.isEmpty else { return nil }
        guard covers.count <= max(1, candidateCount) else { throw MusicImportError("Multiple thumbnails.") }
        var seen = Set<Int>()
        var candidates: [(file: URL, rank: Int, limit: Int)] = []
        for cover in covers {
            let rank: Int
            if candidateCount > 1 {
                let stem = cover.deletingPathExtension().lastPathComponent
                guard let index = Int(stem.dropFirst("cover.".count)), stem == "cover.\(index)",
                      (0..<candidateCount).contains(index), seen.insert(index).inserted else {
                    throw MusicImportError("Invalid thumbnail ID.")
                }
                rank = index
            } else {
                rank = 0
            }
            candidates.append((cover, rank, VideoArtwork.upperBound(cover) ?? Int.max))
        }
        // A marked canvas can never rule out a smaller clean thumbnail.
        candidates.sort { ($0.limit, $0.rank) > ($1.limit, $1.rank) }
        var best: (artwork: VideoArtwork, rank: Int)?
        for (cover, rank, limit) in candidates {
            if let best, !best.artwork.hasPlayButton, (limit, rank) <= (best.artwork.side, best.rank) { break }
            let image: VideoArtwork
            do {
                image = try VideoArtwork.inspect(cover, ffmpeg: ffmpeg)
            } catch {
                if ImportProcesses.interrupted() { throw error }
                continue
            }
            if let best {
                if image.hasPlayButton != best.artwork.hasPlayButton {
                    if image.hasPlayButton { continue }
                } else if (image.side, rank) <= (best.artwork.side, best.rank) { continue }
            }
            best = (image, rank)
        }
        guard let best else { throw MusicImportError("No readable thumbnails.") }
        if best.artwork.hasPlayButton {
            log("WARN All readable thumbnails have a play button. Keeping it in the largest square.")
        }
        return best.artwork
    }

    func download(info: [String: Any], selected: [String: Any], work: URL) throws -> VideoDownloadResult {
        guard let id = selected["format_id"] as? String, !id.isEmpty,
              !id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0 == "\"" || $0 == "\\" }) else {
            throw MusicImportError("Cannot safely select audio format ID.")
        }
        let fm = FileManager.default
        // This must be a new private directory inside the caller's owned session.
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let artwork = artworkRequest(info)
        let payload = try JSONSerialization.data(withJSONObject: artwork.info)
        let args = baseArguments + ["--no-simulate", "--quiet", "--no-progress",
            "--load-info-json", "-", "-f", "bestaudio[format_id=\"" + id + "\"]",
            "-o", "audio.%(ext)s", "-o", "thumbnail:cover.%(ext)s", "--no-write-thumbnail",
            artwork.count > 1 ? "--write-all-thumbnails" : "--write-thumbnail",
            "--no-embed-metadata", "--no-embed-thumbnail", "--no-embed-chapters", "--no-embed-info-json",
            "--print", "after_move:%(filepath)j"]
        let data = try run(executable, args, work, payload)
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: { $0.isNewline })
        guard lines.count == 1, let line = lines.first,
              let path = try JSONSerialization.jsonObject(with: Data(line.utf8), options: [.fragmentsAllowed]) as? String,
              !path.isEmpty else { throw MusicImportError("Expected one downloaded file.") }
        let url = URL(fileURLWithPath: path, relativeTo: work.appendingPathComponent("", isDirectory: true)).absoluteURL
        func checked(_ file: URL) throws -> URL {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  MusicImport.contains(work, file), MusicImport.canonical(file.deletingLastPathComponent()).path == MusicImport.canonical(work).path else {
                throw MusicImportError("Download is outside the workspace or not a regular file.")
            }
            return MusicImport.canonical(file)
        }
        let audio = try checked(url)
        guard audio.lastPathComponent.hasPrefix("audio."), !audio.pathExtension.isEmpty,
              !["part", "ytdl", "tmp"].contains(audio.pathExtension.lowercased()) else {
            throw MusicImportError("Invalid audio download filename.")
        }
        let covers = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("cover.") }
        let cover = try largestCover(covers.map(checked), candidateCount: artwork.count)
        if cover == nil { log("INFO Thumbnail unavailable. Continuing without artwork.") }
        return VideoDownloadResult(audio: audio, thumbnail: cover, codec: selected["acodec"] as? String)
    }
}
