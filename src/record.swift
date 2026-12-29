import Foundation
import CryptoKit
import AppKit
import AVFoundation
import CoreAudio
import AudioToolbox
import iTunesLibrary
import Darwin

#if !BOOMBOX_UNIFIED
struct Failure: LocalizedError {
    let message: String
    var exitCode: Int32 = 1
    var eventCode = "record.failed"
    var systemCode: Int32?
    var musicCode: Int32? = nil
    var errorDescription: String? { message }
}
let fm = FileManager.default
func report(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
#endif
func now() -> Double { ProcessInfo.processInfo.systemUptime }
// 共通ログ処理は生成時に追加します。

func wait(_ seconds: Double) throws {
    let deadline = now() + seconds
    while now() < deadline { try cancellation.check(); Thread.sleep(forTimeInterval: max(0, min(0.1, deadline - now()))) }
}
func logHandle(_ url: URL) throws -> FileHandle {
    // FileManager.createFileのBoolでは失敗理由が消えるため、OSのerrnoを保持する。
    var descriptor: Int32
    repeat {
        descriptor = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { errno = EINVAL; return -1 }
            return Darwin.open(path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        }
    } while descriptor < 0 && errno == EINTR
    guard descriptor >= 0 else {
        let code = errno
        throw Failure(message: "Cannot open log \(url.path) [errno=\(code): \(String(cString: strerror(code)))]",systemCode:code)
    }
    return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
}
func checkRecordingDirectories(_ output: URL) throws {
    for url in [output, output.appendingPathComponent("raw"), output.appendingPathComponent("logs")] {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { errno = EINVAL; return -1 }
            return fstatat(AT_FDCWD, path, &info, AT_SYMLINK_NOFOLLOW)
        }
        if result != 0 {
            let code = errno
            throw Failure(message: "Cannot access recording destination \(url.path) [errno=\(code): \(String(cString: strerror(code)))]",systemCode:code)
        }
        guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
            throw Failure(message: "Recording destination is not a folder. \(url.path)")
        }
    }
}
func shutDown(_ process: Process, input: Pipe? = nil) {
    if process.isRunning {
        if let input { try? input.fileHandleForWriting.write(contentsOf: Data("q\n".utf8)) }
        let deadline = now() + 3
        while process.isRunning && now() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { process.terminate() }
        let finalDeadline = now() + 2
        while process.isRunning && now() < finalDeadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        process.waitUntilExit()
    }
    try? input?.fileHandleForWriting.close()
}

final class Capture {
    let process = Process()
    let input = Pipe()
    let log: URL
    let progress: URL
    private let stderr: FileHandle
    init(ffmpeg: String, inputArguments: [String], raw: URL, log: URL,
         progress: URL, sampleRate: Int, safetySeconds: Double) throws {
        self.log = log; self.progress = progress; stderr = try logHandle(log)
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = ["-hide_banner", "-loglevel", "info", "-n"] + inputArguments +
            ["-map", "0:a:0", "-vn", "-ac", "2", "-ar", "\(sampleRate)",
             "-c:a", "pcm_s24le", "-t", "\(safetySeconds)", "-rf64", "auto",
             "-progress", progress.path, "-stats_period", "0.1", "-nostats", raw.path]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderr
        try process.run()
    }
    func seconds() -> Double {
        guard let text = try? String(contentsOf: progress, encoding: .utf8) else { return 0 }
        return text.split(separator: "\n").compactMap { line -> Double? in
            let pair = line.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, pair[0] == "out_time_us", let value = Double(pair[1]) else { return nil }
            return value / 1_000_000
        }.last ?? 0
    }
    func ready() throws {
        let deadline = now() + 25
        while now() < deadline {
            try cancellation.check()
            guard process.isRunning else {
                throw Failure(message: "Synthetic capture failed: \(log.path)")
            }
            if seconds() >= 0.2 { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw Failure(message: "No synthetic audio data: \(log.path)")
    }
    @discardableResult func stop() -> Int32 {
        shutDown(process, input: input)
        try? stderr.close()
        return process.terminationStatus
    }
    deinit { if process.isRunning { _ = stop() } }
}
// CoreAudioの入力をAVAudioEngineで受け、実際のPCM形式でCAFに保存する。
// FFmpegのAVFoundation入力によるパケットの取りこぼし・形式解釈に依存しない。
final class PCMRecording {
    private var file: AVAudioFile?
    let format: AVAudioFormat
    private(set) var frames: AVAudioFramePosition = 0
    private var expectedTime: AVAudioFramePosition?
    private var untimedFrames: Int64 = 0
    private var lastTime: Int64?
    private var discontinuity: String?
    var timing: String {
        "frames=\(frames) untimed_frames=\(untimedFrames) last_time=\(lastTime.map(String.init) ?? "-") " +
            (discontinuity ?? "gap=none_detected")
    }
    init(url: URL, format: AVAudioFormat) throws {
        self.format = format
        var settings = format.settings
        // ファイルは左右交互、メモリ上のバッファは入力の配置を維持する。
        settings[AVLinearPCMIsNonInterleaved] = false
        do {
            file = try AVAudioFile(forWriting: url, settings: settings,
                                   commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        } catch { throw Failure(message: "Create PCM file \(error.localizedDescription)") }
    }
    func append(_ buffer: AVAudioPCMBuffer, sampleTime: AVAudioFramePosition?) throws {
        guard buffer.format == format else { throw Failure(message: "Input format changed during recording.") }
        guard let file else { throw Failure(message: "Recording file closed.") }
        let count = Int64(buffer.frameLength)
        if let sampleTime, let expectedTime {
            let (delta, overflow) = sampleTime.subtractingReportingOverflow(expectedTime)
            if overflow || !(-2...2).contains(delta) {
                let difference = overflow ? "overflow" : String(delta)
                discontinuity = "gap=\(difference) expected=\(expectedTime) actual=\(sampleTime) block_frames=\(count)"
                throw Failure(message: "Discontinuous audio (\(difference) samples). Recording stopped.",eventCode:"capture.gap")
            }
        }
        // A missing timestamp does not mean a missing buffer. Keep the last
        // anchor and account for every written frame until the next timestamp.
        var next: Int64?
        if let start = sampleTime ?? expectedTime {
            let (end, overflow) = start.addingReportingOverflow(count)
            guard !overflow else { throw Failure(message: "Invalid audio timestamp. Recording stopped.") }
            next = end
        }
        do { try file.write(from: buffer) }
        catch { throw Failure(message: "Write PCM \(error.localizedDescription)") }
        if let sampleTime { lastTime = sampleTime } else { untimedFrames += count }
        expectedTime = next
        frames += count
    }
    func close() { file = nil }
}
struct CaptureWarmup {
    let sampleRate: Double
    private(set) var totalFrames: Int64 = 0
    private(set) var quietFrames: Int64 = 0
    mutating func observe(frames: Int, peak: Float) {
        totalFrames += Int64(frames)
        // -75 dBFS以下が連続した区間を待つ。対象曲の再生前だけに適用。
        quietFrames = peak <= 0.000177828 ? quietFrames + Int64(frames) : 0
    }
    var ready: Bool { Double(totalFrames) >= sampleRate * 2 && Double(quietFrames) >= sampleRate * 0.5 }
}
func pcmPeak(_ buffer: AVAudioPCMBuffer) throws -> Float {
    guard buffer.format.commonFormat == .pcmFormatFloat32 else {
        throw Failure(message: "Expected Float32 during warmup.")
    }
    var peak: Float = 0
    for audio in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
        guard let data = audio.mData else { continue }
        let samples = data.assumingMemoryBound(to: Float.self)
        let count = Int(buffer.frameLength) * Int(audio.mNumberChannels)
        for index in 0..<count {
            guard samples[index].isFinite else { throw Failure(message: "Invalid audio input samples.") }
            peak = max(peak, abs(samples[index]))
        }
    }
    return peak
}
protocol RecordingCapture: AnyObject {
    func ready() throws
    func check() throws
    @discardableResult func stop() -> Int32
}

func tapPCMBuffer(_ input: UnsafePointer<AudioBufferList>, format: AVAudioFormat) throws -> AVAudioPCMBuffer? {
    let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    guard !list.isEmpty else { return nil }
    let expectedBuffers = format.isInterleaved ? 1 : Int(format.channelCount)
    let channelsPerBuffer = format.isInterleaved ? format.channelCount : 1
    let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
    guard list.count == expectedBuffers, bytesPerFrame > 0 else {
        throw Failure(message: "Unexpected direct capture channel layout.")
    }
    var frames: Int?
    for buffer in list {
        guard buffer.mData != nil, buffer.mDataByteSize > 0 else { return nil }
        guard buffer.mNumberChannels == channelsPerBuffer,
              Int(buffer.mDataByteSize) % bytesPerFrame == 0 else {
            throw Failure(message: "Invalid direct sample layout.")
        }
        let count = Int(buffer.mDataByteSize) / bytesPerFrame
        guard frames == nil || frames == count else { throw Failure(message: "Left and right channel lengths differ.") }
        frames = count
    }
    guard let result = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else {
        throw Failure(message: "Cannot create PCM buffer for direct capture.")
    }
    return result
}

// The callback's memory expires when it returns; retain an independent copy.
func copyTapPCM(_ source: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
    guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
        throw Failure(message: "Cannot allocate capture buffer.")
    }
    copy.frameLength = source.frameLength
    let src = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
    let dst = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
    for index in 0..<src.count {
        guard let input = src[index].mData, let output = dst[index].mData,
              dst[index].mDataByteSize >= src[index].mDataByteSize else {
            throw Failure(message: "Cannot copy capture buffer.")
        }
        memcpy(output, input, Int(src[index].mDataByteSize))
    }
    return copy
}

final class DirectCapture: RecordingCapture {
    private var tap: AudioObjectID = 0
    private var aggregate: AudioObjectID = 0
    private var io: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "music.direct.capture")
    private let lock = NSLock()
    private let writingQueue = DispatchQueue(label: "music.direct.writer", qos: .userInitiated)
    private var pendingFrames = 0
    private var maximumPendingFrames = 0
    private var writer: PCMRecording?
    private var format: AVAudioFormat?
    private var warmup = CaptureWarmup(sampleRate: 48000)
    private var armed = false
    private var stopped = false
    private var failure: Failure?
    private var phase = "setup"
    private var failurePhase: String?
    private var emptyCallbacks = 0
    private let began = now()
    private var lastBufferAt = now()
    private let log: URL

    static func description(processes: [AudioObjectID], useBundleID: Bool) throws -> CATapDescription {
        let result = CATapDescription(stereoMixdownOfProcesses: processes)
        result.name = "Boombox Tools Record"
        result.isPrivate = true
        result.isExclusive = false
        result.muteBehavior = .unmuted
        if useBundleID {
            result.bundleIDs = ["com.apple.Music"]
        } else if processes.isEmpty {
            throw Failure(message: "No Music audio process. Play and stop a track in Music, then retry.")
        }
        return result
    }
    init(raw: URL, log: URL) throws {
        self.log = log
        do {
            let description = try Self.description(processes: [], useBundleID: true)
            try checked(AudioHardwareCreateProcessTap(description, &tap), "Create Music audio tap")
            var asbd = AudioStreamBasicDescription()
            var property = address(kAudioTapPropertyFormat)
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try checked(AudioObjectGetPropertyData(tap, &property, 0, nil, &size, &asbd), "Get audio format")
            guard let format = AVAudioFormat(streamDescription: &asbd), format.sampleRate > 0,
                  format.channelCount == 2, format.commonFormat == .pcmFormatFloat32 else {
                throw Failure(message: "Cannot obtain stereo PCM for direct capture.")
            }
            self.format = format
            warmup = CaptureWarmup(sampleRate: format.sampleRate)
            writer = try PCMRecording(url: raw, format: format)
            try "Method Core Audio Process Tap\nTarget com.apple.Music\nFormat \(format)\n"
                .write(to: log, atomically: true, encoding: .utf8)
            // 入力はMusicのタップだけ。物理マイクやシステム全体のタップを含めない。
            let configuration: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Music Recording Private Tap",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                                  kAudioSubTapDriftCompensationKey: true]]
            ]
            try checked(AudioHardwareCreateAggregateDevice(configuration as CFDictionary, &aggregate), "Create recording device")
            try checked(AudioDeviceCreateIOProcIDWithBlock(&io, aggregate, queue) { [weak self] _, input, time, _, _ in
                self?.consume(input, time: time.pointee)
            }, "Prepare audio input")
            try checked(AudioDeviceStart(aggregate, io), "Start audio input")
            mark("warmup")
        } catch {
            note(error)
            _ = stop()
            throw error
        }
    }
    func mark(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        phase = name
    }
    func note(_ error: Error) {
        lock.lock(); defer { lock.unlock() }
        remember(error, during: phase)
    }
    // Called under the callback lock. Retain the first failure and the phase
    // of the buffer, even if the writer reports it only as the queue drains.
    private func remember(_ error: Error, during stage: String) {
        if failure == nil {
            failure = (error as? Failure) ?? Failure(message: error.localizedDescription)
            failurePhase = stage
        }
    }
    private func checked(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else {
            throw Failure(message: "\(operation) failed (\(status)). Check system audio recording permission in Privacy & Security.")
        }
    }
    private func consume(_ input: UnsafePointer<AudioBufferList>, time: AudioTimeStamp) {
        lock.lock(); defer { lock.unlock() }
        guard !stopped, failure == nil, let format else { return }
        do {
            guard let buffer = try tapPCMBuffer(input, format: format), buffer.frameLength > 0 else {
                if armed { emptyCallbacks += 1 }
                return
            }
            if armed {
                let stage = phase
                let position: Int64?
                if time.mFlags.contains(.sampleTimeValid) {
                    guard let valid = Int64(exactly: time.mSampleTime.rounded(.towardZero)) else {
                        throw Failure(message: "Invalid audio timestamp. Recording stopped.")
                    }
                    position = valid
                } else { position = nil }
                guard pendingFrames + Int(buffer.frameLength) <= Int(format.sampleRate * 5) else {
                    throw Failure(message: "Disk writes more than 5 seconds behind. Recording stopped.")
                }
                let copy = try copyTapPCM(buffer)
                let count = Int(copy.frameLength)
                pendingFrames += count
                maximumPendingFrames = max(maximumPendingFrames, pendingFrames)
                writingQueue.async { [self] in
                    lock.lock()
                    let shouldWrite = failure == nil
                    lock.unlock()
                    // No callback lock is held during disk I/O.
                    if shouldWrite {
                        do { try writer?.append(copy, sampleTime: position) }
                        catch {
                            lock.lock(); remember(error, during: stage); lock.unlock()
                        }
                    }
                    lock.lock(); pendingFrames -= count; lock.unlock()
                }
            } else {
                warmup.observe(frames: Int(buffer.frameLength), peak: try pcmPeak(buffer))
            }
            lastBufferAt = now()
        } catch { remember(error, during: phase) }
    }
    func check() throws {
        lock.lock(); defer { lock.unlock() }
        if let failure { throw failure }
        guard !stopped else { throw Failure(message: "Direct capture stopped.") }
        if armed && now() - lastBufferAt > 15 {
            throw Failure(message: "No audio from Music for 15 seconds. Check system audio permission and playback in Music.")
        }
    }
    func ready() throws {
        let began = now(), deadline = began + 25
        while now() < deadline {
            try cancellation.check(); try check()
            lock.lock()
            // 停止中のプロセスタップは無音バッファ自体を送らない場合もある。
            let ready = now() - began >= 2 && (warmup.totalFrames == 0 || warmup.ready)
            if ready { armed = true; lastBufferAt = now(); phase = "start" }
            lock.unlock()
            if ready { return }
            try wait(0.05)
        }
        throw Failure(message: "Audio still active before Music playback.")
    }
    @discardableResult func stop() -> Int32 {
        // コールバックが止まるまでlockは保持しない。
        if aggregate != 0, let io {
            _ = AudioDeviceStop(aggregate, io)
            _ = AudioDeviceDestroyIOProcID(aggregate, io)
            self.io = nil
        }
        if aggregate != 0 { _ = AudioHardwareDestroyAggregateDevice(aggregate); aggregate = 0 }
        if tap != 0 { _ = AudioHardwareDestroyProcessTap(tap); tap = 0 }
        writingQueue.sync {} // Drain retained buffers before closing the file.
        lock.lock(); defer { lock.unlock() }
        if !stopped {
            stopped = true
            let frames = writer?.frames ?? 0
            writer?.close()
            let stats = "DIRECT stage=\(failurePhase ?? phase) elapsed_s=\(now() - began) rate_hz=\(format?.sampleRate ?? 0) channels=\(format?.channelCount ?? 0) warmup_frames=\(warmup.totalFrames) empty_callbacks=\(emptyCallbacks) \(writer?.timing ?? "frames=unknown") cause=\(failure?.eventCode ?? "none")"
            let text = stats + "\n" + "Maximum frames queued \(maximumPendingFrames)\nSaved frames \(frames)\nResult \(failure?.message ?? "OK")\n"
            if let handle = try? FileHandle(forWritingTo: log) {
                _ = try? handle.seekToEnd(); try? handle.write(contentsOf: Data(text.utf8)); try? handle.close()
            }
        }
        return failure == nil ? 0 : 1
    }
    func finish() throws {
        _ = stop()
        lock.lock(); defer { lock.unlock() }
        if let failure { throw failure }
    }
    // Exercise the real callback copy, serial writer and drain without an audio device.
    private init(synthetic format: AVAudioFormat, raw: URL, log: URL) throws {
        self.log = log
        self.format = format
        writer = try PCMRecording(url: raw, format: format)
        armed = true
        phase = "playback"
    }

    static func testTimeline(in directory: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        for c in 0..<2 { memset(buffer.floatChannelData![c], 0, 4096 * 4) }
        for (index, test) in [(false,0), (true,0), (true,2), (true,3), (true,-3),
                              (true,3439), (false,3439)].enumerated() {
            let (untimed, delta) = test
            let raw = directory.appendingPathComponent("timeline-\(index).caf")
            let log = raw.appendingPathExtension("log")
            try Data().write(to: log, options: .withoutOverwriting)
            let capture = try DirectCapture(synthetic: format, raw: raw, log: log)
            func send(_ frames: UInt32, _ time: Int?) {
                buffer.frameLength = frames
                var stamp = AudioTimeStamp()
                if let time { stamp.mFlags = .sampleTimeValid; stamp.mSampleTime = Double(time) }
                capture.consume(buffer.audioBufferList, time: stamp)
            }
            send(512, 100)
            send(1024, untimed ? nil : 612)
            send(2415, untimed ? nil : 1636)
            send(512, 4051 + delta)
            capture.mark("drain")
            var gap = false
            do { try capture.finish() } catch let error as Failure where error.eventCode == "capture.gap" { gap = true }
            let text = try String(contentsOf: log, encoding: .utf8)
            let frames = try AVAudioFile(forReading: raw).length
            guard gap == (abs(delta) > 2), frames == (gap ? 3951 : 4463),
                  text.contains("rate_hz=48000.0 channels=2"),
                  text.contains("untimed_frames=\(untimed ? 3439 : 0) "),
                  text.contains(gap ? "gap=\(delta) expected=4051 actual=\(4051 + delta)" : "gap=none_detected"),
                  text.contains(gap ? "stage=playback" : "stage=drain"),
                  text.contains(gap ? "cause=capture.gap" : "cause=none") else {
                throw Failure(message: "Direct capture timeline \(index): \(text)")
            }
            print("TEST direct timeline \(index) \(text.split(separator:"\n")[0])")
        }
    }
    deinit { _ = stop() }
}


