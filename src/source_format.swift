import AudioToolbox
import AVFoundation
import Foundation
import os

enum PCMSampleFormat: String {
    case integer, float
    var label: String { self == .integer ? "Integer PCM" : "Floating-point PCM" }
}

struct SourceFormat {
    var rate: Double?
    var depth: Int?
    var format: PCMSampleFormat?
    // A mismatch between descriptions must survive fallback to a single library value.
    private(set) var rateIsUncertain = false
    private var depthIsUncertain = false
    private var formatIsUncertain = false

    init() {}

    mutating func retainAgreement(with other: Self) {
        if rate != other.rate { rate = nil; rateIsUncertain = true }
        if depth != other.depth { depth = nil; depthIsUncertain = true }
        if format != other.format { format = nil; formatIsUncertain = true }
    }

    var canSupplement: Bool {
        (rate == nil && !rateIsUncertain) || (depth == nil && !depthIsUncertain) || (format == nil && !formatIsUncertain)
    }
    mutating func supplement(from other: Self) {
        // Contradictory known fields cannot identify the same encoded rendition.
        if let rate, let candidate = other.rate, rate != candidate { return }
        if let depth, let candidate = other.depth, depth != candidate { return }
        if let format, let candidate = other.format, format != candidate { return }
        if rate == nil && !rateIsUncertain { rate = other.rate; rateIsUncertain = other.rateIsUncertain }
        if depth == nil && !depthIsUncertain { depth = other.depth; depthIsUncertain = other.depthIsUncertain }
        if format == nil && !formatIsUncertain { format = other.format; formatIsUncertain = other.formatIsUncertain }
    }

    // The encoded file/track description, never a converter's client or device ASBD.
    init(_ stream: AudioStreamBasicDescription) {
        if stream.mSampleRate.isFinite && stream.mSampleRate > 0 { rate = stream.mSampleRate }
        switch stream.mFormatID {
        case kAudioFormatLinearPCM:
            if stream.mBitsPerChannel > 0 { depth = Int(stream.mBitsPerChannel) }
            format = stream.mFormatFlags & kAudioFormatFlagIsFloat == 0 ? .integer : .float
        case kAudioFormatAppleLossless, kAudioFormatFLAC:
            format = .integer
            switch stream.mFormatFlags {
            case kAppleLosslessFormatFlag_16BitSourceData: depth = 16
            case kAppleLosslessFormatFlag_20BitSourceData: depth = 20
            case kAppleLosslessFormatFlag_24BitSourceData: depth = 24
            case kAppleLosslessFormatFlag_32BitSourceData: depth = 32
            default: break
            }
        default: break
        }
    }

    var textColumns: [String] {
        let number = FloatingPointFormatStyle<Double>.number.locale(Locale(identifier: "en_US_POSIX"))
            .grouping(.never).precision(.fractionLength(0...6))
        return [rate.map { ($0 / 1000).formatted(number) + " kHz" } ?? "unknown",
                depth.map { "\($0) bit" } ?? "unknown", format?.label ?? "unknown"]
    }
}

private func fileSourceFormat(_ url: URL) -> SourceFormat {
    var id: AudioFileID?
    guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &id) == noErr, let id else { return SourceFormat() }
    defer { AudioFileClose(id) }
    var stream = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout.size(ofValue: stream))
    guard AudioFileGetProperty(id, kAudioFilePropertyDataFormat, &size, &stream) == noErr else { return SourceFormat() }
    var info = SourceFormat(stream)
    // FLAC also supports depths outside Core Audio's four lossless flags.
    if stream.mFormatID == kAudioFormatFLAC, info.depth == nil, let file = try? FileHandle(forReadingFrom: url) {
        defer { try? file.close() }
        if let header = try? file.read(upToCount: 26), header.count == 26,
           header.starts(with: "fLaC".utf8), header[4] & 0x7f == 0, header[5...7].elementsEqual([0, 0, 34]) {
            info.depth = Int((header[20] & 1) << 4 | header[21] >> 4) + 1
        }
    }
    return info
}

// Package variants may describe different encodings. Only expose fields common to all descriptions.
private func packageSourceFormat(_ url: URL) throws -> SourceFormat {
    let asset = AVURLAsset(url: url, options: [
        AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidLocalReferenceToRemote.rawValue
    ])
    let result = OSAllocatedUnfairLock(initialState: SourceFormat())
    let finished = DispatchSemaphore(value: 0)
    let task = Task.detached {
        defer { finished.signal() }
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        var common: SourceFormat?
        for track in tracks {
            let descriptions = try await track.load(.formatDescriptions)
            guard !descriptions.isEmpty else { return }
            for description in descriptions {
                guard let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description) else { return }
                let info = SourceFormat(asbd.pointee)
                if var shared = common {
                    shared.retainAgreement(with: info)
                    common = shared
                } else { common = info }
            }
        }
        if let common { result.withLock { $0 = common } }
    }
    defer { task.cancel(); asset.cancelLoading() }
    let deadline = DispatchTime.now() + .seconds(3)
    while finished.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
        try cancellation.check()
        if DispatchTime.now() >= deadline { return SourceFormat() }
    }
    return result.withLock { $0 }
}

struct SourceFormatLookup {
    private var files: [URL: SourceFormat] = [:]

    mutating func read(_ track: Track) throws -> SourceFormat {
        try cancellation.check()
        var info = SourceFormat()
        if let location = track.location, location.isFileURL {
            let url = location.resolvingSymlinksInPath().standardizedFileURL
            if let cached = files[url] { info = cached }
            else {
                let type = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                if type?.isRegularFile == true { info = fileSourceFormat(url) }
                else if type?.isDirectory == true && url.pathExtension.lowercased() == "movpkg" {
                    info = try persistedPackageFormat(url) ?? SourceFormat()
                    if info.canSupplement { info.supplement(from: try packageSourceFormat(url)) }
                }
                files[url] = info
            }
        }
        if info.rate == nil, !info.rateIsUncertain, track.librarySampleRate > 0 { info.rate = Double(track.librarySampleRate) }
        return info
    }
}
