import Foundation
import Darwin

struct AudioSpec {
    let codec:String, rate:Int, bits:Int, channels:Int, kbps:Int
    // Not part of the JSON/audio contract.
    var quality:String?
    var tags = [String:String]()
    var comment = ""
    var ext:String { ["aac","alac"].contains(codec) ? "m4a" : codec }
    var data:Object {
        var result:Object = ["codec":codec,"sample_rate":rate,"bit_depth":json(bits > 0 ? bits : nil),
                             "channels":channels,"bitrate_kbps":json(kbps > 0 ? kbps : nil)]
        result["quality"] = quality
        return result
    }
    func violations(_ profile:Profile) -> [String] {
        var reasons = [String]()
        if !profile.formats.contains(codec) { reasons.append("codec") }
        for (k,v) in [("max_sample_rate",rate),("max_channels",channels),("max_bit_depth",bits),("max_bitrate",kbps)] {
            if k == "max_bit_depth" && ["aac","mp3"].contains(codec) { continue }
            if let limit = profile.limit(k,for:codec), v <= 0 || v > limit { reasons.append(k) }
        }
        return reasons
    }
}

func inspect(_ file:URL) throws -> AudioSpec {
    let probe = try executable("ffprobe")
    let data = try AudioMediaTools.output(probe,["-v","error","-show_streams","-show_format","-of","json",file.path])
    let raw = try jsonObject(data)
    guard let streams = raw["streams"] as? [Object],let format = raw["format"] as? Object,
          !streams.contains(where:{ $0["codec_type"] as? String == "video" && ($0["disposition"] as? Object)?["attached_pic"] as? Int != 1 }),
          streams.filter({ $0["codec_type"] as? String == "audio" }).count == 1,
          let audio = streams.first(where:{ $0["codec_type"] as? String == "audio" }),
          let codec = audio["codec_name"] as? String, let rate = Int(audio["sample_rate"] as? String ?? ""), rate > 0,
          let channels = positiveInt(audio["channels"]),!["enca","drms"].contains(audio["codec_tag_string"] as? String ?? "") else {
        throw Failure(message:"Cannot determine audio parameters.",code:"audio.invalid")
    }
    let depth = Int(audio["bits_per_raw_sample"] as? String ?? "") ?? audio["bits_per_sample"] as? Int ?? 0
    let bits = Int(audio["bit_rate"] as? String ?? format["bit_rate"] as? String ?? "") ?? 0
    let tags = format["tags"] as? [String:String] ?? [:]
    let comments = tags.filter { $0.key.lowercased() == "comment" }
    guard comments.count <= 1 else { throw Failure(message:"Ambiguous audio comments.",code:"output.tags") }
    return AudioSpec(codec:codec,rate:rate,bits:depth,channels:channels,kbps:bits/1000 + (bits%1000 > 0 ? 1 : 0),
                     tags:tags,comment:comments.first?.value ?? "")
}

// The current Music selection owns the metadata of both exports and takes.
struct AlbumTags {
    let fields:[String:String]
    init?(_ row:Occurrence) {
        guard row.collection.kind == .album else { return nil }
        let t = row.track
        // Missing optional tags must override -map_metadata too. An empty
        // -metadata value removes the field without changing the audio.
        let artist = t.mediaItem == nil ? row.collection.albumArtist : t.mediaItem?.artist?.name
        fields = ["title":t.title, "album":row.collection.name,
                  "artist":artist ?? "", "album_artist":(t.mediaItem == nil ? row.collection.albumArtist : t.mediaItem?.album.albumArtist) ?? "",
                  "track":t.originalTrack > 0 ? String(t.originalTrack) : "",
                  "disc":t.originalDisc > 0 ? String(t.originalDisc) : ""]
    }
    func matches(_ spec:AudioSpec) -> Bool {
        fields.allSatisfy { key,value in
            let matches = spec.tags.filter { $0.key.lowercased() == key }
            return value.isEmpty ? matches.isEmpty : matches.count == 1 && matches.first?.value == value
        }
    }
}