func runFFmpeg(_ ffmpeg: String, _ arguments: [String], log: URL,
               timeout: Double = 300) throws {
    let process = Process(), handle = try logHandle(log)
    defer { try? handle.close() }
    process.executableURL = URL(fileURLWithPath: ffmpeg)
    process.arguments = ["-hide_banner", "-nostdin"] + arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = handle
    try process.run()
    defer { if process.isRunning { shutDown(process) } }
    let deadline = now() + timeout
    while process.isRunning {
        try cancellation.check()
        if now() > deadline { throw Failure(message: "Audio processing timed out. \(log.path)") }
        Thread.sleep(forTimeInterval: 0.1)
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failure(message: "Audio processing failed. \(log.path)") }
}
func encode(_ ffmpeg: String, raw: URL, destination: URL, title: String,
            artist: String, album: String, number: Int, discNumber: Int? = nil, originalTrack: Int? = nil,
            artwork: Data? = nil, log: URL, checkLog: URL, timeout: TimeInterval = 300) throws {
    let check = try logHandle(checkLog)
    defer { try? check.close() }
    func note(_ line: String) throws { try check.write(contentsOf: Data((line + "\n").utf8)) }
    let tool = URL(fileURLWithPath: ffmpeg)
    var stage = "Input PCM check"
    do {
        try cancellation.check()
        var peak = 0.0
        let gain = try AudioConversion.peakGain(ffmpeg: tool, source: raw, timeout: timeout) { peak = $0 }
        try note("peak=\(peak) peak_dBFS=\(20 * log10(peak)) gain=\(gain) attenuation_dB=\(-20 * log10(gain))")
        guard peak > 0 else {
            throw Failure(message: "Silent recording. Check recording access, Music playback and input settings. Protected audio may be unavailable for direct capture.",eventCode:"capture.silent")
        }
        if gain < 1 {
            report(String(format: "INFO %03d Reducing all channels by %.6f dB to prevent clipping.", number, -20 * log10(gain)))
        }
        stage = "24-bit ALAC encoding"
        try cancellation.check()
        try writeALAC(ffmpeg, raw: raw, destination: destination, title: title, artist: artist,
                      album: album, track: originalTrack ?? number, discNumber: discNumber,
                      gain: gain, log: log, timeout: timeout)
        if let artwork {
            try Cover.update(destination, ext:"m4a", id:String(number), load:{ artwork }, log:report, warning:{ Events.active?.coverWarning($0) })
        }
        stage = "ALAC verification"
        try cancellation.check()
        let input = try AVAudioFile(forReading: raw)
        let output = try AVAudioFile(forReading: destination)
        let format = output.fileFormat.streamDescription.pointee
        guard format.mFormatID == kAudioFormatAppleLossless,
              format.mFormatFlags == kAppleLosslessFormatFlag_24BitSourceData,
              format.mSampleRate == input.fileFormat.sampleRate,
              format.mChannelsPerFrame == input.fileFormat.channelCount,
              input.length > 0, input.length == output.length else {
            throw Failure(message: "Cannot verify recording format or frame count.")
        }
        try AudioVerifier.verify(ffmpeg: tool, source: raw, result: destination, gain: gain,
                                 quantized: true, timeout: timeout, requireSignal: true)
        try cancellation.check()
        try note("ALAC 24bit rate=\(format.mSampleRate) channels=\(format.mChannelsPerFrame) frames=\(output.length) PCM verified within 1 LSB per sample")
        try check.synchronize()
    } catch {
        try? note("ERROR \(stage): \(error.localizedDescription)")
        throw error
    }
}

private func writeALAC(_ ffmpeg: String, raw: URL, destination: URL, title: String, artist: String,
                       album: String, track: Int, discNumber: Int?, gain: Double,
                       log: URL, timeout: TimeInterval) throws {
    var arguments = ["-n", "-xerror", "-i", raw.path]
    arguments += ["-map", "0:a:0", "-c:a", "alac"] + (try AudioConversion.alacOptions(gain: gain))
    arguments += ["-vn"]
    arguments += [
        "-metadata", "title=\(title)", "-metadata", "artist=\(artist)",
        "-metadata", "album=\(album)", "-metadata", "track=\(track)",
        "-metadata", "comment=Recorded from Music playback", destination.path]
    if let discNumber { arguments.insert(contentsOf: ["-metadata", "disc=\(discNumber)"], at: arguments.count - 1) }
    try runFFmpeg(ffmpeg, arguments, log: log, timeout: timeout)
}

func address(_ selector: AudioObjectPropertySelector,
             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}
struct PlayerStatus { let state: String; let id: String; let position: Double }
func fourCC(_ value: String) -> UInt32 { value.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }
final class MusicControl {
    typealias Sender = (String, String, [(String, NSAppleEventDescriptor)]) throws -> NSAppleEventDescriptor
    private var target: NSAppleEventDescriptor?
    private let sender: Sender?
    private let playlistID: String?
    private var saved: [(String, String, NSAppleEventDescriptor)] = []
    private var modified = false
    private var playbackStopped = false
    init(playlistID: String? = nil, sender: Sender? = nil) { self.playlistID = playlistID; self.sender = sender }

