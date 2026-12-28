import Foundation

@main struct VideoSwiftTests {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]), ffmpeg = URL(fileURLWithPath: CommandLine.arguments[2]), ffprobe = URL(fileURLWithPath: CommandLine.arguments[3])
        func check(_ ok: Bool, _ label: String) throws { guard ok else { throw MusicImportError("FAIL " + label) }; print("PASS " + label) }
        func reject(_ label: String, _ body: () throws -> Void) throws { do { try body() } catch { print("PASS " + label); return }; throw MusicImportError("FAIL " + label) }
        let id = "aB_12-xyZ90"
        for address in ["https://youtu.be/" + id, "https://www.youtube.com/watch?v=" + id + "&list=PL", "https://music.youtube.com/watch?v=" + id, "https://www.youtube.com/shorts/" + id] {
            let identity = try VideoPolicy.identity(address, extract: { _ in throw MusicImportError("unexpected lookup") }).0
            try check(identity.marker == "boombox-tools:youtube:" + id, "recognized video identity")
        }
        try reject("duplicate v") { _ = try VideoPolicy.identity("https://youtube.com/watch?v=" + id + "&v=" + id, extract: { _ in [:] }) }
        try reject("not HTTP") { _ = try VideoPolicy.identity("file:///tmp/audio", extract: { _ in [:] }) }
        let other = try VideoPolicy.identity("https://nico.ms/sm123", extract: { _ in ["extractor_key": "Niconico", "id": "sm123"] }).0
        try check(other.marker == "boombox-tools:niconico:sm123", "site and video ID from extractor")
        let formats: [[String: Any]] = [["vcodec": "none", "acodec": "aac", "format_id": "a", "abr": 128], ["vcodec": "none", "acodec": "aac", "format_id": "b", "abr": 192], ["vcodec": "none", "acodec": "opus", "format_id": "c", "abr": 160], ["vcodec": "none", "acodec": "aac", "format_id": "drm", "abr": 999, "has_drm": true]]
        try check(try VideoPolicy.format(["formats": formats], best: false)["format_id"] as? String == "b", "AAC selection")
        try check(try VideoPolicy.format(["formats": formats], best: true)["format_id"] as? String == "c", "best selection")
        try check(VideoPolicy.date(["timestamp": 0]) == "1970-01-01T09:00:00+09:00", "JST")
        try check(VideoPolicy.date(["timestamp": true, "upload_date": "20240229"]) == "2024-02-29", "date-only")
        try check(VideoPolicy.date(["upload_date": "20260229"]).isEmpty, "invalid date")
        let tags = VideoPolicy.tags(["title": "動画", "channel": "投稿者", "upload_date": "20240229"], marker: "boombox-tools:youtube:" + id, title: nil, artist: nil, album: "アルバム")
        try check(tags["artist"] == "投稿者" && tags["album"] == "アルバム", "tag fallback and override")
        for override in [nil, "　 指定 　曲名 　"] as [String?] {
            let trimmed = VideoPolicy.tags(["title": " 　動画　 タイトル　 "], marker: "", title: override, artist: nil, album: nil)
            try check(trimmed["title"] == (override == nil ? "動画　 タイトル" : "指定 　曲名"), "trim only the edges of the title")
        }
        func run(_ args: [String]) throws { _ = try AudioMediaTools.output(ffmpeg, ["-nostdin", "-v", "error", "-n"] + args) }
        let cover = root.appendingPathComponent("cover.png"), aac = root.appendingPathComponent("aac.m4a"), opus = root.appendingPathComponent("opus.webm"), mp3 = root.appendingPathComponent("mp3.mp3")
        try run(["-f", "lavfi", "-i", "color=red:s=64x32", "-frames:v", "1", "-threads", "1", cover.path])
        try run(["-f", "lavfi", "-i", "sine=duration=0.3", "-c:a", "aac", aac.path])
        try run(["-f", "lavfi", "-i", "sine=duration=0.3", "-c:a", "libopus", opus.path])
        try run(["-f", "lavfi", "-i", "sine=duration=0.3", "-c:a", "libmp3lame", mp3.path])
        let audio = VideoAudio(ffmpeg: ffmpeg, ffprobe: ffprobe, log: { print($0) })
        let artwork = try VideoArtwork.inspect(cover, ffmpeg: ffmpeg)
        for (source, name, best) in [(aac, "aac", false), (opus, "opus", true), (mp3, "mp3", true)] {
            let work = root.appendingPathComponent("work-" + name); try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
            let ready = try audio.prepare(source: source, thumbnail: artwork, work: work, tags: tags, best: best)
            let meta = try AudioMediaTools.output(ffprobe, ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=codec_name,width,height", "-of", "json", ready.path])
            let object = try JSONSerialization.jsonObject(with: meta) as! [String: Any], streams = object["streams"] as! [[String: Any]]
            try check(streams.count == 1 && streams[0]["codec_name"] as? String == "mjpeg" && streams[0]["width"] as? Int == 32 && streams[0]["height"] as? Int == 32, name + " audio and square JPEG")
        }
        try reject("selected codec mismatch in best mode") { _ = try audio.prepare(source: opus, thumbnail: nil, work: root, tags: tags, best: true, expectedCodec: "mp4a.40.2") }
        try reject("normal rejects Opus") { _ = try audio.prepare(source: opus, thumbnail: nil, work: root, tags: tags, best: false) }

        // Exercise audio conversion and artwork processing through the full video importer.
        let fm = FileManager.default
        func generated(_ filename: String, _ expression: String, _ codec: String, _ options: [String] = []) throws -> URL {
            let path = root.appendingPathComponent(filename)
            try run(["-f", "lavfi", "-i", expression, "-c:a", codec] + options + [path.path])
            return path
        }
        func prepare(_ source: URL, _ name: String, best: Bool = true, image: VideoArtwork? = nil, metadata: [String: String]? = nil, log: @escaping (String) -> Void = { print($0) }) throws -> URL {
            let work = root.appendingPathComponent("work-" + name)
            try fm.createDirectory(at: work, withIntermediateDirectories: false)
            let processor = VideoAudio(ffmpeg: ffmpeg, ffprobe: ffprobe, log: log)
            return try processor.prepare(source: source, thumbnail: image, work: work, tags: metadata ?? tags, best: best)
        }
        // Surround a known square with margins. Encoding the original pattern directly
        // provides a reference independent of how the importer locates its center.
        for (side, padding, best) in [(385, "385:627:0:121", false), (500, "500:500:0:0", true), (1080, "1702:1080:311:0", true)] {
            let pattern = "testsrc=size=\(side)x\(side):rate=1,format=rgb24"
            let original = root.appendingPathComponent("padded-\(side).png")
            try run(["-f", "lavfi", "-i", pattern + ",pad=" + padding + ":color=magenta", "-frames:v", "1", original.path])
            let ready = try prepare(best ? opus : aac, "cover-\(side)", best: best, image: VideoArtwork.inspect(original, ffmpeg: ffmpeg))
            let reference = try AudioMediaTools.output(ffmpeg, ["-v", "error", "-f", "lavfi", "-i", pattern,
                "-frames:v", "1", "-c:v", "mjpeg", "-q:v", "2", "-f", "image2pipe", "pipe:1"])
            let embedded = try AudioMediaTools.output(ffmpeg, ["-v", "error", "-i", ready.path, "-map", "0:v:0",
                "-frames:v", "1", "-c:v", "copy", "-f", "image2pipe", "pipe:1"])
            try check(!reference.isEmpty && reference == embedded, "native \(side)×\(side) center encoded once as JPEG")
        }
        // The expected geometry comes from the generated source, independently of
        // the detector. A one-pixel shift changes the embedded JPEG of the chart.
        func chart(_ size: String) -> String {
            "testsrc=size=\(size):rate=1,format=rgb24,drawbox=c=0x319FCF:t=5"
        }
        let illustration = "color=black:s=320x240,format=rgb24,"
            + "geq=r='if(lt(hypot(X-160,Y-120),70),230,0)':g='if(lt(hypot(X-160,Y-120),47),130,0)':b=0"
        let night = "color=0x020512:s=320x240,format=rgb24,"
            + "drawbox=x=0:y=167:w=320:h=73:c=0x030305:t=fill,"
            + "drawbox=x=218:y=14:w=3:h=3:c=white:t=fill,drawbox=x=118:y=78:w=2:h=2:c=white:t=fill,"
            + "drawbox=x=135:y=144:w=26:h=49:c=0x292840:t=fill,drawbox=x=143:y=160:w=3:h=5:c=yellow:t=fill"
        let wide = chart("320x180")
        let letterbox = wide + ",pad=320:240:0:30:black"
        // Shaded border regression. The shaded strip is part of the picture, while
        // the two neutral layers in C are both padding.
        let outer = ",pad=960:720:0:90:0x101010"
        let darkEdge = chart("960x540") + ",drawbox=x=0:y=0:w=960:h=16:c=0x001058:t=fill"
        let dimEdges = chart("960x540") + ",drawbox=x=0:y=0:w=960:h=16:c=0x121625:t=fill"
            + ",drawbox=x=0:y=524:w=960:h=16:c=0x121625:t=fill"
        let double = chart("960x420") + ",pad=960:540:0:60:black"
        // Simulate small subtitle strokes inside the lower dark strip. The
        // outer pair may be removed, but the captioned area must survive.
        let subtitle = double + ",drawbox=x=420:y=502:w=115:h=19:c=white:t=2"
        let thinStroke = double + ",drawbox=x=420:y=482:w=115:h=3:c=white:t=fill"
        let fade = "'min(24,min(Y,H-1-Y))'"
        let gradient = "nullsrc=s=320x240,format=rgb24,geq=r=\(fade):g=\(fade):b=\(fade)"
        // The dark diagonal pattern has nearly the same mean as the bars.
        // Only a small fraction of pixels are bright, spread across the edge.
        let shade = "'10+floor(mod(X+2*Y,31)/3)+43*lt(mod(X+2*Y,31),3)'"
        func dimArt(_ height: Int) -> String {
            "nullsrc=s=320x\(height),format=rgb24,geq=r=\(shade):g=\(shade):b=\(shade),format=rgb24"
                + ",drawbox=x=60:y=42:w=155:h=85:c=0x586480:t=fill"
        }
        let dim = dimArt(180) + ",pad=320:240:0:30:0x101010"
        // The darker side bars add variation even to otherwise flat rows.
        let dimFramed = dimArt(176) + ",pad=320:240:0:32:0x101010,pad=352:240:16:0:black"
        let dimCaption = dim + ",drawbox=x=123:y=214:w=74:h=2:c=white:t=fill"
        let faintCaption = dim + ",drawbox=x=150:y=222:w=20:h=2:c=0x303030:t=fill"
        let blueCaption = dim + ",drawbox=x=90:y=224:w=134:h=2:c=0x0a0a2e:t=fill"
        // A solid, centered graphic changes many pixels but only along two edges.
        let panel = "color=0x101010:s=320x240,format=rgb24,"
            + "drawbox=x=58:y=34:w=204:h=172:c=0x282828:t=fill"
        // Two localized lights at equal depths are not picture boundaries.
        let lights = "color=0x101010:s=320x240,format=rgb24,"
            + "drawbox=x=70:y=30:w=8:h=22:c=0x606060:t=fill,"
            + "drawbox=x=213:y=188:w=8:h=22:c=0x606060:t=fill"
        let cases: [(name: String, filter: String, side: Int, x: Int, y: Int)] = [
            ("issue3-A", chart("960x540") + outer, 540, 210, 90),
            ("issue3-B", darkEdge + outer, 540, 210, 90),
            ("dim-color-edges", dimEdges + outer, 540, 210, 90),
            ("issue3-C", double + outer, 420, 270, 150),
            ("issue3-caption", subtitle + outer, 540, 210, 90),
            ("issue3-thin-caption", thinStroke + outer, 540, 210, 90),
            ("issue3-dark-gradient", gradient, 240, 40, 0),
            ("issue3-dim-letterbox", dim, 180, 70, 30),
            ("issue3-dim-pillarbox", dim + ",transpose=clock", 180, 30, 70),
            ("issue3-dim-framed", dimFramed, 176, 88, 32),
            ("issue3-dim-caption", dimCaption, 240, 40, 0),
            ("issue3-faint-caption", faintCaption, 240, 40, 0),
            ("issue3-colored-caption", blueCaption, 240, 40, 0),
            ("issue3-dark-panel", panel, 240, 40, 0),
            ("issue3-isolated-lights", lights, 240, 40, 0),
            ("letterbox", letterbox, 180, 70, 30),
            ("pillarbox", chart("180x240") + ",pad=300:240:60:0:black", 180, 60, 30),
            ("all-edges", chart("252x180") + ",pad=320:240:33:30:black", 180, 69, 30),
            ("wide", wide, 180, 70, 0),
            ("standard", chart("320x240"), 240, 40, 0),
            ("square", chart("240x240"), 240, 0, 0),
            ("black-illustration", illustration, 240, 40, 0),
            ("night", night, 240, 40, 0),
            ("noisy-jpeg", letterbox + ",noise=alls=8:allf=u:all_seed=5", 180, 70, 30),
            ("one-sided", wide + ",pad=320:240:0:60:black", 240, 40, 0)
        ]
        for test in cases {
            let compression: [String]
            switch test.name {
            case "noisy-jpeg": compression = ["-q:v", "9"]
            case "issue3-dim-framed": compression = ["-q:v", "2"]
            default: compression = []
            }
            let original = root.appendingPathComponent(test.name + (compression.isEmpty ? ".png" : ".jpg"))
            try run(["-f", "lavfi", "-i", test.filter, "-frames:v", "1"] + compression + [original.path])
            let inspected = try VideoArtwork.inspect(original, ffmpeg: ffmpeg)
            // A square crop alone can hide a false positive along the longer axis.
            let expectedBorders: [Int]
            switch test.name {
            case "issue3-A", "issue3-B", "dim-color-edges", "issue3-caption", "issue3-thin-caption":
                expectedBorders = [0, 0, 90, 90]
            case "issue3-C": expectedBorders = [0, 0, 150, 150]
            case "letterbox", "noisy-jpeg", "issue3-dim-letterbox": expectedBorders = [0, 0, 30, 30]
            case "issue3-dim-pillarbox": expectedBorders = [30, 30, 0, 0]
            case "issue3-dim-framed": expectedBorders = [16, 16, 32, 32]
            case "pillarbox": expectedBorders = [60, 60, 0, 0]
            case "all-edges": expectedBorders = [33, 35, 30, 30]
            default: expectedBorders = [0, 0, 0, 0]
            }
            let borders = [inspected.left, inspected.right, inspected.top, inspected.bottom]
            try check(borders == expectedBorders,
                      "\(test.name) detected margins \(borders), expected \(expectedBorders)")
            let crop = "crop=\(test.side):\(test.side):\(test.x):\(test.y):exact=1,setsar=1"
            let reference = try AudioMediaTools.output(ffmpeg, ["-v", "error", "-i", original.path,
                "-frames:v", "1", "-vf", crop, "-c:v", "mjpeg", "-q:v", "2", "-f", "image2pipe", "pipe:1"])
            for best in [false, true] {
                let name = test.name + (best ? "-best" : "-normal")
                let ready = try prepare(best ? opus : aac, name, best: best, image: inspected)
                let embedded = try AudioMediaTools.output(ffmpeg, ["-v", "error", "-i", ready.path,
                    "-map", "0:v:0", "-frames:v", "1", "-c:v", "copy", "-f", "image2pipe", "pipe:1"])
                try check(!reference.isEmpty && embedded == reference, name + " embedded JPEG matches " + crop)
            }
        }
        let alac = try generated("original.m4a", "sine=duration=0.3", "alac")
        let fragmented = try generated("fragmented.mp4", "sine=duration=0.3", "aac", ["-movflags", "+empty_moov+frag_keyframe"])
        _ = try prepare(fragmented, "fragmented", best: false, image: artwork)
        let flac = try generated("original.flac", "aevalsrc=0.1*sin(2*PI*997*t):s=96000:d=0.3", "flac", ["-sample_fmt", "s32", "-bits_per_raw_sample", "24"])
        for (input, name, codec) in [(aac, "best-aac", "aac"), (alac, "best-alac", "alac"), (flac, "best-flac", "alac")] {
            let ready = try prepare(input, name)
            let stream = try AudioMediaTools.probe(ffprobe, ready).singleAudio()
            try check(stream.codec == codec, name + " codec")
            try AudioMediaTools.verifyExactPCM(ffmpeg, source: input, result: ready)
            if name == "best-flac" { try check(stream.bits == 24 && stream.sampleRate == 96000, "24-bit high-resolution FLAC") }
        }
        let rawAAC = try generated("original.aac", "sine=duration=0.3", "aac")
        let rawReady = try prepare(rawAAC, "raw-aac", best: false)
        try AudioMediaTools.verifyExactPCM(ffmpeg, source: rawAAC, result: rawReady)
        print("PASS raw AAC remux")
        let floatStereo = try generated("clipped.wav", "aevalsrc='0.4*sin(2*PI*997*t)|if(lt(t,0.2),0.3,-1.1)':s=48000:d=0.3", "pcm_f32le")
        var messages = [String]()
        let clipped = try prepare(floatStereo, "clipped", log: { messages.append($0) })
        let clipStream = try AudioMediaTools.probe(ffprobe, clipped).singleAudio()
        let gain = try AudioConversion.peakGain(ffmpeg: ffmpeg, source: floatStereo)
        try check(gain < 1 && messages.contains(where: { $0.contains("attenuation") }) && clipStream.channels == 2 && clipStream.sampleRate == 48000 && clipStream.bits == 24, "automatic stereo attenuation")
        try AudioVerifier.verify(ffmpeg: ffmpeg, source: floatStereo, result: clipped, gain: gain, quantized: true)
        let safe = try generated("safe.wav", "aevalsrc=-1:d=0.3", "pcm_f32le")
        messages.removeAll()
        let safeReady = try prepare(safe, "safe", log: { messages.append($0) })
        try check(!messages.contains(where: { $0.contains("attenuation") }), "safe float no attenuation")
        try AudioVerifier.verify(ffmpeg: ffmpeg, source: safe, result: safeReady, quantized: true)
        let tooDeep = try generated("too-deep.wav", "sine=duration=0.3", "pcm_s32le")
        try reject("video 32-bit integer") { _ = try prepare(tooDeep, "too-deep") }
        let nonfinite = try generated("nonfinite.wav", "aevalsrc=nan:d=0.3", "pcm_f32le")
        try reject("video nonfinite samples") { _ = try prepare(nonfinite, "nonfinite") }
        var undated = tags; undated.removeValue(forKey: "date")
        let noDate = try prepare(aac, "no-date-no-picture", best: false, metadata: undated)
        let probe = FileImporter(ffmpeg: ffmpeg, ffprobe: ffprobe, shasum: URL(fileURLWithPath: "/usr/bin/shasum"), bridge: { _, _ in throw MusicImportError("unexpected Music access") }, log: { _ in })
        let meta = try probe.metadata(noDate)
        try check(meta.tags["date"] == nil && meta.pictures.isEmpty, "no invented date or artwork")
    }
}