struct Conversion {
    let source:AudioSpec, target:AudioSpec, reasons:[String]
    var copy:Bool { reasons.isEmpty }
    func verifyTags(_ actual:AudioSpec,_ row:Occurrence) throws {
        guard actual.comment.utf8.elementsEqual(source.comment.utf8),
              row.collection.kind != .playlist || actual.tags.first(where:{ $0.key.lowercased() == "title" })?.value == row.track.title,
              AlbumTags(row)?.matches(actual) != false else {
            throw Failure(message:"Output tags do not match the selection or source comment.",code:"output.tags")
        }
    }
    init(_ original:AudioSpec,_ profile:Profile) throws {
        source = original
        reasons = original.violations(profile)
        if reasons.isEmpty { target = original; return }
        let codec = profile.preferred, lossless = ["alac","flac"].contains(codec)
        func maxValue(_ k:String,_ fallback:Int) -> Int { profile.limit(k,for:codec) ?? fallback }
        let cap = maxValue("max_bitrate",0)
        let unavailable = Failure(message:"No verified encoder route within profile limits.",code:"conversion.unsupported")
        var rate = min(original.rate,maxValue("max_sample_rate",original.rate))
        if !lossless {
            let available = [8000,11025,12000,16000,22050,24000,32000,44100,48000,64000,88200,96000]
            guard let r = available.last(where:{ $0 <= rate && (codec != "mp3" || $0 <= 48000) }) else { throw unavailable }
            rate = r
        }
        let channels = min(original.channels,maxValue("max_channels",original.channels),lossless ? 8 : 2)
        guard channels == original.channels || channels <= 2 else { throw unavailable }
        var bitrate = 0
        if lossless {
            guard cap == 0 else { throw unavailable }
        } else {
            let desired = min(profile.raw["bitrate"] as? Int ?? 256,cap > 0 ? cap : 320)
            if codec == "mp3" {
                let rates = rate >= 32000 ? [32,40,48,56,64,80,96,112,128,160,192,224,256,320] : [8,16,24,32,40,48,56,64,80,96,112,128,144,160]
                guard let n = rates.last(where:{ $0 <= desired }) else { throw unavailable }
                if let fixed = profile.raw["bitrate"] as? Int, n != fixed { throw unavailable }
                bitrate = profile.raw["quality"] == nil ? n : 0
            } else {
                guard desired >= 32 else { throw unavailable }
                bitrate = cap > 0 ? min(desired,cap * 9/10) : desired
            }
        }
        let depth = original.bits > 0 && original.bits <= 16 || maxValue("max_bit_depth",24) <= 16 ? 16 : 24
        target = AudioSpec(codec:codec,rate:rate,bits:lossless ? depth : 0,channels:channels,kbps:bitrate,quality:profile.raw["quality"] as? String)
    }
    func render(input:URL,to output:URL, row:Occurrence, profile:Profile, artist:String,
                playlistOrdinal:Int,total:Int, recorded:Bool) throws -> AudioSpec {
        let t = row.track
        let trim = t.needsTrim && !recorded
        let ffmpeg = try executable("ffmpeg")
        let preserve = trim && copy && ["m4a","alac","mp4"].contains(input.pathExtension.lowercased()) && row.collection.kind == .playlist
        let original = preserve ? try Compilation(album:row.collection.name,artist:artist,count:total).checkLayout(input,preserveItems:true) : nil
        let album = AlbumTags(row)
        if copy && !trim && album?.matches(source) != false && input.pathExtension.lowercased() == target.ext {
            try fm.copyItem(at:input,to:output)
        } else {
            var args = ["-nostdin","-n","-v","error","-xerror"]
            if trim { args += ["-ss",String(row.bounds.start)] }
            args += ["-i",input.path]
            if trim { args += ["-t",String(row.bounds.duration)] }
            args += ["-map","0:a:0","-map","0:v?","-map_metadata","0","-c:v","copy"]
            if let album {
                for (key,value) in album.fields.sorted(by:{ $0.key < $1.key }) {
                    args += ["-metadata",key+"="+value]
                }
            }
            if copy { args += ["-c:a","copy"] }
            else {
                args += ["-ar",String(target.rate),"-ac",String(target.channels)]
                switch target.codec {
                case "mp3":
                    args += ["-c:a","libmp3lame","-id3v2_version","3"]
                    args += target.quality == "V0" ? ["-q:a","0"] : ["-b:a","\(target.kbps)k"]
                case "aac": args += ["-c:a","aac","-b:a","\(target.kbps)k"]
                default:
                    let fmt = target.bits == 16 ? "s16" : "s32"
                    args += ["-c:a",target.codec,"-sample_fmt",target.codec == "flac" ? fmt : fmt+"p","-bits_per_raw_sample",String(target.bits)]
                }
            }
            _ = try ImportProcesses.output(ffmpeg,args + [output.path],timeout:3600)
        }
        if let art = Cover.library(t.mediaItem,id:t.id) {
            _ = try Cover.update(output,ext:target.ext,id:t.id,load:{art},log:report)
        }
        if row.collection.kind == .playlist {
            let tags = Compilation(album:row.collection.name,artist:artist,count:total,
                                   currentTitle:t.title,currentArtist:t.mediaItem?.artist?.name)
            _ = try tags.apply(output,ext:target.ext,ordinal:playlistOrdinal,originalItems:original)
            try tags.verifyCompleted(output,ordinal:playlistOrdinal)
        }
        var actual = try inspect(output)
        try verifyTags(actual,row)
        actual.quality = target.quality
        guard copy || target.codec != "mp3" || target.quality != nil || actual.kbps == target.kbps,
              actual.codec == target.codec, actual.rate == target.rate, actual.channels == target.channels,
              actual.violations(profile).isEmpty, target.bits == 0 || target.bits == actual.bits || copy else {
            throw Failure(message:"Output exceeds device limits.",code:"conversion.verify")
        }
        if copy && !trim { try AudioMediaTools.verifyExactPCM(ffmpeg,source:input,result:output) }
        else { _ = try AudioMediaTools.pcmHash(ffmpeg,output) }
        return actual
    }
}