    func connect() throws {
        if sender != nil { return }
        func runningMusic() -> NSRunningApplication? {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music")
                .first(where: { !$0.isTerminated })
        }
        if runningMusic() == nil {
            report("INFO Opening Music.")
            let launch = Process()
            launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            launch.arguments = ["-g", "-b", "com.apple.Music"]
            launch.standardInput = FileHandle.nullDevice
            try launch.run()
            defer { if launch.isRunning { launch.terminate() } }
            let deadline = now() + 15
            while launch.isRunning && now() < deadline { try wait(0.1) }
            guard !launch.isRunning else { throw Failure(message: "Music launch timed out.") }
            launch.waitUntilExit()
            guard launch.terminationStatus == 0 else { throw Failure(message: "Could not open Music.") }
        }
        let deadline = now() + 30
        while now() < deadline {
            try cancellation.check()
            if let app = runningMusic(), app.isFinishedLaunching {
                // 起動を確認した実際のプロセスへ接続する。
                target = NSAppleEventDescriptor(processIdentifier: app.processIdentifier)
                return
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        throw Failure(message: "Music did not start within 30 seconds. Check setup or open dialogs.")
    }
    static func communicationError(_ error: NSError) -> String {
        switch error.code {
        case -600:
            return "Music process unavailable (-600). Check whether Music quit, then retry."
        case -1743:
            return "Music control denied (-1743). Allow Music control under Privacy & Security → Automation."
        case -1712:
            return "Music timed out (-1712). Check for dialogs or an unresponsive app."
        default:
            return "Music communication failed. \(error.localizedDescription)"
        }
    }

    // Musicの.sdefとAEObjects.hに定義された、実際のApple Eventコードを使用。
    static func object(_ desiredClass: String, form: String, selector: NSAppleEventDescriptor,
                       container: NSAppleEventDescriptor = .null()) throws -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: fourCC(desiredClass)), forKeyword: fourCC("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: fourCC(form)), forKeyword: fourCC("form"))
        record.setDescriptor(selector, forKeyword: fourCC("seld"))
        record.setDescriptor(container, forKeyword: fourCC("from"))
        guard let object = record.coerce(toDescriptorType: fourCC("obj ")) else {
            throw Failure(message: "Cannot create Music object reference.")
        }
        return object
    }
    private func property(_ code: String, of container: NSAppleEventDescriptor = .null()) throws -> NSAppleEventDescriptor {
        try Self.object("prop", form: "prop", selector: NSAppleEventDescriptor(typeCode: fourCC(code)), container: container)
    }
    private func event(_ suite: String, _ command: String,
                       parameters: [(String, NSAppleEventDescriptor)] = []) throws -> NSAppleEventDescriptor {
        if let sender { return try sender(suite, command, parameters) }
        guard let target else { throw Failure(message: "Music connection not ready.") }
        let event = NSAppleEventDescriptor.appleEvent(withEventClass: fourCC(suite), eventID: fourCC(command),
            targetDescriptor: target, returnID: -1, transactionID: 0)
        for (key, value) in parameters { event.setParam(value, forKeyword: fourCC(key)) }
        let reply: NSAppleEventDescriptor
        do { reply = try event.sendEvent(options: [.waitForReply, .canInteract], timeout: 20) }
        catch { throw Failure(message: Self.communicationError(error as NSError), musicCode: Int32(clamping: (error as NSError).code)) }
        if let error = reply.paramDescriptor(forKeyword: fourCC("errn")), error.int32Value != 0 {
            let text = reply.paramDescriptor(forKeyword: fourCC("errs"))?.stringValue ?? "No details"
            throw Failure(message: "Music error \(error.int32Value) [\(suite)/\(command)]: \(text)", musicCode: error.int32Value)
        }
        return reply.paramDescriptor(forKeyword: fourCC("----")) ?? .null()
    }
    private func get(_ code: String, of container: NSAppleEventDescriptor = .null()) throws -> NSAppleEventDescriptor {
        do { return try event("core", "getd", parameters: [("----", property(code, of: container))]) }
        catch { throw Failure(message: "Read setting or property \(code). \(error.localizedDescription)", musicCode: (error as? Failure)?.musicCode) }
    }
    private func set(_ code: String, to value: NSAppleEventDescriptor) throws {
        do { _ = try event("core", "setd", parameters: [("----", property(code)), ("data", value)]) }
        catch { throw Failure(message: "Change setting \(code). \(error.localizedDescription)",eventCode:"music.set." + code) }
    }
    private func library() throws -> NSAppleEventDescriptor {
        try Self.object("cLiP", form: "indx", selector: NSAppleEventDescriptor(int32: 1))
    }
    // 「persistent ID が一致する曲」を検索。全曲のプロパティ一括取得は使わない。
    static func matchingTrack(_ id: String, in container: NSAppleEventDescriptor, desiredClass: String = "cTrk") throws -> NSAppleEventDescriptor {
        guard let examined = NSAppleEventDescriptor(descriptorType: fourCC("exmn"), data: Data()) else {
            throw Failure(message: "Cannot create Music search criteria.")
        }
        let comparison = NSAppleEventDescriptor.record()
        comparison.setDescriptor(NSAppleEventDescriptor(enumCode: fourCC("=   ")), forKeyword: fourCC("relo"))
        comparison.setDescriptor(try object("prop", form: "prop", selector: NSAppleEventDescriptor(typeCode: fourCC("pPIS")),
                                            container: examined), forKeyword: fourCC("obj1"))
        comparison.setDescriptor(NSAppleEventDescriptor(string: id.uppercased()), forKeyword: fourCC("obj2"))
        guard let test = comparison.coerce(toDescriptorType: fourCC("cmpd")) else {
            throw Failure(message: "Cannot create Music search criteria.")
        }
        return try object(desiredClass, form: "test", selector: test, container: container)
    }
    private func findTrack(_ id: String) throws -> NSAppleEventDescriptor {
        func lookup(_ query: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor? {
            let result: NSAppleEventDescriptor
            do { result = try event("core", "getd", parameters: [("----", query)]) }
            catch {
                if (error as? Failure)?.musicCode == -1728 { return nil }
                throw error
            }
            let object = result.descriptorType == fourCC("list") ? result.atIndex(1) : result
            return object?.descriptorType == fourCC("obj ") ? object : nil
        }
        let found: NSAppleEventDescriptor?
        do {
            if let inLibrary = try lookup(Self.matchingTrack(id, in: library())) {
                found = inLibrary
            } else if let playlistID,
                      let playlist = try lookup(Self.matchingTrack(playlistID, in: .null(), desiredClass: "cPly")) {
                guard try get("pPIS", of: playlist).stringValue?.uppercased() == playlistID.uppercased() else {
                    throw Failure(message: "Playlist ID mismatch.")
                }
                found = try lookup(Self.matchingTrack(id, in: playlist))
                if found != nil { report("INFO Found library-missing track in selected playlist. \(id)") }
            } else { found = nil }
        } catch { throw Failure(message: "Look up track ID \(id). \(error.localizedDescription)") }
        guard let track = found else {
            throw Failure(message: "Track ID \(id) missing from Music library and selected playlist \(playlistID ?? "unspecified"). Check playback in Music.")
        }
        let actualID: String?
        do { actualID = try get("pPIS", of: track).stringValue?.uppercased() }
        catch { throw Failure(message: "Check track ID \(id) before playback. \(error.localizedDescription)") }
        guard actualID == id.uppercased() else {
            throw Failure(message: "Music returned a different track ID. \(id)")
        }
        return track
    }
    func prepare() throws {
        // 再生先の書き込みへの依存を避け、リモートAirPlayが選ばれている場合だけ停止する。
        let current = try get("pAPD")
        if current.descriptorType == fourCC("list") {
            for index in 1..<(current.numberOfItems + 1) {
                if let device = current.atIndex(index), try get("pKnd", of: device).enumCodeValue != fourCC("kAPC") {
                    throw Failure(message: "Music is using AirPlay. Select This Computer in Music and retry.")
                }
            }
        }
        try stop()
        modified = true
        let settings: [(String, String, NSAppleEventDescriptor, Bool)] = [
            ("pVol", "volume", NSAppleEventDescriptor(int32: 100), true),
            ("pMut", "mute", NSAppleEventDescriptor(boolean: false), true),
            ("pEQ ", "EQ", NSAppleEventDescriptor(boolean: false), false),
            ("pShE", "shuffle", NSAppleEventDescriptor(boolean: false), false),
            ("pRpt", "repeat", NSAppleEventDescriptor(enumCode: fourCC("kRpO")), false),
            ("pFix", "fixed index", NSAppleEventDescriptor(boolean: true), false)
        ]
        for (code, name, desired, required) in settings {
            do {
                let original = try get(code)
                let alreadySet: Bool
                switch code {
                case "pVol": alreadySet = original.int32Value == desired.int32Value
                case "pRpt": alreadySet = original.enumCodeValue == desired.enumCodeValue
                default: alreadySet = original.booleanValue == desired.booleanValue
                }
                if alreadySet { continue }
                try set(code, to: desired)
                // 実際に変更できた設定だけを復元対象にする。
                saved.append((code, name, original))
            } catch {
                if required { throw error }
                report("INFO Keeping current \(name) setting. \(error.localizedDescription)")
            }
        }
    }
    func start(_ id: String, planned: PlaybackBounds) throws -> PlaybackBounds {
        var readings: [String: Double] = [:]
        let track: NSAppleEventDescriptor
        func seconds(_ code: String, of track: NSAppleEventDescriptor) throws -> Double {
            // doubleValue alone silently maps a missing reply to zero (track end for pStp).
            let reply = try get(code, of: track)
            guard ["doub", "sing", "long", "shor", "comp", "magn"].map(fourCC).contains(reply.descriptorType),
                  let numeric = reply.coerce(toDescriptorType: fourCC("doub")), numeric.data.count == 8,
                  numeric.doubleValue.isFinite else {
                throw Failure(message: "Invalid number for \(code)")
            }
            readings[code] = numeric.doubleValue
            return numeric.doubleValue
        }
        let actual: PlaybackBounds
        do {
            try stop()
            track = try findTrack(id)
            let total = try seconds("pDur", of: track)
            let start = try seconds("pStr", of: track)
            let stop = try seconds("pStp", of: track)
            actual = PlaybackBounds(start: start, stop: stop, total: total)
        } catch {
            func value(_ code: String) -> String {
                readings[code].map { String(format: "%.3f s", $0) } ?? "unavailable"
            }
            let partial = "start \(value("pStr")), end \(value("pStp")), duration \(value("pDur"))"
            throw Failure(message: "Cannot read playback range. Stopped (planned \(planned) / actual \(partial)). \(error.localizedDescription)", eventCode:"playback.range_unavailable")
        }
        guard actual.valid, planned.valid, actual == planned else {
            let reason = actual.valid && planned.valid ? "mismatched" : "invalid"
            throw Failure(message: "Stopped due to \(reason) playback bounds (planned \(planned) / actual \(actual)). Check start and stop in Music.", eventCode:"playback.range_mismatch")
        }
        // A failed response can still mean Music received the Play command.
        playbackStopped = false
        _ = try event("hook", "Play", parameters: [("----", track), ("POne", NSAppleEventDescriptor(boolean: true))])
        return actual
    }
    func status() throws -> PlayerStatus {
        // player state and current track are separate Apple Events: the track may
        // disappear when playback ends between these reads. Re-read the state.
        for attempt in 0..<4 {
            do { return try readStatus() }
            catch {
                guard (error as? Failure)?.musicCode == -1728, attempt < 3 else {
                    throw Failure(message: "Check playback status. \(error.localizedDescription)")
                }
                try wait(0.1)
            }
        }
        throw Failure(message: "Cannot verify playback status.")
    }
    private func readStatus() throws -> PlayerStatus {
        let code = try get("pPlS").enumCodeValue
        let state: String
        switch code {
        case fourCC("kPSS"): return PlayerStatus(state: "stopped", id: "", position: 0)
        case fourCC("kPSP"): state = "playing"
        case fourCC("kPSp"): state = "paused"
        default: state = "other"
        }
        let track = try property("pTrk")
        return PlayerStatus(state: state, id: try get("pPIS", of: track).stringValue?.uppercased() ?? "",
                            position: try get("pPos").doubleValue)
    }
    func stop() throws { _ = try event("hook", "Stop") }

    // Back-to-back Stop events can leave Music paused with no current track.
    // Normal completion, cancellation cleanup and restore share one successful
    // Stop per take. A rejected Stop must still be retried during cleanup.
    func finishPlayback() throws {
        guard !playbackStopped else { return }
        try stop()
        playbackStopped = true
    }
    func restore() -> [String] {
        guard modified else { return [] }
        var errors: [String] = []
        do { try finishPlayback() }
        catch { errors.append("Could not stop Music. \(error.localizedDescription)") }
        for (key, name, value) in saved.reversed() {
            do { try set(key, to: value) }
            catch { errors.append("Cannot restore Music setting \(name) (\(key)). \(error.localizedDescription)") }
        }
        saved.removeAll()
        modified = false
        return errors
    }
}

// Restore every changed setting even after a partial setup or cancellation.
// Report all cleanup failures, while preserving any earlier failure and its exit code.
func withRecordingSettings(music: MusicControl?,
                           reportIssue: (String) -> Void = report, record: () throws -> Void) throws {
    let result = Result {
        try music?.connect()
        try music?.prepare()
        try cancellation.check()
        try record()
    }
    let errors = music?.restore() ?? []
    if let e = Events.active {
        let state = errors.isEmpty ? (music == nil ? "not_required":"restored") : "failed"
        e.effects.append(["kind":"settings_restore","state":state])
        for message in errors { e.issue("restore.failed",message) }
    }
    for message in errors { reportIssue("ERROR \(clean(message))") }
    try result.get()
    try cancellation.check()
    guard errors.isEmpty else {
        throw Failure(message: "Settings restoration failed. Recordings kept. Check settings.",eventCode:"restore.failed")
    }
}
struct Song {
    let ordinal: Int; let title: String; let id: String; let artist: String
    let album: String; let planned: PlaybackBounds; let musical: Bool
    var mediaItem: ITLibMediaItem? = nil
    var protection: MediaProtection = .unflagged
    var originalDisc = 0
    var originalTrack = 0
    var recordingSkipReason: String? {
        protection.recordingSkipReason(musical: musical)
    }
}
// 番号を振り直さず、録音対象だけをlimitで数える。
func plannedSongs(_ songs: [Song], from: Int, limit: Int?) -> [Song] {
    var result: [Song] = [], recordings = 0
    for song in songs.dropFirst(from - 1) {
        if let limit, recordings >= limit { break }
        result.append(song)
        if song.recordingSkipReason == nil { recordings += 1 }
    }
    return result
}
#if !BOOMBOX_UNIFIED
func testRecordingSelection() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let resolver = MediaProtectionResolver { url in
        switch url.lastPathComponent {
        case "3.movpkg": return .unflagged
        case "7.MOVPKG": return .protected
        case "8.movpkg": return .unknown
        default: throw Failure(message: "Unexpected protection probe")
        }
    }
    func song(_ ordinal: Int, _ protected: Bool, _ ext: String, musical: Bool = true) throws -> Song {
        let url = ext.isEmpty ? nil : root.appendingPathComponent("\(ordinal).\(ext)")
        let protection = try resolver.resolve(libraryProtected: protected, location: url)
        return Song(ordinal: ordinal, title: "Test", id: String(ordinal), artist: "", album: "", planned: PlaybackBounds(total: 1),
                    musical: musical, protection: protection)
    }
    let items = try [song(1, false, "m4a"), song(2, true, "movpkg"), song(3, false, "movpkg"),
                     song(4, false, ""), song(5, false, "M4P"), song(6, true, "m4p", musical: false),
                     song(7, false, "MOVPKG"), song(8, false, "movpkg")]
    let all = plannedSongs(items, from: 1, limit: nil)
    guard all.filter({ $0.recordingSkipReason == nil }).map({ $0.ordinal }) == [2, 5, 7],
          items[2].protection == .unflagged, items[2].recordingSkipReason != nil,
          items[7].protection == .unknown, items[7].recordingSkipReason != nil,
          plannedSongs(items, from: 1, limit: 1).map({ $0.ordinal }) == [1, 2],
          plannedSongs(items, from: 3, limit: 1).map({ $0.ordinal }) == [3, 4, 5],
          plannedSongs(items, from: 6, limit: 1).map({ $0.ordinal }) == [6, 7],
          plannedSongs([items[0]], from: 1, limit: nil).allSatisfy({ $0.recordingSkipReason != nil }) else {
        throw Failure(message: "Protected-track selection or numbering failed")
    }
    // A changed package judgment must not silently change an existing session's recording list.
    var oldItems = items
    oldItems[6].protection = .unflagged
    let oldSession = RecordingSession(playlistID: "TEST", tracks: oldItems.map(ResumeTrack.init), ordinals: [2, 5])
    try validateSession(oldSession, songs: oldItems)
    if (try? validateSession(oldSession, songs: items)) != nil {
        throw Failure(message: "Resume accepted a protection change")
    }
    print("PASS protected tracks, numbering, ranges, limits and samples")
}
#endif
func recordSong(_ song: Song, prefix: String, ffmpeg: String,
                music: MusicControl, output: URL, testSeconds: Double?) throws -> PlaybackBounds {
    try cancellation.check()
    try music.stop()
    let raw = output.appendingPathComponent("raw/\(prefix).caf")
    let logs = output.appendingPathComponent("logs")
    try checkRecordingDirectories(output)
    // 曲を再生する前に、後処理に必要なログも作成して書き込みを確認する。
    for suffix in ["capture", "audio-check", "encode"] {
        let handle = try logHandle(logs.appendingPathComponent("\(prefix)-\(suffix).log"))
        try handle.close()
    }
    try requireFreeRecordingName(raw)
    let capture = try DirectCapture(raw: raw, log: logs.appendingPathComponent("\(prefix)-capture.log"))
    defer { _ = capture.stop(); try? music.finishPlayback() }
    let bounds: PlaybackBounds
    do {
        bounds = try capturePlayback(song, music: music, capture: capture, output: output, testSeconds: testSeconds)
    } catch {
        capture.note(error)
        throw error
    }
    try finishCapture(song, prefix: prefix, ffmpeg: ffmpeg, output: output, raw: raw)
    return bounds
}

func capturePlayback(_ song: Song, music: MusicControl, capture: any RecordingCapture,
                     output: URL, testSeconds: Double?) throws -> PlaybackBounds {
    try capture.ready()
    let bounds = try music.start(song.id, planned: song.planned)
    let direct = capture as? DirectCapture
    direct?.mark("playback")
    let deadline = now() + bounds.duration + 120
    let startDeadline = now() + 45
    var activeAt: Double?, lastAdvance = now(), maximumPosition = bounds.start
    var nextDirectoryCheck = now(), lastSecond = 0
    #if BOOMBOX_UNIFIED
    var notified = -1
    #endif
    while true {
        try cancellation.check()
        try capture.check()
        if now() >= nextDirectoryCheck {
            try checkRecordingDirectories(output)
            nextDirectoryCheck = now() + 1
        }
        let state = try music.status()
        if state.id == song.id && state.state == "playing" {
            if state.position > bounds.start + 0.05 && activeAt == nil { activeAt = now() }
            if state.position > maximumPosition + 0.02 { maximumPosition = state.position; lastAdvance = now() }
            #if BOOMBOX_UNIFIED
            let duration = min(testSeconds ?? bounds.duration,bounds.duration)
            if let whole = Int(exactly:min(duration,maximumPosition-bounds.start).rounded(.down)),whole > notified {
                notified = whole
                response.send("progress",["stage":"record","ordinal":song.ordinal,"completed":whole,
                                          "total":duration,"unit":"seconds","remaining_seconds":duration-Double(whole)])
            }
            #endif
            if let testSeconds, let actual = Int(exactly:min(testSeconds,maximumPosition - bounds.start).rounded(.down)), actual > lastSecond {
                lastSecond = actual
                Events.active?.progress("sample",actual,Int(exactly:testSeconds.rounded(.up)),"seconds")
            }
            if let activeAt, let testSeconds, now() - activeAt >= testSeconds { break }
            if activeAt != nil && now() - lastAdvance > 45 { throw Failure(message: "No progress for 45 seconds. Recording stopped.") }
        } else if let activeAt {
            if state.state == "stopped" &&
                (maximumPosition >= bounds.end - 1.5 || now() - activeAt >= bounds.duration - 1.5) { break }
            if state.id != song.id && state.state == "playing" {
                throw Failure(message: "Unexpected track. Clear Up Next in Music and retry.")
            }
            throw Failure(message: "Playback paused or stopped early. Recording aborted.")
        }
        if activeAt == nil && now() > startDeadline { throw Failure(message: "Track did not start within 45 seconds. Check playback in Music.") }
        if now() > deadline { throw Failure(message: "Cannot detect end of playback. Recording stopped.") }
        try wait(0.15)
    }
    direct?.mark("drain")
    try music.finishPlayback()
    try wait(0.35)
    if let direct { try direct.finish() }
    else if capture.stop() != 0 { throw Failure(message: "Could not finish recording. Check recording log.") }
    return bounds
}

// Only a verified take may reach the pending journal or the playlist.
func finishCapture(_ song: Song, prefix: String, ffmpeg: String, output: URL, raw: URL) throws {
    let logs = output.appendingPathComponent("logs")
    let destination = output.appendingPathComponent("\(prefix) \(safeTitle(song.title)).m4a")
    try requireFreeRecordingName(destination)
    let artwork = Cover.library(song.mediaItem,id:song.id)
    if artwork == nil { Events.active?.coverWarning("artwork.unavailable"); report("WARN [artwork.unavailable] Could not retrieve artwork for track \(song.ordinal). Continuing without artwork.") }
    try encode(ffmpeg, raw: raw, destination: destination, title: song.title, artist: song.artist,
               album: song.album, number: song.ordinal, discNumber: song.originalDisc > 0 ? song.originalDisc : nil,
               originalTrack: song.originalTrack > 0 ? song.originalTrack : nil, artwork: artwork,
               log: logs.appendingPathComponent("\(prefix)-encode.log"),
               checkLog: logs.appendingPathComponent("\(prefix)-audio-check.log"))
    try cancellation.check()
    try fm.removeItem(at: raw)
}

// A stable inode and kernel lock prevent races and recover automatically on exit.
final class RecordingLock {
    private var descriptor: Int32 = -1
    init(path: String) throws {
        descriptor = Darwin.open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else { throw Failure(message: "Cannot open recording lock \(String(cString: strerror(errno)))") }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1 else {
            close(descriptor); descriptor = -1
            throw Failure(message: "Cannot verify recording lock.")
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor); descriptor = -1
            throw Failure(message: "Another recording is running. Retry when it finishes.")
        }
    }
    func release() { if descriptor >= 0 { close(descriptor); descriptor = -1 } }
    deinit { release() }
}

#if !BOOMBOX_UNIFIED
struct ResumeTrack: Codable, Equatable {
    let ordinal: Int
    let id: String
    let title: String
    let duration: Double
    let eligible: Bool
    var discNumber: Int?
    var trackNumber: Int?
    init(_ song: Song) {
        ordinal = song.ordinal; id = song.id; title = song.title
        duration = song.planned.total; eligible = song.recordingSkipReason == nil
        discNumber = song.originalDisc > 0 ? song.originalDisc : nil
        trackNumber = song.originalTrack > 0 ? song.originalTrack : nil
    }
}
struct FinishedRecording: Codable {
    let filename: String
    let sha256: String
    let sample: Bool
    var verifiedRange: PlaybackBounds? = nil

    func verifyRange(for song: Song, required: Bool) throws {
        // Sample recordings never count as completed tracks.
        if !required && verifiedRange == nil { return }
        guard song.planned.valid, verifiedRange == song.planned else {
            let actual = verifiedRange?.description ?? "no verification record"
            throw Failure(message: "Cannot verify playback bounds for \(filename) (planned \(song.planned) / actual \(actual)). Stopping and keeping audio.")
        }
    }
}
struct PendingRecording: Codable {
    let number: String
    let file: FinishedRecording
    let inode: ino_t
}
struct RecordingSession: Codable {
    static let currentVersion = 3
    var version = RecordingSession.currentVersion
    let playlistID: String
    var sourceKind: String? = nil
    var playlistSignature: String? = nil
    var compilation: Compilation? = nil
    let tracks: [ResumeTrack]
    let ordinals: [Int]
    var destination: RecordingDestination?
    var sidecars: RecordingSidecars?
    var finished: [String: FinishedRecording] = [:]
    var pending: PendingRecording?
    var rows: [[String]] = [["number", "status", "title", "filename", "reason", "persistent_id", "disc_number", "track_number"]]
}
struct RecordingDestination: Codable {
    let volumeUUID: String?
    let device: dev_t
    let inode: ino_t

    init(_ folder: URL) throws {
        let url = folder.resolvingSymlinksInPath().standardizedFileURL
        guard let info = try entryInfo(url), info.st_mode & S_IFMT == S_IFDIR else {
            throw Failure(message: "Cannot verify recording destination \(url.path)")
        }
        volumeUUID = try url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        device = info.st_dev
        inode = info.st_ino
    }

    func verify(_ folder: URL) throws {
        let current = try Self(folder)
        guard current.inode == inode,
              volumeUUID.map({ $0 == current.volumeUUID }) ?? (current.device == device) else {
            throw Failure(message: "Recording destination changed. \(folder.path)")
        }
    }
}

struct RecordingSidecars: Codable {
    let id: UUID
    let logInode: ino_t
    let detailsInode: ino_t
}

struct RecordingLayout {
    let workspace: URL
    let audio: URL
    let destination: RecordingDestination
    let sidecars: RecordingSidecars

    var journal: URL {
        audio.appendingPathComponent("record-session-\(sidecars.id.uuidString).json")
    }
    var log: URL {
        audio.appendingPathComponent("record-log-\(sidecars.id.uuidString).tsv")
    }
    var details: URL {
        audio.appendingPathComponent("record-details-\(sidecars.id.uuidString).log")
    }

    static func create(in folder: URL) throws -> Self {
        let audio = folder.resolvingSymlinksInPath().standardizedFileURL
        let destination = try RecordingDestination(audio)
        let id = UUID()
        func reserve(_ name: String) throws -> ino_t {
            let file = audio.appendingPathComponent(name)
            let fd = Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o600))
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return info.st_ino
        }
        let workspace = audio.appendingPathComponent(".boombox-record-" + id.uuidString, isDirectory: true)
        try requireFreeRecordingName(audio.appendingPathComponent("record-session-\(id.uuidString).json"))
        try fm.createDirectory(at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let logName = "record-log-\(id.uuidString).tsv"
        do {
            let logInode = try reserve(logName)
            do {
                let detailsInode = try reserve("record-details-\(id.uuidString).log")
                let sidecars = RecordingSidecars(id: id, logInode: logInode, detailsInode: detailsInode)
                return Self(workspace: workspace, audio: audio, destination: destination, sidecars: sidecars)
            } catch {
                let file = audio.appendingPathComponent(logName)
                if (try? entryInfo(file))?.st_ino == logInode { _ = unlink(file.path) }
                throw error
            }
        } catch {
            _ = rmdir(workspace.path)
            throw error
        }
    }

    static func resume(at input: URL, session: RecordingSession) throws -> Self {
        guard session.version == RecordingSession.currentVersion, let sidecars = session.sidecars, let destination = session.destination else {
            throw Failure(message: "Invalid session format or resume path.")
        }
        let audio = input.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        try destination.verify(audio)
        let workspace = audio.appendingPathComponent(".boombox-record-" + sidecars.id.uuidString, isDirectory: true)
        let layout = Self(workspace: workspace, audio: audio, destination: destination, sidecars: sidecars)
        guard input.lastPathComponent == layout.journal.lastPathComponent else {
            throw Failure(message: "Session and destination differ.")
        }
        return layout
    }

    func prepareWorkspace() throws {
        for url in [workspace, workspace.appendingPathComponent("raw"), workspace.appendingPathComponent("logs")] {
            if try entryInfo(url) == nil {
                try fm.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
            guard try entryInfo(url).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true else {
                throw Failure(message: "Recording workspace is not a directory. \(url.path)")
            }
        }
    }

    // Never truncate or append to a replacement, hard link, or symbolic link.
    private func openLog(_ url: URL, inode: ino_t) throws -> FileHandle {
        let fd = Darwin.open(url.path, O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_ino == inode, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw Failure(message: "Recording log replaced. \(url.path)")
        }
        return handle
    }

    func save(_ session: RecordingSession, previous: inout Data?) throws {
        try destination.verify(audio)
        let encoded = try JSONEncoder().encode(session)
        if let previous {
            guard try entryInfo(journal).map({ $0.st_mode & S_IFMT == S_IFREG }) == true,
                  try Data(contentsOf: journal) == previous else { throw Failure(message: "Resume data changed.") }
            try encoded.write(to: journal, options: .atomic)
        } else {
            try encoded.write(to: journal, options: .withoutOverwriting)
        }
        previous = encoded
        let rows = Data((session.rows.map { $0.map(clean).joined(separator: "\t") }.joined(separator: "\n") + "\n").utf8)
        let handle = try openLog(log, inode: sidecars.logInode)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: rows)
    }

    // FFmpeg checks read their own diagnostic stream. Once each stage closes its
    // files, append them to one visible log and remove the scratch copies.
    func collectDetails() throws {
        let directory = workspace.appendingPathComponent("logs")
        let files = try fm.contentsOfDirectory(atPath: directory.path).sorted()
        guard !files.isEmpty else { return }
        let handle = try openLog(details, inode: sidecars.detailsInode)
        defer { try? handle.close() }
        try handle.seekToEnd()
        for name in files {
            guard name.range(of: #"^[0-9]+-(capture|audio-check|encode|resume-check)\.log$"#, options: .regularExpression) != nil else { continue }
            let file = directory.appendingPathComponent(name)
            guard try entryInfo(file).map({ $0.st_mode & S_IFMT == S_IFREG }) == true else {
                throw Failure(message: "Diagnostic log is not a regular file. \(file.path)")
            }
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            try handle.write(contentsOf: Data(("\n[" + name + "]\n").utf8))
            while let data = try input.read(upToCount: 64 * 1024), !data.isEmpty {
                try handle.write(contentsOf: data)
            }
            try fm.removeItem(at: file)
        }
    }

    func cleanEmptyWorkspace() {
        for directory in ["raw", "logs"] { _ = rmdir(workspace.appendingPathComponent(directory).path) }
        _ = rmdir(workspace.path)
    }
}

#endif
// A dangling symlink, directory or unreadable entry is never a free output name.
func entryInfo(_ url: URL) throws -> stat? {
    var info = stat()
    if lstat(url.path, &info) == 0 { return info }
    let code = errno
    if code == ENOENT { return nil }
    throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
}

func requireFreeRecordingName(_ url: URL) throws {
    guard try entryInfo(url) == nil else {
        throw Failure(message: "File already exists. \(url.path)")
    }
}

#if !BOOMBOX_UNIFIED
func pendingRecording(_ staged: URL, number: String, layout: RecordingLayout,
                      verifiedRange: PlaybackBounds?) throws -> PendingRecording {
    try layout.destination.verify(layout.audio)
    guard let info = try entryInfo(staged), info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
        throw Failure(message: "Cannot verify staged recording \(staged.path)")
    }
    let file = FinishedRecording(filename: staged.lastPathComponent, sha256: try recordingDigest(staged),
                                 sample: false, verifiedRange: verifiedRange)
    return PendingRecording(number: number, file: file, inode: info.st_ino)
}

// The private staging directory shares the output volume. Journal the inode
// before the exclusive rename so a retry can distinguish either crash point.
func checkPendingRecording(_ pending: PendingRecording, expectedName: String, layout: RecordingLayout) throws -> URL? {
    guard pending.file.filename == expectedName, !pending.file.sample else {
        throw Failure(message: "Invalid pending recording name or type.")
    }
    let staged = layout.workspace.appendingPathComponent(expectedName)
    let destination = layout.audio.appendingPathComponent(expectedName)
    try layout.destination.verify(layout.audio)
    if let workspace = try entryInfo(layout.workspace), workspace.st_mode & S_IFMT != S_IFDIR {
        throw Failure(message: "Recording workspace is not a directory. \(layout.workspace.path)")
    }
    guard let info = try entryInfo(staged) else {
        guard try entryInfo(destination)?.st_ino == pending.inode else {
            throw Failure(message: "Pending recording replaced. \(expectedName)")
        }
        try verifyFinished(pending.file, expectedName: expectedName, output: layout.audio)
        return nil
    }
    guard info.st_ino == pending.inode, info.st_nlink == 1 else { throw Failure(message: "Recording workspace file changed.") }
    try verifyFinished(pending.file, expectedName: expectedName, output: layout.workspace)
    try requireFreeRecordingName(destination)
    return staged
}
func publishRecording(_ pending: PendingRecording, expectedName: String, layout: RecordingLayout) throws {
    guard let staged = try checkPendingRecording(pending, expectedName: expectedName, layout: layout) else { return }
    let destination = layout.audio.appendingPathComponent(expectedName)
    if renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
        let code = errno
        if code == EEXIST { throw Failure(message: "File already exists. \(destination.path)") }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}
func recordingDigest(_ url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hash = SHA256()
    while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty { hash.update(data: data) }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}
func validateSession(_ session: RecordingSession, songs: [Song]) throws {
    guard session.version == RecordingSession.currentVersion, session.tracks == songs.map(ResumeTrack.init),
          !session.ordinals.isEmpty, Set(session.ordinals).count == session.ordinals.count,
          session.ordinals == session.ordinals.sorted(),
          session.ordinals.allSatisfy({ $0 > 0 && $0 <= songs.count }) else {
        throw Failure(message: "Resume data differs. Check order, IDs, titles, durations and eligibility.")
    }
}
func recoverRecordingFiles(output: URL, number: String, title: String) throws {
    let candidates = [output.appendingPathComponent("\(number) \(safeTitle(title)).m4a"),
                      output.appendingPathComponent("raw/\(number).caf"),
                      output.appendingPathComponent("raw/\(number)-artwork.png")] +
        ["capture", "audio-check", "encode"].map { output.appendingPathComponent("logs/\(number)-\($0).log") }
    let existing = try candidates.filter { try entryInfo($0) != nil }
    guard !existing.isEmpty else { return }
    let recovery = output.appendingPathComponent("recovery")
    try fm.createDirectory(at: recovery, withIntermediateDirectories: true)
    guard try entryInfo(recovery).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true else {
        throw Failure(message: "Recovery location is not a folder. \(recovery.path)")
    }
    let archive = recovery.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: archive, withIntermediateDirectories: false)
    for file in existing { try fm.moveItem(at: file, to: archive.appendingPathComponent(file.lastPathComponent)) }
    report("INFO Incomplete takes, samples and logs retained at \(archive.path)")
}

func verifyFinished(_ item: FinishedRecording, expectedName: String, output: URL) throws {
    guard item.filename == expectedName else { throw Failure(message: "Invalid session filename.") }
    let file = output.appendingPathComponent(expectedName)
    guard let info = try entryInfo(file), info.st_mode & S_IFMT == S_IFREG,
          info.st_nlink == 1, info.st_size > 0,
          try recordingDigest(file) == item.sha256 else {
        throw Failure(message: "Completed recording missing or changed. \(expectedName)")
    }
}

struct Options {
    var dryRun = false, selfTest = false
    var from = 1, limit: Int?, seconds: Double?, id: String?, name: String?
    var grouped = false
    var output = fm.currentDirectoryPath
    var resume: String?
    var kind: CollectionKind?
    init(_ arguments: [String]) throws {
        var args = arguments
        var explicitOutput: String?
        var test = false, fromSpecified = false
        func next() throws -> String {
            guard let value = args.first, !value.isEmpty, !value.hasPrefix("--") else {
                throw Failure(message: "Missing option value.", exitCode: 2)
            }
            return args.removeFirst()
        }
        while let flag = args.first, flag.hasPrefix("--") {
            args.removeFirst()
            switch flag {
            case "--collection-folder" where !grouped: grouped = true
            case "--dry-run" where !dryRun: dryRun = true
            case "--self-test": selfTest = true
            case "--resume":
                guard resume == nil else { throw Failure(message: "Specify --resume once.", exitCode: 2) }
                resume = try next()
            case "--output":
                guard explicitOutput == nil else { throw Failure(message: "Specify --output once.", exitCode: 2) }
                explicitOutput = try next()
            case "--test" where !test: test = true
            case "--from":
                guard let value = Int(try next()), value >= 1 else { throw Failure(message: "--from must be at least 1.", exitCode: 2) }
                guard !fromSpecified else { throw Failure(message: "Conflicting --from values.", exitCode: 2) }
                from = value
                fromSpecified = true
            case "--limit":
                guard let value = Int(try next()), value >= 1 else { throw Failure(message: "--limit must be at least 1.", exitCode: 2) }
                guard limit == nil else { throw Failure(message: "Conflicting --limit values.", exitCode: 2) }
                limit = value
            case "--seconds":
                guard let value = Double(try next()), value > 0, value.isFinite else { throw Failure(message: "--seconds must be positive.", exitCode: 2) }
                guard seconds == nil else { throw Failure(message: "Conflicting --seconds values.", exitCode: 2) }
                seconds = value
            case "--album","--playlist","--album-id","--playlist-id":
                try parseCollectionSelector(flag, &args, kind: &kind, id: &id)
            default: throw Failure(message: "Unknown option \(flag)", exitCode: 2)
            }
        }
        if test {
            guard (limit ?? 1) == 1, (seconds ?? 10) == 10 else {
                throw Failure(message: "--test records about 10 seconds of one track. Use --seconds N and --limit M without --test for other samples.", exitCode: 2)
            }
            seconds = 10
        }
        if seconds != nil && limit == nil { limit = 1 }
        name = try collectionName(args, id: id)
        if let explicitOutput { output = explicitOutput }
        if let resume {
            guard !resume.isEmpty, !grouped, args.isEmpty, explicitOutput == nil, id == nil, kind == nil,
                  !fromSpecified, limit == nil, seconds == nil, !selfTest else {
                throw Failure(message: "--resume requires a session and excludes names, IDs, output, ranges and samples.", exitCode: 2)
            }
        }
        guard !output.isEmpty else { throw Failure(message: "Empty destination.", exitCode: 2) }
    }
}
func selfTest(_ ffmpeg: String) throws {
    guard trackMessage("002", "ERROR", "曲\n名", "理由\t詳細") == "002 ERROR 曲 名 (理由 詳細)",
          trackMessage("005", "ABORT", "曲", "中断") == "005 ABORT 曲 (中断)" else {
        throw Failure(message: "Invalid track message")
    }

    try testRecordingSelection()
    try testCollectionSelection()
    try testReliability()
    let defaults = try Options(["Test"])
    guard defaults.output == fm.currentDirectoryPath else { throw Failure(message: "Invalid recording defaults") }
    let named = try Options(["--output", "relative folder", "Test"])
    let interactive = try Options(["--output", "/tmp/test"])
    let byID = try Options(["--output", "/tmp/test", "--playlist-id", "ABC"])
    guard named.output == "relative folder", interactive.name == nil,
          interactive.output == byID.output else { throw Failure(message: "Invalid output option handling.") }
    // Simulate a track ending between the player-state and persistent-ID reads.
    var stateReads = 0
    let endingMusic = MusicControl(sender: { _, _, parameters in
        let code = parameters.first!.1.forKeyword(fourCC("seld"))!.typeCodeValue
        if code == fourCC("pPlS") {
            stateReads += 1
            return NSAppleEventDescriptor(enumCode: fourCC(stateReads == 1 ? "kPSP" : "kPSS"))
        }
        throw Failure(message: "No such item", musicCode: -1728)
    })
    guard try endingMusic.status().state == "stopped", stateReads == 2 else {
        throw Failure(message: "Unexpected end-of-track transition")
    }
    var persistentReads = 0
    let missingMusic = MusicControl(sender: { _, _, parameters in
        let code = parameters.first!.1.forKeyword(fourCC("seld"))!.typeCodeValue
        if code == fourCC("pPlS") { return NSAppleEventDescriptor(enumCode: fourCC("kPSP")) }
        persistentReads += 1
        throw Failure(message: "No such item", musicCode: -1728)
    })
    var missingRejected = false
    do { _ = try missingMusic.status() } catch { missingRejected = true }
    guard missingRejected, persistentReads == 4 else { throw Failure(message: "Persistent track ID lookup failure was missed") }
    for args in [["Test","relative folder"], ["--playlist-id","ABC","/tmp/test"], ["--output", "/tmp/a", "Test", "/tmp/b"]] {
        var rejected = false
        do { _ = try Options(args) } catch { rejected = true }
        guard rejected else { throw Failure(message: "Unexpected positional destination accepted.") }
    }
    do {
        let description = try DirectCapture.description(processes: [42], useBundleID: false)
        guard !description.isExclusive, description.isPrivate, description.processes == [42],
              description.isMixdown, !description.isMono, description.muteBehavior == .unmuted else {
            throw Failure(message: "Invalid Music process tap target")
        }
        var rejected = false
        do { _ = try DirectCapture.description(processes: [], useBundleID: false) } catch { rejected = true }
        guard rejected else { throw Failure(message: "Empty audio tap target was accepted") }
        do {
            let byBundle = try DirectCapture.description(processes: [], useBundleID: true)
            guard byBundle.bundleIDs == ["com.apple.Music"], !byBundle.isExclusive else {
                throw Failure(message: "Invalid Music bundle identifier")
            }
        }
    }
    for interleaved in [false, true] {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: interleaved)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480)!
        buffer.frameLength = 480
        for frame in 0..<480 {
            if interleaved {
                buffer.floatChannelData![0][frame * 2] = 0.25
                buffer.floatChannelData![0][frame * 2 + 1] = -0.5
            } else {
                buffer.floatChannelData![0][frame] = 0.25
                buffer.floatChannelData![1][frame] = -0.5
            }
        }
        guard let wrapped = try tapPCMBuffer(buffer.audioBufferList, format: format), wrapped.frameLength == 480,
              try pcmPeak(wrapped) == 0.5 else { throw Failure(message: "Direct capture PCM layout mismatch") }
    }
    print("PASS Music-only target, missing target rejection and PCM layout")
    for code in [-600, -1743, -1712] {
        let message = MusicControl.communicationError(NSError(domain: NSOSStatusErrorDomain, code: code))
        guard message.contains("(\(code))") else {
            throw Failure(message: "Incorrect Music communication error classification")
        }
        print("TEST Music OSStatus \(code) \(message)")
    }
    var warmup = CaptureWarmup(sampleRate: 48000)
    warmup.observe(frames: 96000, peak: 0.2)
    guard !warmup.ready else { throw Failure(message: "Residual signal was accepted") }
    warmup.observe(frames: 12000, peak: 0)
    guard !warmup.ready else { throw Failure(message: "Silence wait too short") }
    warmup.observe(frames: 12000, peak: 0.3)
    warmup.observe(frames: 12000, peak: 0)
    guard !warmup.ready else { throw Failure(message: "Silence wait did not reset") }
    warmup.observe(frames: 12000, peak: 0)
    guard warmup.ready else { throw Failure(message: "Silence wait did not complete") }
    print("PASS discard residual input and wait for continuous silence")
    // Apple Event参照の構築だけを検証。Musicへの送信・再生は行わない。
    let reference = try MusicControl.object("prop", form: "prop", selector: NSAppleEventDescriptor(typeCode: fourCC("pVol")))
    guard reference.descriptorType == fourCC("obj "),
          reference.forKeyword(fourCC("seld"))?.typeCodeValue == fourCC("pVol") else {
        throw Failure(message: "Music API object reference check failed")
    }
    // Musicの補助設定が拒否された場合と、必須設定が失敗した場合の復元を検証。
    func initialSettings() -> [String: NSAppleEventDescriptor] {
        ["pVol": NSAppleEventDescriptor(int32: 80), "pMut": NSAppleEventDescriptor(boolean: true),
         "pEQ ": NSAppleEventDescriptor(boolean: true), "pShE": NSAppleEventDescriptor(boolean: true),
         "pRpt": NSAppleEventDescriptor(enumCode: fourCC("kRp1")), "pFix": NSAppleEventDescriptor(boolean: false)]
    }
    // Exercise the same prepare / record / restore boundary used by real recordings.
    // All Music and Core Audio operations below use local state only.
    for scenario in ["success", "restore", "prepare", "record", "cancel"] {
        var settings = initialSettings()
        var restoring = false, recorded = false, completed = false
        var restoredKeys: [String] = [], errors: [String] = []
        let control = MusicControl(sender: { suite, command, parameters in
            if suite == "hook", command == "Stop" {
                if restoring && scenario == "restore" { throw Failure(message: "Stop refused") }
                return .null()
            }
            let code = parameters[0].1.forKeyword(fourCC("seld"))!.typeCodeValue
            if code == fourCC("pAPD") { return .list() }
            guard let key = settings.keys.first(where: { fourCC($0) == code }) else {
                throw Failure(message: "Invalid test settings")
            }
            if command == "getd" { return settings[key]! }
            if restoring {
                restoredKeys.append(key)
                if scenario != "success" && (key == "pRpt" || key == "pVol") { throw Failure(message: "Restore refused") }
            } else if scenario == "prepare" && key == "pMut" {
                restoring = true
                throw Failure(message: "Preparation failed")
            }
            settings[key] = parameters[1].1
            return .null()
        })
        let replies = Pipe()
        if scenario == "restore" {
            Events.active = Events("record","record",output:replies.fileHandleForWriting)
        }
        defer { Events.active = nil }
        var code: Int32 = 0, reason = "", failureCode = ""
        do {
            try withRecordingSettings(music: control, reportIssue: { errors.append($0) }) {
                recorded = true
                restoring = true
                if let stream = Events.active {
                    stream.saved(1,"fixture.m4a")
                    stream.item(1,"saved","record.saved")
                }
                if scenario == "cancel" { throw Failure(message: "Interrupted", exitCode: 130) }
                if scenario == "record" { throw Failure(message: "Recording failed", exitCode: 7) }
            }
            completed = true
        } catch let failure as Failure {
            code = failure.exitCode
            reason = failure.message
            failureCode = failure.eventCode
        }
        if let stream = Events.active {
            stream.finish(code)
            try replies.fileHandleForWriting.close()
            let bytes = replies.fileHandleForReading.readDataToEndOfFile()
            let rows = try bytes.split(separator:10).map { try JSONSerialization.jsonObject(with:Data($0)) as? EventFields }
            guard let last = rows.last ?? nil, let result = last["data"] as? EventFields,
                  result["status"] as? String == "partial", result["reason"] as? String == "restore.failed",
                  (result["effects"] as? [EventFields])?.first?["state"] as? String == "failed",
                  (result["counts"] as? [String:Int])?["saved"] == 1 else {
                throw Failure(message:"Incorrect saved state after restoration failed")
            }
            print("PASS T12 restore.failed retains saved audio")
        }
        let expected: [String: (Int32, String)] = [
            "success": (0, ""), "restore": (1, ""), "prepare": (1, "Preparation failed"),
            "record": (7, "Recording failed"), "cancel": (130, "Interrupted")
        ]
        let (expectedCode, expectedReason) = expected[scenario]!
        let issueCount = ["success":0, "prepare":1, "restore":3, "record":2, "cancel":2][scenario]!
        guard completed == (scenario == "success"), recorded == (scenario != "prepare"),
              code == expectedCode, scenario != "restore" || failureCode == "restore.failed",
              scenario != "prepare" || failureCode == "music.set.pMut",
              restoredKeys == (scenario == "prepare" ? ["pVol"] : ["pFix", "pRpt", "pShE", "pEQ ", "pMut", "pVol"]),
              errors.count == issueCount else {
            throw Failure(message:"Missing recording settings restoration result")
        }
        // Compare injected reasons separately from restoration messages.
        // The packaged test checks each message in both locales.
        print("TEST recovery \(scenario) \(reason)")
        for issue in errors { print("TEST issue \(scenario) \(issue)") }
        guard expectedReason.isEmpty || reason.contains(expectedReason) else {
            throw Failure(message: "Original failure or restoration failure lost")
        }
    }
    print("PASS recording settings, failure recovery and interruption")
    for rejected in ["pEQ ", "pMut"] {
        var values = initialSettings(), attempts: [String] = []
        let control = MusicControl(sender: { suite, command, parameters in
            if suite == "hook" { return .null() }
            guard let ref = parameters.first(where: { $0.0 == "----" })?.1,
                  let selector = ref.forKeyword(fourCC("seld")) else { throw Failure(message: "Invalid test reference") }
            let code = selector.typeCodeValue
            if command == "getd" {
                if code == fourCC("pAPD") { return .list() }
                guard let value = values.first(where: { fourCC($0.key) == code })?.value else {
                    throw Failure(message: "Missing simulated setting")
                }
                return value
            }
            guard let key = values.keys.first(where: { fourCC($0) == code }),
                  let desired = parameters.first(where: { $0.0 == "data" })?.1 else {
                throw Failure(message: "Unnecessary settings change")
            }
            attempts.append(key)
            if key == rejected { throw Failure(message: "Music operation error -10001") }
            values[key] = desired
            return .null()
        })
        var failed = false
        do { try control.prepare() }
        catch { failed = true; guard (error as? Failure)?.eventCode == "music.set." + rejected, attempts.last == rejected else { throw error } }
        guard control.restore().isEmpty, failed == (rejected == "pMut"),
              attempts.filter({ $0 == rejected }).count == 1,
              values["pVol"]?.int32Value == 80,
              values["pMut"]?.booleanValue == true,
              values["pEQ "]?.booleanValue == true,
              values["pShE"]?.booleanValue == true,
              values["pRpt"]?.enumCodeValue == fourCC("kRp1"),
              values["pFix"]?.booleanValue == false else {
            throw Failure(message: "Music settings rollback failed")
        }
    }
    // 全曲IDの取得を禁止し、1曲だけの検索・ID確認・再生を検証。
    let songID = "0123456789ABCDEF"
    let track = try MusicControl.object("cTrk", form: "indx", selector: NSAppleEventDescriptor(int32: 7),
        container: MusicControl.object("cLiP", form: "indx", selector: NSAppleEventDescriptor(int32: 1)))
    var searched = false, played = false
    var stopping = false, rejectStop = false, stopCount = 0
    let control = MusicControl(sender: { suite, command, parameters in
        if suite == "hook", command == "Stop" {
            if stopping {
                stopCount += 1
                if rejectStop { throw Failure(message: "Stop refused") }
            }
            return .null()
        }
        guard let ref = parameters.first(where: { $0.0 == "----" })?.1 else {
            throw Failure(message: "Track lookup reference missing")
        }
        if suite == "hook", command == "Play" {
            guard searched, ref.data == track.data,
                  parameters.first(where: { $0.0 == "POne" })?.1.booleanValue == true else {
                throw Failure(message: "Wrong track requested")
            }
            played = true; return .null()
        }
        if ref.forKeyword(fourCC("form"))?.enumCodeValue == fourCC("test") {
            let test = ref.forKeyword(fourCC("seld"))
            guard ref.forKeyword(fourCC("want"))?.typeCodeValue == fourCC("cTrk"),
                  test?.descriptorType == fourCC("cmpd"),
                  test?.forKeyword(fourCC("relo"))?.enumCodeValue == fourCC("=   "),
                  test?.forKeyword(fourCC("obj2"))?.stringValue == songID,
                  test?.forKeyword(fourCC("obj1"))?.forKeyword(fourCC("seld"))?.typeCodeValue == fourCC("pPIS"),
                  test?.forKeyword(fourCC("obj1"))?.forKeyword(fourCC("from"))?.descriptorType == fourCC("exmn") else {
                throw Failure(message: "Invalid persistent ID filter")
            }
            searched = true
            let list = NSAppleEventDescriptor.list(); list.insert(track, at: 1); return list
        }
        guard ref.forKeyword(fourCC("from"))?.data == track.data else {
            throw Failure(message: "Unexpected full ID scan or unrelated track access")
        }
        switch ref.forKeyword(fourCC("seld"))?.typeCodeValue {
        case fourCC("pPIS"): return NSAppleEventDescriptor(string: songID)
        case fourCC("pDur"): return NSAppleEventDescriptor(double: 180)
        case fourCC("pStr"), fourCC("pStp"): return NSAppleEventDescriptor(double: 0)
        default: throw Failure(message: "Unnecessary track query")
        }
    })
    let bounds = try control.start(songID, planned: PlaybackBounds(total: 180))
    guard searched, played, bounds.duration == 180 else { throw Failure(message: "Track lookup or start failed") }
    stopping = true
    try control.finishPlayback()
    try control.finishPlayback()
    guard stopCount == 1 else { throw Failure(message: "Duplicate stop at end of recording") }
    stopping = false
    _ = try control.start(songID, planned: PlaybackBounds(total: 180))
    stopping = true
    rejectStop = true
    do { try control.finishPlayback() }
    catch let failure as Failure where failure.message == "Stop refused" {}
    rejectStop = false
    try control.finishPlayback()
    try control.finishPlayback()
    guard stopCount == 3 else { throw Failure(message: "Invalid next-track stop or retry after refusal") }
    print("PASS single Stop per playback and retry after rejection")
    let playlistRef = try MusicControl.object("cPly", form: "indx", selector: NSAppleEventDescriptor(int32: 7))
    var fallbackPlayed = false, fallbackQueries = 0
    let fallback = MusicControl(playlistID: "PLAYLIST", sender: { suite, command, parameters in
        if command == "Stop" { return .null() }
        let ref = parameters.first(where: { $0.0 == "----" })!.1
        if command == "Play" {
            guard ref.data == track.data else { throw Failure(message: "Wrong track playing") }
            fallbackPlayed = true; return .null()
        }
        if ref.forKeyword(fourCC("form"))?.enumCodeValue == fourCC("test") {
            fallbackQueries += 1
            let result = NSAppleEventDescriptor.list()
            if ref.forKeyword(fourCC("want"))?.typeCodeValue == fourCC("cPly") {
                guard ref.forKeyword(fourCC("seld"))?.forKeyword(fourCC("obj2"))?.stringValue == "PLAYLIST" else {
                    throw Failure(message: "Invalid playlist search ID")
                }
                result.insert(playlistRef, at: 1)
            } else if ref.forKeyword(fourCC("from"))?.data == playlistRef.data {
                result.insert(track, at: 1)
            }
            return result
        }
        switch ref.forKeyword(fourCC("seld"))?.typeCodeValue {
        case fourCC("pPIS"):
            return NSAppleEventDescriptor(string: ref.forKeyword(fourCC("from"))?.data == playlistRef.data ? "PLAYLIST" : songID)
        case fourCC("pDur"): return NSAppleEventDescriptor(double: 180)
        case fourCC("pStr"), fourCC("pStp"): return NSAppleEventDescriptor(double: 0)
        default: throw Failure(message: "Unexpected property request")
        }
    })
    _ = try fallback.start(songID, planned: PlaybackBounds(stop: 180, total: 180))
    guard fallbackPlayed, fallbackQueries == 3 else { throw Failure(message: "Selected playlist lookup failed") }
    print("PASS single-track query, ID verification and Play")
    print("PASS Music settings refusal and recovery")
    let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true).appendingPathComponent("music-record-test-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let logTest = root.appendingPathComponent("log-test")
    try fm.createDirectory(at: logTest.appendingPathComponent("raw"), withIntermediateDirectories: true)
    try fm.createDirectory(at: logTest.appendingPathComponent("logs"), withIntermediateDirectories: true)
    try checkRecordingDirectories(logTest)
    let testLog = logTest.appendingPathComponent("logs/001-audio-check.log")
    let handle = try logHandle(testLog)
    try handle.write(contentsOf: Data("test".utf8)); try handle.close()
    let reopened = try logHandle(testLog); try reopened.close()
    guard try Data(contentsOf: testLog).isEmpty else { throw Failure(message: "Existing log could not be reused") }
    try fm.removeItem(at: logTest.appendingPathComponent("logs"))
    var missingDetected = false
    do { try checkRecordingDirectories(logTest) } catch { missingDetected = (error as? Failure)?.systemCode == ENOENT }
    var detailDetected = false
    do { let unexpected = try logHandle(testLog); try unexpected.close() }
    catch { detailDetected = (error as? Failure)?.systemCode == ENOENT }
    guard missingDetected, detailDetected else { throw Failure(message: "Missing destination or log error undetected") }
    print("PASS preflight logs, missing destination and OS errors")
    // Queued audio must remain intact after the callback's source is reused.
    for interleaved in [false, true] {
        let testFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000,
                                       channels: 2, interleaved: interleaved)!
        let original = AVAudioPCMBuffer(pcmFormat: testFormat, frameCapacity: 32)!
        original.frameLength = 32
        for buf in UnsafeMutableAudioBufferListPointer(original.mutableAudioBufferList) {
            memset(buf.mData!, 42, Int(buf.mDataByteSize))
        }
        let retained = try copyTapPCM(original)
        for buf in UnsafeMutableAudioBufferListPointer(original.mutableAudioBufferList) {
            memset(buf.mData!, 0, Int(buf.mDataByteSize))
        }
        for buf in UnsafeMutableAudioBufferListPointer(retained.mutableAudioBufferList) {
            guard Data(bytes: buf.mData!, count: Int(buf.mDataByteSize)).allSatisfy({ $0 == 42 }) else {
                throw Failure(message: "Captured audio corrupted before saving")
            }
        }
    }
    // 実際の録音と同じ保存処理へ左右別の波形を渡し、長さ・配置・波形を検証。
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    let pcmURL = root.appendingPathComponent("native-test.caf")
    let pcm = try PCMRecording(url: pcmURL, format: format)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960)!
    buffer.frameLength = 960
    for block in 0..<100 {
        for channel in 0..<2 {
            for frame in 0..<960 {
                let t = Double(block * 960 + frame) / 48000
                buffer.floatChannelData![channel][frame] = Float(0.5 * sin(2 * Double.pi * Double(440 * (channel + 1)) * t))
            }
        }
        try pcm.append(buffer, sampleTime: Int64(block * 960))
    }
    pcm.close()
    let art = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
                              bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                              isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 24, bitsPerPixel: 24)!
    memset(art.bitmapData!, 127, 8 * 24)
    let png = art.representation(using:.png,properties:[:])!
    let artData = try Cover.jpeg(png).bytes
    let nativeALAC = root.appendingPathComponent("native-test.m4a")
    do {
        try encode(ffmpeg, raw: pcmURL, destination: nativeALAC, title: "Timeout", artist: "", album: "", number: 1,
                   log: root.appendingPathComponent("timeout.log"), checkLog: root.appendingPathComponent("timeout-check.log"), timeout: 0)
        throw Failure(message: "Expired recording accepted")
    } catch let error as ImportProcessError where error.timedOut {
        guard fm.fileExists(atPath: pcmURL.path), !fm.fileExists(atPath: nativeALAC.path) else {
            throw Failure(message: "Invalid expired recording state")
        }
    }
    try encode(ffmpeg, raw: pcmURL, destination: nativeALAC, title: "PCM検証", artist: "Test", album: "Test", number: 1, discNumber: 2, originalTrack: 3,
               artwork: png, log: root.appendingPathComponent("native-encode.log"),
               checkLog: root.appendingPathComponent("native-check.log"))
    let metadataLog = root.appendingPathComponent("album-metadata.log")
    try runFFmpeg(ffmpeg, ["-i", nativeALAC.path, "-map", "0:a:0", "-f", "null", "-"], log: metadataLog)
    let metadataText = try String(contentsOf: metadataLog, encoding: .utf8)
    guard metadataText.range(of: #"track\s*:\s*3"#, options: .regularExpression) != nil,
          metadataText.range(of: #"disc\s*:\s*2"#, options: .regularExpression) != nil else {
        throw Failure(message: "Original disc and track not preserved")
    }
    let recoveredArt = root.appendingPathComponent("recovered-cover.jpg")
    try runFFmpeg(ffmpeg, ["-n", "-i", nativeALAC.path, "-map", "0:v:0", "-c:v", "copy", "-frames:v", "1", recoveredArt.path],
                  log: root.appendingPathComponent("artwork-check.log"))
    guard try Data(contentsOf: recoveredArt) == artData else {
        throw Failure(message: "Embedded artwork mismatch")
    }
    for url in [pcmURL, nativeALAC] {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) }
        catch { throw Failure(message: "Read fixture \(url.lastPathComponent): \(error.localizedDescription)") }
        guard file.length == 96000, file.processingFormat.sampleRate == 48000,
              file.processingFormat.channelCount == 2 else { throw Failure(message: "Wrong recording length or PCM layout") }
        let decodedURL = root.appendingPathComponent(url.lastPathComponent + ".f32")
        try runFFmpeg(ffmpeg, ["-n", "-i", url.path, "-map", "0:a:0", "-c:a", "pcm_f32le", "-f", "f32le", decodedURL.path],
                      log: root.appendingPathComponent(url.lastPathComponent + "-decode.log"))
        let decoded = try Data(contentsOf: decodedURL)
        guard decoded.count == 96000 * 2 * 4 else { throw Failure(message: "PCM sample count changed") }
        try decoded.withUnsafeBytes { bytes in
            for channel in 0..<2 {
                for frame in 0..<96000 {
                    let expected = Float(0.5 * sin(2 * Double.pi * Double(440 * (channel + 1)) * Double(frame) / 48000))
                    let bits = bytes.loadUnaligned(fromByteOffset: (frame * 2 + channel) * 4, as: UInt32.self).littleEndian
                    guard abs(Float(bitPattern: bits) - expected) < 0.000001 else {
                        throw Failure(message: "PCM channel or waveform mismatch")
                    }
                }
            }
        }
    }
    let broken = try PCMRecording(url: root.appendingPathComponent("gap-test.caf"), format: format)
    try broken.append(buffer, sampleTime: 0)
    var gapDetected = false
    do { try broken.append(buffer, sampleTime: 1920) }
    catch { gapDetected = (error as? Failure)?.eventCode == "capture.gap" }
    broken.close()
    guard gapDetected else { throw Failure(message: "Missing audio gap detection") }
    try DirectCapture.testTimeline(in: root)
    print("PASS PCM to ALAC, duration and separate channel waveforms")
    for (index, source) in ["sine=frequency=440:sample_rate=48000", "anullsrc=r=48000:cl=stereo"].enumerated() {
        let raw = root.appendingPathComponent("\(index).wav")
        let capture = try Capture(ffmpeg: ffmpeg, inputArguments: ["-re", "-f", "lavfi", "-i", source],
            raw: raw, log: root.appendingPathComponent("\(index)-capture.log"),
            progress: root.appendingPathComponent("\(index)-progress.txt"), sampleRate: 48000, safetySeconds: 10)
        defer { _ = capture.stop() }
        try capture.ready(); try wait(0.4)
        guard capture.stop() == 0 else { throw Failure(message: "Recording process did not finish correctly") }
        let encoded = root.appendingPathComponent("00\(index + 1) 日本語.m4a")
        do {
            try encode(ffmpeg, raw: raw, destination: encoded, title: "日本語", artist: "Test", album: "Test", number: 1,
                       log: root.appendingPathComponent("encode.log"), checkLog: root.appendingPathComponent("\(index)-check.log"))
        } catch let error as Failure where index == 1 && error.eventCode == "capture.silent" {
            continue
        }
        guard index == 0 else { throw Failure(message: "Silence check failed") }
        try runFFmpeg(ffmpeg, ["-i", encoded.path, "-f", "null", "-"], log: root.appendingPathComponent("decode.log"))
        let probe = URL(fileURLWithPath:ffmpeg).deletingLastPathComponent().appendingPathComponent("ffprobe")
        let data = try ImportProcesses.output(probe,["-v","error","-select_streams","a:0","-show_entries",
            "stream=codec_name:format_tags=title","-of","json",encoded.path],timeout:10)
        let info = try JSONSerialization.jsonObject(with:data) as? EventFields
        guard (info?["streams"] as? [EventFields])?.first?["codec_name"] as? String == "alac",
              ((info?["format"] as? EventFields)?["tags"] as? EventFields)?["title"] as? String == "日本語" else { throw Failure(message: "ALAC title mismatch") }
        try testRecordingPublication(encoded, root: root)
    }
    guard safeTitle("A/曲:名前") == "A_曲_名前", safeTitle(String(repeating: "日", count: 200)).utf8.count <= 180 else {
        throw Failure(message: "Filename handling failed")
    }
    print("PASS recording startup, completion, silence and ALAC checks")
}
// The catalog test path substitutes only the Apple Event replies and the audio.
// A separate reply file models edits made after the playlist was selected.
func fixtureStart(_ song: Song, number: String, catalog: URL) throws -> PlaybackBounds {
    let file = catalog.appendingPathComponent("playback-\(number).json")
    let reply: [String: Any]
    if try entryInfo(file) != nil {
        guard let fields = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else {
            throw Failure(message: "Invalid simulated playback data")
        }
        reply = fields
    } else {
        reply = ["seconds": song.planned.total, "start": song.planned.start, "stop": song.planned.end]
    }
    let track = try MusicControl.object("cTrk", form: "indx", selector: NSAppleEventDescriptor(int32: 1))
    let music = MusicControl(sender: { suite, command, parameters in
        if suite == "hook", command == "Stop" { return .null() }
        if suite == "hook", command == "Play" { report("TEST Play \(number)"); return .null() }
        guard suite == "core", command == "getd", let ref = parameters.first(where: { $0.0 == "----" })?.1 else {
            throw Failure(message: "Unexpected simulated playback operation")
        }
        if ref.forKeyword(fourCC("form"))?.enumCodeValue == fourCC("test") { return track }
        let key: String
        switch ref.forKeyword(fourCC("seld"))?.typeCodeValue {
        case fourCC("pPIS"): return NSAppleEventDescriptor(string: song.id)
        case fourCC("pDur"): key = "seconds"
        case fourCC("pStr"): key = "start"
        case fourCC("pStp"): key = "stop"
        default: throw Failure(message: "Unexpected simulated playback query")
        }
        if let text = reply[key] as? String { return NSAppleEventDescriptor(string: text) }
        guard let value = reply[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return .null() }
        return NSAppleEventDescriptor(double: value.doubleValue)
    })
    return try music.start(song.id, planned: song.planned)
}

// Human diagnostics only. Count a take only after publication and checkpointing,
// and previous takes only after resume verification. Never infer success from a file name.
final class RecordingOutcome {
    var targets = [Int]()
    var width = 3
    var skipped = 0
    var samples = false
    var layout: RecordingLayout?
    var journalReady = false
    var verified = Set<Int>()
    var saved = Set<Int>()
    var stoppedTrack: Song?
    var uncertain = false

    func explain(_ error: Error, cancelled: Bool) {
        func number(_ n: Int) -> String { String(format: "%0*d", width, n) }
        let status = cancelled ? "ABORT" : "ERROR"
        if let song = stoppedTrack {
            report(trackMessage(number(song.ordinal), uncertain ? "UNCONFIRMED" : (cancelled ? "INTERRUPTED" : "FAILED"), song.title, error.localizedDescription))
        } else {
            report("\(status) (\(clean(error.localizedDescription)))")
        }
        TrackResults.stoppedRecording(targets: targets, width: width, saved: saved, verified: verified,
            skipped: skipped, stopped: stoppedTrack?.ordinal, cancelled: cancelled, uncertain: uncertain,
            samples: samples, details: layout.map { clean($0.details.path) },
            session: journalReady ? layout.map { clean($0.journal.path) } : nil, report: { report($0) })
    }
}

func run(_ outcome: RecordingOutcome) throws {
    ImportProcesses.interrupted = { cancellation.requested }
    guard CommandLine.arguments.count >= 2 else { throw Failure(message: "Missing FFmpeg path.") }
    let ffmpeg = CommandLine.arguments[1]
    var args = Array(CommandLine.arguments.dropFirst(2))
    if args.first == "--events" {
        args.removeFirst()
        let op = args.contains("--dry-run") ? "plan" : args.contains("--resume") ? "resume" :
            (args.contains("--test") || args.contains("--seconds")) ? "test":"record"
        Events.start("record",op)
        guard !args.contains(where: { ["--list","--self-test","--self-test-flat-output"].contains($0) }) else {
            throw Failure(message:"Choose tracks to record.",exitCode:2)
        }
    }
    let stream = Events.active
    guard !args.contains("-h") else {
        throw Failure(message: "Put -h first. Use ./-h for an output folder named -h.", exitCode: 2)
    }
    if args.first == "--self-test-flat-output" {
        args.removeFirst()
        guard let path = args.first else { throw Failure(message: "Specify synthetic ALAC.") }
        let options = try Options(Array(args.dropFirst()))
        let folder = URL(fileURLWithPath: options.output, isDirectory: true)
        let filename = "002 Second.m4a"
        let source = URL(fileURLWithPath: path).deletingLastPathComponent()
        let tracks = ["First","Second","Third"].enumerated().map { index, title in
            Track(title: title, id: String(index + 1), protected: index == 1, song: true,
                  location: source.appendingPathComponent(title + ".m4a"))
        }
        let playlist = options.seconds == nil ? try PlaylistOutput(id: "Fixture", name: "Fixture", tracks: tracks, output: folder) : nil
        if options.dryRun { try playlist?.preview(); print("002 PENDING Second"); return }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try requireFreeRecordingName(folder.appendingPathComponent(filename))
        let layout = try RecordingLayout.create(in: folder)
        try layout.prepareWorkspace()
        defer { layout.cleanEmptyWorkspace() }
        let file = layout.workspace.appendingPathComponent(filename)
        try fm.copyItem(at: URL(fileURLWithPath: path), to: file)
        try playlist?.begin()
        _ = try playlist?.compilation.apply(file,ext:"m4a",ordinal:2)
        let pending = try pendingRecording(file, number: "002", layout: layout, verifiedRange: nil)
        var session = RecordingSession(playlistID: "Fixture", sourceKind: "playlist", tracks: [], ordinals: [2],
                                       destination: layout.destination, sidecars: layout.sidecars, pending: pending)
        var previous: Data?
        try layout.save(session, previous: &previous)
        try publishRecording(pending, expectedName: filename, layout: layout)
        session.finished["002"] = pending.file
        session.pending = nil
        session.rows.append(["002", "RECORD", "Second", filename, "", "fixture", "0", "0"])
        try layout.save(session, previous: &previous)
        try runFFmpeg(ffmpeg, ["-v", "error", "-xerror", "-i", folder.appendingPathComponent(filename).path, "-f", "null", "-"],
                      log: layout.workspace.appendingPathComponent("logs/002-resume-check.log"))
        try layout.collectDetails()
        playlist?.completed("002", filename: filename, sha256: pending.file.sha256)
        try playlist?.finish()
        return
    }
    let catalog = try takeFixtureDirectory(&args)
    var options = try Options(args)
    if catalog != nil && options.selfTest { throw Failure(message: "Devices unavailable with synthetic input.") }
    var loadedSession: RecordingSession?
    var resumeLayout: RecordingLayout?
    var loadedBytes: Data?
    if let path = options.resume {
        let input = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        do {
            let journal = input
            guard try entryInfo(journal).map({ $0.st_mode & S_IFMT == S_IFREG }) == true else {
                throw Failure(message: "Session file missing.")
            }
            let bytes = try Data(contentsOf: journal)
            let session = try JSONDecoder().decode(RecordingSession.self, from: bytes)
            loadedSession = session
            loadedBytes = bytes
        } catch { throw Failure(message: "Cannot read session. Check the JSON file. \(error.localizedDescription)") }
        resumeLayout = try RecordingLayout.resume(at: input, session: loadedSession!)
        options.id = loadedSession!.playlistID
        guard let rawKind = loadedSession!.sourceKind, let savedKind = CollectionKind(rawValue: rawKind) else { throw Failure(message: "Unknown recording source kind. Use a different empty output folder.") }
        options.kind = savedKind
    }
    if options.selfTest { try selfTest(ffmpeg); return }
    stream?.progress("library")
    let collections = try loadCollections(fixture: catalog)
    let choice = try chooseCollection(collections, kind: options.kind, id: options.id, name: options.name, interactive: stream == nil && isatty(STDIN_FILENO) != 0)
    let (selected, items) = try choice.resolved(in: collections)
    try stream?.selection(selected,items)
    let resolver = MediaProtectionResolver()
    let songs = try items.enumerated().map { index, track in
        stream?.progress("inspect",index,items.count,"tracks")
        let protection = try resolver.resolve(libraryProtected: track.protected, location: track.song ? track.location : nil)
        return Song(ordinal: index + 1, title: track.title, id: track.id,
                    artist: track.mediaItem?.artist?.name ?? "", album: track.mediaItem?.album.title ?? "",
                    planned: PlaybackBounds(track), musical: track.song, mediaItem: track.mediaItem, protection: protection,
                    originalDisc: selected.kind == .album ? track.originalDisc : 0,
                    originalTrack: selected.kind == .album ? track.originalTrack : 0)
    }
    stream?.progress("inspect",items.count,items.count,"tracks")
    if let loadedSession {
        stream?.progress("resume_check",0,nil,"tracks")
        do { try validateSession(loadedSession, songs: songs) }
        catch { stream?.reason = "resume.mismatch"; throw error }
    }
    let chosen = loadedSession.map { state in state.ordinals.map { songs[$0 - 1] } }
        ?? plannedSongs(songs, from: options.from, limit: options.limit)
    guard !chosen.isEmpty else { throw Failure(message: "No tracks in range.") }
    let width = max(3, String(songs.count).count)
    func prefix(_ s: Song) -> String { String(format: "%0*d", width, s.ordinal) }
    let recordableCount = chosen.filter { $0.recordingSkipReason == nil }.count
    report("INFO \(selected.kind.label): \(selected.name) / checked \(chosen.count) / DRM recordings planned \(recordableCount)")
    if UIMessage.verbose && stream == nil {
        for song in chosen {
            report("INFO [\(prefix(song))] ID \(clean(song.id)) / \(song.planned)")
        }
    }
    if let stream {
        stream.summary["recordable"] = recordableCount
        stream.summary["remaining"] = recordableCount
        stream.summary["sample_seconds"] = options.seconds
        stream.summary["resume"] = loadedSession != nil
        for song in chosen {
            try cancellation.check()
            let eligible = song.recordingSkipReason == nil
            let action = !eligible ? "skip" : options.seconds == nil ? "record":"sample"
            stream.trackPlan(song.ordinal,song.id,song.title,action,eligible ? "audio.protected":"record.ineligible")
            if !eligible && !options.dryRun { stream.item(song.ordinal,"skipped","record.ineligible",["occurrence":stream.occurrence(song.ordinal)]) }
        }
    }
    let requested = URL(fileURLWithPath: (options.output as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
    let parent: URL
    if let resumeLayout { parent = resumeLayout.audio }
    else if options.grouped {
        parent = try collectionFolder(parent: requested, selected: selected, candidates: collections,
                                      create: !options.dryRun && recordableCount > 0)
    } else { parent = requested }
    var playlist: PlaylistOutput?
    if selected.kind == .playlist {
        if let session = loadedSession, session.playlistSignature == nil ||
            (session.compilation == nil && (session.pending != nil || session.finished.values.contains(where:{ !$0.sample }))) {
            throw Failure(message:"Legacy session. Choose a new destination.")
        } else {
            playlist = try PlaylistOutput(id: selected.id, name: selected.name, tracks: items, output: parent)
            if let saved = loadedSession?.playlistSignature, saved != playlist?.signature {
                stream?.reason = "resume.mismatch"
                throw Failure(message: "Playlist differs from session. Check order, bounds and files. If unresolved, start in a different folder.")
            }
            for song in chosen {
                if let reason = song.recordingSkipReason { playlist?.omit(prefix(song), reason: "EXCLUDED " + reason) }
            }
        }
    }
    // Use the same read-only checks for planning and, under both locks,
    // immediately before begin can persist a new compilation.
    var validate: PlaylistOutput.Validation?
    if let session = loadedSession, let layout = resumeLayout, let bytes = loadedBytes {
        let eligible = chosen.filter { $0.recordingSkipReason == nil }
        let numbers = Set(eligible.map(prefix))
        guard Set(session.finished.keys).isSubset(of: numbers),
              session.pending.map({ numbers.contains($0.number) && session.finished[$0.number]?.sample != false }) ?? true else {
            throw Failure(message: "Pending recording does not match session.", eventCode: "resume.mismatch")
        }
        // A sample does not establish album ownership. A recording journal
        // alone cannot restore the exporter's part of the shared manifest.
        let sampleOnly = session.pending == nil && session.finished.values.allSatisfy(\.sample)
            && (!session.finished.isEmpty || session.compilation == nil)
        validate = { saved, completed in
            try layout.destination.verify(layout.audio)
            guard let info = try entryInfo(layout.journal), info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  try Data(contentsOf: layout.journal) == bytes else {
                throw Failure(message: "Session changed. Retry --resume.", eventCode: "resume.mismatch")
            }
            if session.playlistSignature != nil {
                guard sampleOnly || (saved != nil && saved == session.compilation) else {
                    throw Failure(message: "Cannot verify the original album details. Restore the original .playlist-\(session.playlistID).json or start a new recording in another empty folder.", eventCode: "resume.mismatch")
                }
            }
            var recovered = Set<String>()
            for song in eligible {
                try cancellation.check()
                let number = prefix(song), name = "\(number) \(safeTitle(song.title)).m4a"
                let file: FinishedRecording
                var staged: URL?
                if let pending = session.pending, pending.number == number {
                    file = pending.file
                    try file.verifyRange(for: song, required: session.playlistSignature != nil)
                    staged = try checkPendingRecording(pending, expectedName: name, layout: layout)
                } else if let done = session.finished[number], !done.sample {
                    file = done
                    try file.verifyRange(for: song, required: session.playlistSignature != nil)
                    try verifyFinished(done, expectedName: name, output: layout.audio)
                } else {
                    try requireFreeRecordingName(layout.audio.appendingPathComponent(name))
                    continue
                }
                // A crash may have left the playlist one checkpoint behind.
                // Never replace an existing, conflicting receipt on resume.
                if let entry = completed[number] {
                    guard entry.filename == name, entry.sha256 == file.sha256 else {
                        throw Failure(message: "Completed recording missing or changed. \(name)", eventCode: "resume.mismatch")
                    }
                } else if let saved {
                    // A session hash authenticates bytes, not the tags written
                    // by an older recorder. Check either side of publication.
                    try saved.verifyRecording(staged ?? layout.audio.appendingPathComponent(name), ordinal: song.ordinal)
                    if staged == nil { recovered.insert(name) }
                }
            }
            try playlist?.checkUnclaimedAudio(completed, accountedFor: recovered)
        }
    } else if let playlist, options.seconds == nil, recordableCount > 0 {
        validate = { _, completed in
            try playlist.checkUnclaimedAudio(completed)
        }
    }
    if options.dryRun {
        if options.seconds == nil {
            if let playlist { try playlist.preview(validate: validate) }
            else { try validate?(nil, [:]) }
        }
        var matched = 0
        for song in chosen {
            try cancellation.check()
            var reason = song.recordingSkipReason
            var code = reason == nil ? "audio.protected":"record.ineligible"
            if let done = loadedSession?.finished[prefix(song)], !done.sample {
                matched += 1
                stream?.summary["matched"] = matched
                stream?.summary["remaining"] = recordableCount - matched
                code = "resume.matched"
                reason = "Completed recording (checked against session)"
            } else if loadedSession?.pending?.number == prefix(song) {
                code = "resume.pending"
                reason = "Recorded (save resumes on execution)"
            }
            if let stream {
                stream.item(song.ordinal,reason == nil ? "planned":"skipped",code,["occurrence":stream.occurrence(song.ordinal)])
                continue
            }
            let status = code == "resume.matched" ? "VERIFIED" : code == "record.ineligible" ? "EXCLUDED" : "PENDING"
            print("\(prefix(song)) \(status) \(clean(song.title))" + (reason.map { " (" + clean($0) + ")" } ?? ""))
        }
        stream?.summary["remaining"] = recordableCount - matched
        stream?.summary["matched"] = matched
        if stream == nil { report(TrackResults(verified: matched, excluded: chosen.count-recordableCount, pending: recordableCount-matched).summary) }
        return
    }
    if recordableCount == 0 {
        if options.seconds == nil { try playlist?.finish() }
        if stream == nil {
            if !UIMessage.quiet {
                for song in chosen {
                    report(trackMessage(prefix(song), "EXCLUDED", song.title, song.recordingSkipReason ?? ""))
                }
            }
            report(TrackResults(excluded: chosen.count).summary)
        }
        report("INFO No DRM tracks in range. Nothing to record.")
        return
    }
    outcome.targets = chosen.filter { $0.recordingSkipReason == nil }.map(\.ordinal)
    outcome.skipped = chosen.count - recordableCount
    outcome.width = width
    outcome.samples = options.seconds != nil
    let recordingLock = try acquireRecordingLock(catalog: catalog)
    defer { recordingLock.release() }
    var summary = ""
    try withPlaylist(options.seconds == nil ? playlist : nil, validate: validate) {
        summary = try recordSelection(ffmpeg: ffmpeg, options: options, catalog: catalog, selected: selected, items: items,
                                      songs: songs, chosen: chosen, parent: parent, resumeLayout: resumeLayout,
                                      loadedBytes: loadedBytes, loadedSession: loadedSession, playlist: playlist, outcome: outcome)
    }
    try cancellation.check()
    report(summary)
}

func acquireRecordingLock(catalog: URL?) throws -> RecordingLock {
    let lockDirectory = catalog ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/boombox-tools")
    if catalog == nil {
        var info = stat()
        guard (mkdir(lockDirectory.path, 0o700) == 0 || errno == EEXIST),
              lstat(lockDirectory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else {
            throw Failure(message: "Unsafe recording lock directory.")
        }
    }
    return try RecordingLock(path: lockDirectory.appendingPathComponent("recording.lock").path)
}

func recordSelection(ffmpeg: String, options: Options, catalog: URL?, selected: MusicCollection, items: [Track],
                     songs: [Song], chosen: [Song], parent: URL, resumeLayout: RecordingLayout?,
                     loadedBytes: Data?, loadedSession: RecordingSession?, playlist: PlaylistOutput?,
                     outcome: RecordingOutcome) throws -> String {
    var loadedBytes = loadedBytes
    let width = max(3, String(songs.count).count)
    func prefix(_ s: Song) -> String { String(format: "%0*d", width, s.ordinal) }
    report("INFO Direct Music capture. System input and output remain unchanged.")
    let music = MusicControl(playlistID: selected.kind == .playlist ? selected.id : nil)
    try checkOutputVolume(parent)
    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
    if resumeLayout == nil && options.seconds == nil {
        for song in chosen where song.recordingSkipReason == nil {
            try requireFreeRecordingName(parent.appendingPathComponent("\(prefix(song)) \(safeTitle(song.title)).m4a"))
        }
    }
    let layout = try resumeLayout ?? RecordingLayout.create(in: parent)
    outcome.layout = layout
    let output = layout.workspace
    try layout.prepareWorkspace()
    defer {
        do { try layout.collectDetails() }
        catch { report("ERROR Cannot collect detailed logs. \(error.localizedDescription)") }
        layout.cleanEmptyWorkspace()
    }
    try layout.collectDetails()  // retain diagnostics left by an abrupt interruption
    let savedAudio = options.seconds == nil ? layout.audio : output
    report("INFO Destination \(savedAudio.path)")
    report("INFO Log \(layout.log.path)")
    report("INFO Path for --resume \(layout.journal.path)")
    report("INFO Input: Music only / ALAC .m4a")
    var session = loadedSession ?? RecordingSession(playlistID: selected.id, sourceKind: selected.kind.rawValue, playlistSignature: playlist?.signature, tracks: songs.map(ResumeTrack.init), ordinals: chosen.map { $0.ordinal }, destination: layout.destination, sidecars: layout.sidecars)
    if options.seconds == nil { session.compilation = playlist?.compilation }
    let stream = Events.active
    stream?.summary["session_version"] = session.version
    let targetCount = chosen.filter { $0.recordingSkipReason == nil }.count
    var completed = 0, matched = 0
    func confirmed(_ song: Song, _ file: FinishedRecording, resumed: Bool) {
        if resumed { outcome.verified.insert(song.ordinal) }
        else { outcome.saved.insert(song.ordinal) }
        guard let stream else { return }
        let n = song.ordinal
        let key = stream.occurrence(n)
        stream.saved(n,layout.audio.appendingPathComponent(file.filename).path,occurrence:key,digest:file.sha256)
        stream.item(n,resumed ? "matched":"saved",resumed ? "resume.matched":"record.saved",["occurrence":key])
        completed += 1
        stream.summary["remaining"] = targetCount - completed
        if resumed {
            matched += 1
            stream.summary["matched"] = matched
            stream.progress("resume_check",matched,nil,"tracks")
        } else {
            stream.progress("record",completed-matched,targetCount-matched,"tracks")
        }
    }
    var rows = session.rows
    func saveLog() throws {
        session.rows = rows
        do { try layout.save(session, previous: &loadedBytes) }
        catch { outcome.uncertain = true; throw error }
        outcome.journalReady = true
        if let stream, stream.summary["session"] == nil {
            stream.summary["session"] = layout.journal.path
            stream.effects.append(["kind":"session","path":layout.journal.path,"version":session.version])
        }
        do { try layout.collectDetails() }
        catch { outcome.uncertain = true; throw error }
    }
    func finishPending(_ pending: PendingRecording, song: Song) throws {
        let number = prefix(song), filename = "\(number) \(safeTitle(song.title)).m4a"
        try pending.file.verifyRange(for: song, required: session.playlistSignature != nil)
        try cancellation.check()
        try publishRecording(pending, expectedName: filename, layout: layout)
        session.finished[number] = pending.file
        session.pending = nil
        rows.append([number, "RECORD", song.title, filename, "", song.id, String(song.originalDisc), String(song.originalTrack)])
        try saveLog()
        playlist?.completed(number, filename: filename, sha256: pending.file.sha256, inode: pending.inode)
    }
    if let pending = session.pending {
        guard let song = chosen.first(where: { prefix($0) == pending.number && $0.recordingSkipReason == nil }) else {
            throw Failure(message: "Pending recording does not match session.")
        }
        try finishPending(pending, song: song)
    }
    // Verify completed files and reject colliding output names before touching playback.
    for song in chosen where song.recordingSkipReason == nil {
        try cancellation.check()
        let number = prefix(song), filename = "\(number) \(safeTitle(song.title)).m4a"
        if let done = session.finished[number], !done.sample {
            try verifyFinished(done, expectedName: filename, output: layout.audio)
            try runFFmpeg(ffmpeg, ["-v", "error", "-xerror", "-i", layout.audio.appendingPathComponent(filename).path,
                "-map", "0:a:0", "-f", "null", "-"], log: output.appendingPathComponent("logs/\(number)-resume-check.log"))
            playlist?.completed(number, filename: filename, sha256: done.sha256)
            confirmed(song,done,resumed:true)
        } else if resumeLayout != nil && options.seconds == nil {
            try requireFreeRecordingName(layout.audio.appendingPathComponent(filename))
        }
    }
    if loadedSession != nil { stream?.progress("resume_check",matched,matched,"tracks") }
    if options.seconds == nil { stream?.progress("record",0,targetCount-matched,"tracks") }
    try saveLog()
    if loadedSession != nil && chosen.allSatisfy({ $0.recordingSkipReason != nil || session.finished[prefix($0)]?.sample == false }) {
        if stream == nil && !UIMessage.quiet {
            for song in chosen {
                report(trackMessage(prefix(song), song.recordingSkipReason == nil ? "VERIFIED" : "EXCLUDED",
                                    song.title, song.recordingSkipReason ?? "completed recording verified"))
            }
        }
        return TrackResults(verified: outcome.verified.count, excluded: outcome.skipped).summary + "\nINFO All tracks complete. Nothing recorded."
    }
    try withRecordingSettings(music: catalog == nil ? music : nil) {
        let awake = Process()
        awake.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        awake.arguments = ["-i", "-w", "\(getpid())"]
        awake.standardInput = FileHandle.nullDevice; awake.standardOutput = FileHandle.nullDevice; awake.standardError = FileHandle.nullDevice
        try? awake.run()
        defer { if awake.isRunning { awake.terminate() } }
        for song in chosen {
            let number = prefix(song)
            // Planning and resume verification already finalized these items.
            // A stop between items belongs to the run, never to the next song.
            try cancellation.check()
            if let reason = song.recordingSkipReason {
                if !UIMessage.quiet { report("\(number) EXCLUDED \(clean(song.title)) (\(clean(reason)))") }
                rows.append([number, "SKIP", song.title, "", reason, song.id, String(song.originalDisc), String(song.originalTrack)])
                try saveLog(); continue
            }
            if let done = session.finished[number], !done.sample {
                if !UIMessage.quiet { report("\(number) VERIFIED \(clean(song.title)) (completed recording verified)") }
                continue
            }
            do {
                stream?.current = song.ordinal
                defer { stream?.current = nil }
                if loadedSession != nil { try recoverRecordingFiles(output: output, number: number, title: song.title) }
                if !UIMessage.quiet { report("\(number) START \(clean(song.title))"); fflush(stdout) }
                let filename = "\(number) \(safeTitle(song.title)).m4a"
                let staged = output.appendingPathComponent(filename)
                let verified: PlaybackBounds
                if let seconds = options.seconds { stream?.progress("sample",0,Int(exactly:seconds.rounded(.up)),"seconds") }
                if let catalog {
                    verified = try fixtureStart(song, number: number, catalog: catalog)
                    guard let sample = items[song.ordinal - 1].location else { throw Failure(message: "Missing synthetic audio.") }
                    if sample.pathExtension.lowercased() == "caf" {
                        let raw = output.appendingPathComponent("raw/\(number).caf")
                        try fm.copyItem(at: sample, to: raw)
                        try finishCapture(song, prefix: number, ffmpeg: ffmpeg, output: output, raw: raw)
                    } else {
                        try fm.copyItem(at: sample, to: staged)
                    }
                } else {
                    verified = try recordSong(song, prefix: number, ffmpeg: ffmpeg,
                                              music: music, output: output, testSeconds: options.seconds)
                }
                try cancellation.check()
                if options.seconds == nil {
                    _ = try playlist?.compilation.apply(staged,ext:"m4a",ordinal:song.ordinal)
                    let pending = try pendingRecording(staged, number: number, layout: layout, verifiedRange: verified)
                    session.pending = pending
                    try saveLog()
                    try finishPending(pending, song: song)
                    confirmed(song,pending.file,resumed:false)
                } else {
                    rows.append([number, options.seconds == nil ? "RECORD" : "SAMPLE", song.title, filename, "", song.id, String(song.originalDisc), String(song.originalTrack)])
                    session.finished[number] = FinishedRecording(filename: filename, sha256: try recordingDigest(staged),
                        sample: options.seconds != nil, verifiedRange: options.seconds == nil ? verified : nil)
                    try saveLog()
                    outcome.saved.insert(song.ordinal)
                    stream?.saved(song.ordinal,staged.path,verified:false,kind:"sample")
                    stream?.item(song.ordinal,"sample","record.sample")
                }
                if !UIMessage.quiet { report("\(number) \(outcome.samples ? "SAMPLE" : "SAVED") \(filename)") }
            } catch {
                let stopped = cancellation.requested
                let cause = stopped ? "record.interrupted" : (error as? Failure)?.eventCode ?? "record.failed"
                if let stream {
                    stream.item(song.ordinal,stopped ? "cancelled":"failed",cause,["occurrence":stream.occurrence(song.ordinal)])
                    if !stopped {
                        stream.reason = "record.failed"
                        stream.issue(cause,error.localizedDescription,song.ordinal)
                    }
                }
                let status = stopped ? "ABORT" : "ERROR"
                playlist?.omit(number, reason: stopped ? "INTERRUPTED" : "FAILED")
                outcome.stoppedTrack = song
                if session.pending != nil { outcome.uncertain = true }
                if stream != nil { report(trackMessage(number, status, song.title, error.localizedDescription)) }
                rows.append([number, status, song.title, "", error.localizedDescription, song.id, String(song.originalDisc), String(song.originalTrack)])
                do { try saveLog() }
                catch { report("ERROR (Cannot save recording log \(clean(error.localizedDescription)))") }
                throw error
            }
        }
    }
    return TrackResults(saved: outcome.saved.count, verified: outcome.verified.count, excluded: outcome.skipped, sample: outcome.samples).summary + "\nINFO Destination \(savedAudio.path)"
}
let outcome = RecordingOutcome()
do { try run(outcome); try Events.active?.complete() }
catch {
    if let e = Events.active {
        let rc = cancellation.signalNumber.map { 128 + $0 } ?? (error as? Failure)?.exitCode ?? 1
        if e.reason == nil { e.reason = (error as? Failure)?.eventCode }
        e.fail(error,rc)
        exit(rc)
    }
    outcome.explain(error, cancelled: cancellation.requested)
    exit(cancellation.requested ? 130 : ((error as? Failure)?.exitCode ?? 1))
}


func testReliability() throws {
    let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("reliability-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let first = try RecordingLock(path: root.appendingPathComponent("lock").path)
    var rejected = false
    do { let second = try RecordingLock(path: root.appendingPathComponent("lock").path); second.release() }
    catch { rejected = true }
    guard rejected else { throw Failure(message: "Concurrent recording accepted") }
    first.release()
    let third = try RecordingLock(path: root.appendingPathComponent("lock").path)
    third.release()
    let songs = [Song(ordinal: 1, title: "A", id: "ABC", artist: "", album: "", planned: PlaybackBounds(total: 1), musical: true, protection: .protected)]
    var state = RecordingSession(playlistID: "P", tracks: songs.map(ResumeTrack.init), ordinals: [1])
    try validateSession(state, songs: songs)
    let albumSong = Song(ordinal: 1, title: "A", id: "ABC", artist: "", album: "X", planned: PlaybackBounds(total: 1), musical: true,
                         protection: .protected, originalDisc: 2, originalTrack: 3)
    let albumState = RecordingSession(playlistID: "ALBUM", sourceKind: "album", tracks: [ResumeTrack(albumSong)], ordinals: [1])
    let albumRestored = try JSONDecoder().decode(RecordingSession.self, from: JSONEncoder().encode(albumState))
    guard albumRestored.sourceKind == "album", albumRestored.tracks[0].discNumber == 2,
          albumRestored.tracks[0].trackNumber == 3 else { throw Failure(message: "Album resume metadata mismatch") }
    try validateSession(albumRestored, songs: [albumSong])
    var mismatch = false
    do { try validateSession(state, songs: [Song(ordinal: 1, title: "B", id: "DEF", artist: "", album: "", planned: PlaybackBounds(total: 1), musical: true)]) }
    catch { mismatch = true }
    guard mismatch else { throw Failure(message: "Playlist change not detected") }
    let file = root.appendingPathComponent("001 A.m4a")
    try Data("fixture".utf8).write(to: file)
    let done = FinishedRecording(filename: file.lastPathComponent, sha256: try recordingDigest(file), sample: false)
    try verifyFinished(done, expectedName: file.lastPathComponent, output: root)
    try Data("changed".utf8).write(to: file)
    var changed = false
    do { try verifyFinished(done, expectedName: file.lastPathComponent, output: root) } catch { changed = true }
    guard changed else { throw Failure(message: "Completed file change not detected") }
    state.finished["001"] = FinishedRecording(filename: file.lastPathComponent, sha256: done.sha256, sample: true)
    let restored = try JSONDecoder().decode(RecordingSession.self, from: JSONEncoder().encode(state))
    guard restored.finished["001"]?.sample == true else { throw Failure(message: "Lost sample recording status") }
    _ = try Options(["--resume", root.path])
    for args in [["--resume", root.path, "name"], ["--resume", root.path, "--test"], ["--resume", root.path, "--output", "x"]] {
        var failed = false
        do { _ = try Options(args) } catch { failed = true }
        guard failed else { throw Failure(message: "Resume conflict not rejected") }
    }
    let artwork = root.appendingPathComponent("raw/001-artwork.png")
    try fm.createDirectory(at: artwork.deletingLastPathComponent(), withIntermediateDirectories: true)
    let imageBytes = Data("previous take".utf8)
    try imageBytes.write(to: artwork, options: .withoutOverwriting)
    try recoverRecordingFiles(output: root, number: "001", title: "A")
    let recovery = root.appendingPathComponent("recovery")
    guard let archive = try fm.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil).first,
          try Data(contentsOf: archive.appendingPathComponent(artwork.lastPathComponent)) == imageBytes else {
        throw Failure(message: "Could not preserve interrupted artwork")
    }
    guard !fm.fileExists(atPath: file.path),
          try fm.contentsOfDirectory(atPath: root.appendingPathComponent("recovery").path).count == 1 else {
        throw Failure(message: "Could not preserve incomplete file")
    }
    print("PASS lock, release, resume and modified track or file detection")
}

func testRecordingPublication(_ source: URL, root: URL) throws {
    let folder = root.appendingPathComponent("flat recordings", isDirectory: true)
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let layout = try RecordingLayout.create(in: folder)
    let filename = "002 Second.m4a", expected = try recordingDigest(source)
    let file = folder.appendingPathComponent(filename), staged = layout.workspace.appendingPathComponent(filename)
    try fm.copyItem(at: source, to: staged)
    let pending = try pendingRecording(staged, number: "002", layout: layout, verifiedRange: PlaybackBounds(total: 1))
    let state = RecordingSession(playlistID: "P", tracks: [], ordinals: [2], destination: layout.destination, sidecars: layout.sidecars, pending: pending)
    let restored = try JSONDecoder().decode(RecordingSession.self, from: JSONEncoder().encode(state))
    let resumed = try RecordingLayout.resume(at: layout.journal, session: restored)
    guard let retry = restored.pending else { throw Failure(message: "Pending recording recovery failed") }

    func mustReject(_ body: () throws -> Void) throws {
        do { try body() } catch { return }
        throw Failure(message: "Shared destination conflict or change missed")
    }
    try layout.prepareWorkspace()
    var previous: Data?
    try layout.save(state, previous: &previous)
    for unsupported in [1, 2, RecordingSession.currentVersion + 1] {
        var foreign = state
        foreign.version = unsupported
        try mustReject { _ = try RecordingLayout.resume(at: layout.journal, session: foreign) }
    }
    let scratchLog = layout.workspace.appendingPathComponent("logs/002-encode.log")
    try Data("diagnostic fixture".utf8).write(to: scratchLog)
    try layout.collectDetails()
    let id = layout.sidecars.id.uuidString
    let details = folder.appendingPathComponent("record-details-\(id).log")
    guard try String(contentsOf: details, encoding: .utf8).contains("diagnostic fixture"),
          !fm.fileExists(atPath: scratchLog.path) else { throw Failure(message: "Failed to combine track diagnostics") }
    let savedLog = root.appendingPathComponent("original log")
    try fm.moveItem(at: layout.log, to: savedLog)
    let replacement = Data("user file".utf8)
    try replacement.write(to: layout.log)
    try mustReject { try layout.save(state, previous: &previous) }
    guard try Data(contentsOf: layout.log) == replacement else { throw Failure(message: "Existing log overwritten") }
    try fm.removeItem(at: layout.log)
    try fm.moveItem(at: savedLog, to: layout.log)
    let foreign = Data("another track".utf8)
    try foreign.write(to: file)
    try mustReject { try publishRecording(retry, expectedName: filename, layout: resumed) }
    guard try Data(contentsOf: file) == foreign else { throw Failure(message: "Unrelated file modified") }
    try fm.removeItem(at: file)
    try fm.createSymbolicLink(atPath: file.path, withDestinationPath: "missing")
    try mustReject { try publishRecording(retry, expectedName: filename, layout: resumed) }
    guard try fm.destinationOfSymbolicLink(atPath: file.path) == "missing" else { throw Failure(message: "Link modified") }
    try fm.removeItem(at: file)
    try publishRecording(retry, expectedName: filename, layout: resumed)
    try publishRecording(retry, expectedName: filename, layout: resumed) // crash after rename, before journal commit
    guard try recordingDigest(file) == expected, try fm.contentsOfDirectory(atPath: folder.path).filter({ $0.hasSuffix(".m4a") }) == [filename] else {
        throw Failure(message: "Recording missing from destination")
    }
    try fm.moveItem(at: file, to: root.appendingPathComponent("keep-original"))
    try fm.copyItem(at: source, to: file) // same bytes, different owner
    try mustReject { try publishRecording(retry, expectedName: filename, layout: resumed) }
    try recoverRecordingFiles(output: resumed.workspace, number: "002", title: "Second")
    guard try recordingDigest(file) == expected else { throw Failure(message: "Resume moved unrelated audio") }
    try fm.moveItem(at: folder, to: root.appendingPathComponent("original folder"))
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    try mustReject { _ = try RecordingLayout.resume(at: layout.journal, session: restored) }
    print("PASS flat recording output, existing file and link protection, pending recovery")
}
#else
CLI.main()
#endif
