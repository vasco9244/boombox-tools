import Foundation
import CryptoKit
import AppKit
import AVFoundation
import CoreAudio
import AudioToolbox
import iTunesLibrary
import Darwin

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
        throw Failure(message: ui("ログを開けません: \(url.path) [errno=\(code): \(String(cString: strerror(code)))]"),systemCode:code)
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
            throw Failure(message: ui("録音の保存先を参照できません: \(url.path) [errno=\(code): \(String(cString: strerror(code)))]"),systemCode:code)
        }
        guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) else {
            throw Failure(message: ui("録音の保存先がディレクトリではありません: \(url.path)"))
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
                throw Failure(message: ui("録音を開始できません。BlackHoleとマイク許可を確認してください。詳細: \(log.path)"))
            }
            if seconds() >= 0.2 { return }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw Failure(message: ui("BlackHoleから音声データが届きません。詳細: \(log.path)"))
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
        } catch { throw Failure(message: ui("PCMファイルの作成: \(error.localizedDescription)")) }
    }
    func append(_ buffer: AVAudioPCMBuffer, sampleTime: AVAudioFramePosition?) throws {
        guard buffer.format == format else { throw Failure(message: ui("録音中に入力の音声形式が変わりました")) }
        guard let file else { throw Failure(message: ui("録音ファイルは閉じられています")) }
        let count = Int64(buffer.frameLength)
        if let sampleTime, let expectedTime {
            let (delta, overflow) = sampleTime.subtractingReportingOverflow(expectedTime)
            if overflow || !(-2...2).contains(delta) {
                let difference = overflow ? "overflow" : String(delta)
                discontinuity = "gap=\(difference) expected=\(expectedTime) actual=\(sampleTime) block_frames=\(count)"
                throw Failure(message: ui("音声データが不連続です（差: \(difference)サンプル）。録音を中止しました"),eventCode:"capture.gap")
            }
        }
        // A missing timestamp does not mean a missing buffer. Keep the last
        // anchor and account for every written frame until the next timestamp.
        var next: Int64?
        if let start = sampleTime ?? expectedTime {
            let (end, overflow) = start.addingReportingOverflow(count)
            guard !overflow else { throw Failure(message: ui("音声データの時刻が不正です。録音を中止しました")) }
            next = end
        }
        do { try file.write(from: buffer) }
        catch { throw Failure(message: ui("PCMファイルへの書き込み: \(error.localizedDescription)")) }
        if let sampleTime { lastTime = sampleTime } else { untimedFrames += count }
        expectedTime = next
        frames += count
    }
    func close() { file = nil }
}
func deviceUID(_ id: AudioDeviceID) throws -> String {
    var property = address(kAudioDevicePropertyDeviceUID)
    var raw: UnsafeRawPointer?
    var size = UInt32(MemoryLayout<UnsafeRawPointer?>.size)
    let status = AudioObjectGetPropertyData(id, &property, 0, nil, &size, &raw)
    guard status == noErr, let raw else { throw Failure(message: ui("音声機器UIDを取得できません（ID: \(id)、状態: \(status)）")) }
    return Unmanaged<CFString>.fromOpaque(raw).takeRetainedValue() as String
}
func aggregateDeviceUIDs(_ id: AudioDeviceID) throws -> [String] {
    var property = address(kAudioAggregateDevicePropertyFullSubDeviceList)
    guard AudioObjectHasProperty(id, &property) else { return [] }
    var raw: UnsafeRawPointer?
    var size = UInt32(MemoryLayout<UnsafeRawPointer?>.size)
    let status = AudioObjectGetPropertyData(id, &property, 0, nil, &size, &raw)
    guard status == noErr, let raw else { throw Failure(message: ui("複合音声機器の構成を取得できません（ID: \(id)、状態: \(status)）")) }
    return Unmanaged<CFArray>.fromOpaque(raw).takeRetainedValue() as? [String] ?? []
}
func containsOnlyTargetDevice(_ members: [String], target: String) -> Bool {
    !members.isEmpty && members.allSatisfy { $0 == target }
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
        throw Failure(message: ui("入力待機の音声形式がFloat32ではありません"))
    }
    var peak: Float = 0
    for audio in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
        guard let data = audio.mData else { continue }
        let samples = data.assumingMemoryBound(to: Float.self)
        let count = Int(buffer.frameLength) * Int(audio.mNumberChannels)
        for index in 0..<count {
            guard samples[index].isFinite else { throw Failure(message: ui("入力音声に不正なサンプルがあります")) }
            peak = max(peak, abs(samples[index]))
        }
    }
    return peak
}
final class NativeCapture {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var writer: PCMRecording?
    private var failure: String?
    private var tapped = false
    private var stopped = false
    private var lastBufferAt = now()
    private let log: URL
    private let sampleRate: Double
    private var warmup: CaptureWarmup
    private var armed = false
    init(device: Device, raw: URL, log: URL) throws {
        self.log = log
        warmup = CaptureWarmup(sampleRate: Double(device.sampleRate))
        // macOSのエンジン全体の機器は出力側のI/O Unitに指定する。
        // 入力ノードが元の機器の形式を確定する前に、入出力を持つBlackHoleへ接続する。
        guard let outputUnit = engine.outputNode.audioUnit else { throw Failure(message: ui("CoreAudioのI/O Unitを開けません")) }
        var requestedDevice = device.id
        let bindStatus = AudioUnitSetProperty(outputUnit, kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global, 0, &requestedDevice, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard bindStatus == noErr else { throw Failure(message: ui("録音エンジンをBlackHoleに接続できません (\(bindStatus))")) }
        let input = engine.inputNode
        guard let unit = input.audioUnit else { throw Failure(message: ui("CoreAudioの入力を開けません")) }
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global, 0, &deviceID, &size)
        guard status == noErr else { throw Failure(message: ui("録音エンジンの機器を取得できません (\(status))")) }
        let targetUID = try deviceUID(device.id)
        let members = deviceID == device.id ? [] : try aggregateDeviceUIDs(deviceID)
        let identityLog = ui("指定機器ID: \(device.id) / UID: \(targetUID)\nエンジン機器ID: \(deviceID)\n複合機器の構成: \(members)\n")
        try identityLog.write(to: log, atomically: true, encoding: .utf8)
        guard deviceID == device.id || containsOnlyTargetDevice(members, target: targetUID) else {
            throw Failure(message: ui("録音エンジンの入力構成を確認できません。詳細: \(log.path)"))
        }
        let hardwareFormat = input.inputFormat(forBus: 0)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount == 2, hardwareFormat.channelCount == 2 else {
            throw Failure(message: ui("BlackHoleのステレオ形式を取得できません（機器: \(deviceID)、入力: \(hardwareFormat)、録音側: \(format)）"))
        }
        sampleRate = format.sampleRate
        warmup = CaptureWarmup(sampleRate: format.sampleRate)
        writer = try PCMRecording(url: raw, format: format)
        try (identityLog + ui("入力: \(device.name)\n録音方式: CoreAudio / AVAudioEngine\n実際の音声形式: \(format)\n"))
            .write(to: log, atomically: true, encoding: .utf8)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, time in
            guard let self else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            guard !self.stopped, self.failure == nil else { return }
            do {
                if self.armed {
                    try self.writer?.append(buffer, sampleTime: time.isSampleTimeValid ? time.sampleTime : nil)
                } else {
                    self.warmup.observe(frames: Int(buffer.frameLength), peak: try pcmPeak(buffer))
                }
                self.lastBufferAt = now()
            } catch { self.failure = error.localizedDescription }
        }
        tapped = true
        do { try engine.start() }
        catch { _ = stop(); throw Failure(message: ui("CoreAudio録音を開始できません: \(error.localizedDescription)。録音プログラムのマイク許可を確認してください")) }
    }
    func check() throws {
        lock.lock()
        let problem = failure, last = lastBufferAt
        lock.unlock()
        if let problem { throw Failure(message: problem + ui("。詳細: ") + log.path) }
        guard engine.isRunning else { throw Failure(message: ui("CoreAudioの録音が停止しました")) }
        guard now() - last < 5 else { throw Failure(message: ui("BlackHoleの音声データが5秒以上届きません")) }
    }
    func ready() throws {
        let deadline = now() + 25
        while now() < deadline {
            try cancellation.check(); try check()
            lock.lock()
            let settled = warmup.ready
            if settled { armed = true }
            lock.unlock()
            if settled { return }
            try wait(0.05)
        }
        throw Failure(message: ui("再生前の入力が静かになりません。他のアプリの再生音や通知音を止めて再実行してください"))
    }
    @discardableResult func stop() -> Int32 {
        engine.stop()
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
        lock.lock(); defer { lock.unlock() }
        if !stopped {
            stopped = true
            let frames = writer?.frames ?? 0
            writer?.close()
            let summary = ui("再生前に破棄したフレーム数: \(warmup.totalFrames)\n保存フレーム数: \(frames)\n保存時間: \(Double(frames) / sampleRate)秒\n結果: \(failure ?? ui("正常"))\n")
            if let handle = try? FileHandle(forWritingTo: log) {
                _ = try? handle.seekToEnd(); try? handle.write(contentsOf: Data(summary.utf8)); try? handle.close()
            }
        }
        return failure == nil ? 0 : 1
    }
    deinit { _ = stop() }
}

protocol RecordingCapture: AnyObject {
    func ready() throws
    func check() throws
    @discardableResult func stop() -> Int32
}
extension NativeCapture: RecordingCapture {}

func tapPCMBuffer(_ input: UnsafePointer<AudioBufferList>, format: AVAudioFormat) throws -> AVAudioPCMBuffer? {
    let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    guard !list.isEmpty else { return nil }
    let expectedBuffers = format.isInterleaved ? 1 : Int(format.channelCount)
    let channelsPerBuffer = format.isInterleaved ? format.channelCount : 1
    let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
    guard list.count == expectedBuffers, bytesPerFrame > 0 else {
        throw Failure(message: ui("直接録音のチャンネル配置が想定と異なります"))
    }
    var frames: Int?
    for buffer in list {
        guard buffer.mData != nil, buffer.mDataByteSize > 0 else { return nil }
        guard buffer.mNumberChannels == channelsPerBuffer,
              Int(buffer.mDataByteSize) % bytesPerFrame == 0 else {
            throw Failure(message: ui("直接録音の音声データの配置が不正です"))
        }
        let count = Int(buffer.mDataByteSize) / bytesPerFrame
        guard frames == nil || frames == count else { throw Failure(message: ui("左右の音声データの長さが異なります")) }
        frames = count
    }
    guard let result = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else {
        throw Failure(message: ui("直接録音のPCMバッファを作成できません"))
    }
    return result
}

// The callback's memory expires when it returns; retain an independent copy.
func copyTapPCM(_ source: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
    guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
        throw Failure(message: ui("録音バッファを確保できません"))
    }
    copy.frameLength = source.frameLength
    let src = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
    let dst = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
    for index in 0..<src.count {
        guard let input = src[index].mData, let output = dst[index].mData,
              dst[index].mDataByteSize >= src[index].mDataByteSize else {
            throw Failure(message: ui("録音バッファをコピーできません"))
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
            throw Failure(message: ui("Musicの音声プロセスがありません。Musicで一度曲を再生して停止し、再実行してください"))
        }
        return result
    }
    init(raw: URL, log: URL) throws {
        self.log = log
        do {
            let description = try Self.description(processes: [], useBundleID: true)
            try checked(AudioHardwareCreateProcessTap(description, &tap), ui("Music専用音声タップ作成"))
            var asbd = AudioStreamBasicDescription()
            var property = address(kAudioTapPropertyFormat)
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try checked(AudioObjectGetPropertyData(tap, &property, 0, nil, &size, &asbd), ui("音声形式の取得"))
            guard let format = AVAudioFormat(streamDescription: &asbd), format.sampleRate > 0,
                  format.channelCount == 2, format.commonFormat == .pcmFormatFloat32 else {
                throw Failure(message: ui("直接録音のステレオPCM形式を取得できません"))
            }
            self.format = format
            warmup = CaptureWarmup(sampleRate: format.sampleRate)
            writer = try PCMRecording(url: raw, format: format)
            try ui("方式: Core Audio Process Tap\n対象: com.apple.Music\n形式: \(format)\n")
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
            try checked(AudioHardwareCreateAggregateDevice(configuration as CFDictionary, &aggregate), ui("録音用デバイス作成"))
            try checked(AudioDeviceCreateIOProcIDWithBlock(&io, aggregate, queue) { [weak self] _, input, time, _, _ in
                self?.consume(input, time: time.pointee)
            }, ui("音声受信の準備"))
            try checked(AudioDeviceStart(aggregate, io), ui("音声受信開始"))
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
            throw Failure(message: ui("\(operation)に失敗しました (\(status))。システム設定の『プライバシーとセキュリティ』でシステムオーディオ録音の許可を確認してください"))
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
                        throw Failure(message: ui("音声データの時刻が不正です。録音を中止しました"))
                    }
                    position = valid
                } else { position = nil }
                guard pendingFrames + Int(buffer.frameLength) <= Int(format.sampleRate * 5) else {
                    throw Failure(message: ui("ディスクへの保存が5秒以上遅れています。録音を停止しました"))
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
        guard !stopped else { throw Failure(message: ui("直接録音が停止しました")) }
        if armed && now() - lastBufferAt > 15 {
            throw Failure(message: ui("Musicの音声が15秒以上届きません。システムオーディオ録音の許可と、Musicでこの曲を再生できるか確認してください"))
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
        throw Failure(message: ui("Musicの再生前の音声が静かになりません"))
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
            let text = stats + "\n" + ui("最大保存待ちフレーム数: \(maximumPendingFrames)\n保存フレーム数: \(frames)\n結果: \(failure?.message ?? ui("正常"))\n")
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
        if now() > deadline { throw Failure(message: ui("音声処理がタイムアウトしました: \(log.path)")) }
        Thread.sleep(forTimeInterval: 0.1)
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failure(message: ui("音声処理に失敗しました: \(log.path)")) }
}
func encode(_ ffmpeg: String, raw: URL, destination: URL, title: String,
            artist: String, album: String, number: Int, discNumber: Int? = nil, originalTrack: Int? = nil,
            artwork: Data? = nil, log: URL, checkLog: URL, timeout: TimeInterval = 300) throws {
    let check = try logHandle(checkLog)
    defer { try? check.close() }
    func note(_ line: String) throws { try check.write(contentsOf: Data((line + "\n").utf8)) }
    let tool = URL(fileURLWithPath: ffmpeg)
    var stage = ui("入力PCM検査")
    do {
        try cancellation.check()
        var peak = 0.0
        let gain = try AudioConversion.peakGain(ffmpeg: tool, source: raw, timeout: timeout) { peak = $0 }
        try note("peak=\(peak) peak_dBFS=\(20 * log10(peak)) gain=\(gain) attenuation_dB=\(-20 * log10(gain))")
        guard peak > 0 else {
            throw Failure(message: ui("録音結果が無音です。音声録音の許可・Musicの再生状態・入力設定を確認してください。直接録音では保護された音源などを取得できない場合もあります"),eventCode:"capture.silent")
        }
        if gain < 1 {
            report(String(format: ui("INFO %03d クリッピング防止のため全チャンネルを %.6f dB 減衰します"), number, -20 * log10(gain)))
        }
        stage = ui("24bit ALAC変換")
        try cancellation.check()
        try writeALAC(ffmpeg, raw: raw, destination: destination, title: title, artist: artist,
                      album: album, track: originalTrack ?? number, discNumber: discNumber,
                      gain: gain, log: log, timeout: timeout)
        if let artwork {
            try Cover.update(destination, ext:"m4a", id:String(number), load:{ artwork }, log:report, warning:{ Events.active?.coverWarning($0) })
        }
        stage = ui("ALAC検証")
        try cancellation.check()
        let input = try AVAudioFile(forReading: raw)
        let output = try AVAudioFile(forReading: destination)
        let format = output.fileFormat.streamDescription.pointee
        guard format.mFormatID == kAudioFormatAppleLossless,
              format.mFormatFlags == kAppleLosslessFormatFlag_24BitSourceData,
              format.mSampleRate == input.fileFormat.sampleRate,
              format.mChannelsPerFrame == input.fileFormat.channelCount,
              input.length > 0, input.length == output.length else {
            throw Failure(message: ui("録音の音声形式・フレーム数を確認できません"))
        }
        try AudioVerifier.verify(ffmpeg: tool, source: raw, result: destination, gain: gain,
                                 quantized: true, timeout: timeout, requireSignal: true)
        try cancellation.check()
        try note(ui("ALAC 24bit rate=\(format.mSampleRate) channels=\(format.mChannelsPerFrame) frames=\(output.length) PCM検証OK（全サンプル 1 LSB以内）"))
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

struct Device { let id: AudioDeviceID; let name: String; let sampleRate: Int }
func address(_ selector: AudioObjectPropertySelector,
             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}
func defaultDevice(_ selector: AudioObjectPropertySelector) throws -> AudioDeviceID {
    var property = address(selector), value: AudioDeviceID = 0
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, &value)
    guard status == noErr, value != 0 else { throw Failure(message: ui("音声出力先を取得できません (\(status))")) }
    return value
}
func setDefaultDevice(_ selector: AudioObjectPropertySelector, _ value: AudioDeviceID) throws {
    var property = address(selector), device = value
    let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil,
                                          UInt32(MemoryLayout<AudioDeviceID>.size), &device)
    guard status == noErr else { throw Failure(message: ui("音声出力先を切り替えられません (\(status))")) }
}
func devices() throws -> [Device] {
    var property = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
    var status = AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size)
    guard status == noErr else { throw Failure(message: ui("オーディオ機器一覧を取得できません (\(status))")) }
    if size == 0 { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    status = ids.withUnsafeMutableBytes {
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, $0.baseAddress!)
    }
    guard status == noErr else { throw Failure(message: ui("オーディオ機器一覧を読み取れません (\(status))")) }
    return ids.compactMap { id in
        var property = address(kAudioObjectPropertyName), rawName: UnsafeRawPointer? = nil
        var size = UInt32(MemoryLayout<UnsafeRawPointer?>.size)
        guard AudioObjectGetPropertyData(id, &property, 0, nil, &size, &rawName) == noErr,
              let rawName else { return nil }
        let name = Unmanaged<CFString>.fromOpaque(rawName).takeRetainedValue()
        property = address(kAudioDevicePropertyNominalSampleRate)
        var rate: Double = 48000; size = UInt32(MemoryLayout<Double>.size)
        _ = AudioObjectGetPropertyData(id, &property, 0, nil, &size, &rate)
        return Device(id: id, name: name as String, sampleRate: Int(rate.rounded()))
    }
}
final class AudioRoute {
    let target: Device
    let oldOutput: AudioDeviceID
    let oldSystem: AudioDeviceID
    let oldInput: AudioDeviceID
    private let changeOutput: Bool
    private let read: (AudioObjectPropertySelector) throws -> AudioDeviceID
    private let write: (AudioObjectPropertySelector, AudioDeviceID) throws -> Void
    var changed = false
    init(_ target: Device, changeOutput: Bool = true,
         read: @escaping (AudioObjectPropertySelector) throws -> AudioDeviceID = defaultDevice,
         write: @escaping (AudioObjectPropertySelector, AudioDeviceID) throws -> Void = setDefaultDevice) throws {
        self.target = target; self.changeOutput = changeOutput; self.read = read; self.write = write
        oldOutput = try read(kAudioHardwarePropertyDefaultOutputDevice)
        oldSystem = try read(kAudioHardwarePropertyDefaultSystemOutputDevice)
        oldInput = try read(kAudioHardwarePropertyDefaultInputDevice)
    }
    func activate() throws {
        if !changeOutput {
            guard try read(kAudioHardwarePropertyDefaultOutputDevice) != target.id,
                  try read(kAudioHardwarePropertyDefaultSystemOutputDevice) != target.id else {
                throw Failure(message: ui("--soundsourceではMacの標準出力と通知音をスピーカー等に設定してください。MusicだけをSoundSourceでBlackHoleへ送ります"))
            }
        }
        changed = true
        if changeOutput {
            try write(kAudioHardwarePropertyDefaultOutputDevice, target.id)
            try write(kAudioHardwarePropertyDefaultSystemOutputDevice, oldSystem)
        }
        // エンジンを作る前に入力を切り替え、元のマイクのチャンネル形式が残るのを防ぐ。
        try write(kAudioHardwarePropertyDefaultInputDevice, target.id)
        let deadline = now() + 5
        repeat {
            try cancellation.check()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            if try read(kAudioHardwarePropertyDefaultInputDevice) == target.id { return }
        } while now() < deadline
        throw Failure(message: ui("BlackHoleへの入力切り替えを確認できません"))
    }
    func restore() -> [String] {
        guard changed else { return [] }
        var errors: [String] = []
        if changeOutput {
            do { try write(kAudioHardwarePropertyDefaultOutputDevice, oldOutput) }
            catch { errors.append(ui("出力先の復元に失敗しました: \(error.localizedDescription)")) }
            do { try write(kAudioHardwarePropertyDefaultSystemOutputDevice, oldSystem) }
            catch { errors.append(ui("通知音の出力先の復元に失敗しました: \(error.localizedDescription)")) }
        }
        do { try write(kAudioHardwarePropertyDefaultInputDevice, oldInput) }
        catch { errors.append(ui("入力先の復元に失敗しました: \(error.localizedDescription)")) }
        changed = false
        return errors
    }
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
            report(ui("INFO Musicを起動しています。"))
            let launch = Process()
            launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            launch.arguments = ["-g", "-b", "com.apple.Music"]
            launch.standardInput = FileHandle.nullDevice
            try launch.run()
            defer { if launch.isRunning { launch.terminate() } }
            let deadline = now() + 15
            while launch.isRunning && now() < deadline { try wait(0.1) }
            guard !launch.isRunning else { throw Failure(message: ui("Musicの起動要求がタイムアウトしました")) }
            launch.waitUntilExit()
            guard launch.terminationStatus == 0 else { throw Failure(message: ui("Musicを起動できませんでした")) }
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
        throw Failure(message: ui("Musicの起動完了を30秒以内に確認できませんでした。Musicの初回設定やダイアログを確認してください"))
    }
    static func communicationError(_ error: NSError) -> String {
        switch error.code {
        case -600:
            return ui("Musicの接続先プロセスが見つかりません (-600)。Musicが終了していないか確認し、再実行してください")
        case -1743:
            return ui("Musicの操作が許可されていません (-1743)。システム設定の『プライバシーとセキュリティ → オートメーション』で実行元のMusic操作を許可してください")
        case -1712:
            return ui("Musicからの応答がタイムアウトしました (-1712)。Musicのダイアログや応答状態を確認してください")
        default:
            return ui("Musicとの通信に失敗しました: \(error.localizedDescription)")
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
            throw Failure(message: ui("Musicへのオブジェクト参照を作成できません"))
        }
        return object
    }
    private func property(_ code: String, of container: NSAppleEventDescriptor = .null()) throws -> NSAppleEventDescriptor {
        try Self.object("prop", form: "prop", selector: NSAppleEventDescriptor(typeCode: fourCC(code)), container: container)
    }
    private func event(_ suite: String, _ command: String,
                       parameters: [(String, NSAppleEventDescriptor)] = []) throws -> NSAppleEventDescriptor {
        if let sender { return try sender(suite, command, parameters) }
        guard let target else { throw Failure(message: ui("Musicへの接続が準備されていません")) }
        let event = NSAppleEventDescriptor.appleEvent(withEventClass: fourCC(suite), eventID: fourCC(command),
            targetDescriptor: target, returnID: -1, transactionID: 0)
        for (key, value) in parameters { event.setParam(value, forKeyword: fourCC(key)) }
        let reply: NSAppleEventDescriptor
        do { reply = try event.sendEvent(options: [.waitForReply, .canInteract], timeout: 20) }
        catch { throw Failure(message: Self.communicationError(error as NSError), musicCode: Int32(clamping: (error as NSError).code)) }
        if let error = reply.paramDescriptor(forKeyword: fourCC("errn")), error.int32Value != 0 {
            let text = reply.paramDescriptor(forKeyword: fourCC("errs"))?.stringValue ?? ui("詳細なし")
            throw Failure(message: ui("Musicの操作エラー \(error.int32Value) [\(suite)/\(command)]: \(text)"), musicCode: error.int32Value)
        }
        return reply.paramDescriptor(forKeyword: fourCC("----")) ?? .null()
    }
    private func get(_ code: String, of container: NSAppleEventDescriptor = .null()) throws -> NSAppleEventDescriptor {
        do { return try event("core", "getd", parameters: [("----", property(code, of: container))]) }
        catch { throw Failure(message: ui("設定・情報の取得 \(code): \(error.localizedDescription)"), musicCode: (error as? Failure)?.musicCode) }
    }
    private func set(_ code: String, to value: NSAppleEventDescriptor) throws {
        do { _ = try event("core", "setd", parameters: [("----", property(code)), ("data", value)]) }
        catch { throw Failure(message: ui("設定の変更 \(code): \(error.localizedDescription)"),eventCode:"music.set." + code) }
    }
    private func library() throws -> NSAppleEventDescriptor {
        try Self.object("cLiP", form: "indx", selector: NSAppleEventDescriptor(int32: 1))
    }
    // 「persistent ID が一致する曲」を検索。全曲のプロパティ一括取得は使わない。
    static func matchingTrack(_ id: String, in container: NSAppleEventDescriptor, desiredClass: String = "cTrk") throws -> NSAppleEventDescriptor {
        guard let examined = NSAppleEventDescriptor(descriptorType: fourCC("exmn"), data: Data()) else {
            throw Failure(message: ui("Musicへの検索条件を作成できません"))
        }
        let comparison = NSAppleEventDescriptor.record()
        comparison.setDescriptor(NSAppleEventDescriptor(enumCode: fourCC("=   ")), forKeyword: fourCC("relo"))
        comparison.setDescriptor(try object("prop", form: "prop", selector: NSAppleEventDescriptor(typeCode: fourCC("pPIS")),
                                            container: examined), forKeyword: fourCC("obj1"))
        comparison.setDescriptor(NSAppleEventDescriptor(string: id.uppercased()), forKeyword: fourCC("obj2"))
        guard let test = comparison.coerce(toDescriptorType: fourCC("cmpd")) else {
            throw Failure(message: ui("Musicへの検索条件を作成できません"))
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
                    throw Failure(message: ui("検索されたプレイリストIDが一致しません"))
                }
                found = try lookup(Self.matchingTrack(id, in: playlist))
                if found != nil { report(ui("INFO ライブラリ全体では見つからなかった曲を、選択したプレイリスト内で確認しました: \(id)")) }
            } else { found = nil }
        } catch { throw Failure(message: ui("曲ID \(id) の検索: \(error.localizedDescription)")) }
        guard let track = found else {
            throw Failure(message: ui("Musicで曲ID \(id) が見つかりません（ライブラリ全体・選択プレイリストID \(playlistID ?? ui("未指定"))）。Music上でこの曲が再生できるか確認してください"))
        }
        let actualID: String?
        do { actualID = try get("pPIS", of: track).stringValue?.uppercased() }
        catch { throw Failure(message: ui("再生前の曲ID \(id) の確認: \(error.localizedDescription)")) }
        guard actualID == id.uppercased() else {
            throw Failure(message: ui("Musicで検索された曲IDが一致しません: \(id)"))
        }
        return track
    }
    func prepare() throws {
        // 再生先の書き込みへの依存を避け、リモートAirPlayが選ばれている場合だけ停止する。
        let current = try get("pAPD")
        if current.descriptorType == fourCC("list") {
            for index in 1..<(current.numberOfItems + 1) {
                if let device = current.atIndex(index), try get("pKnd", of: device).enumCodeValue != fourCC("kAPC") {
                    throw Failure(message: ui("Musicの再生先がAirPlay機器です。Musicで『このコンピュータ』を選択してから再実行してください"))
                }
            }
        }
        try stop()
        modified = true
        let settings: [(String, String, NSAppleEventDescriptor, Bool)] = [
            ("pVol", ui("音量"), NSAppleEventDescriptor(int32: 100), true),
            ("pMut", ui("ミュート"), NSAppleEventDescriptor(boolean: false), true),
            ("pEQ ", "EQ", NSAppleEventDescriptor(boolean: false), false),
            ("pShE", ui("シャッフル"), NSAppleEventDescriptor(boolean: false), false),
            ("pRpt", ui("リピート"), NSAppleEventDescriptor(enumCode: fourCC("kRpO")), false),
            ("pFix", ui("固定インデックス"), NSAppleEventDescriptor(boolean: true), false)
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
                report(ui("INFO \(name)は変更できないため、現在の設定で続行します: \(error.localizedDescription)"))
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
                throw Failure(message: ui("\(code) が有効な数値ではありません"))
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
                readings[code].map { String(format: ui("%.3f秒"), $0) } ?? ui("未取得")
            }
            let partial = ui("開始 \(value("pStr"))・終了 \(value("pStp"))・全長 \(value("pDur"))")
            throw Failure(message: ui("再生範囲を取得できないため停止します（予定 \(planned) / 実際 \(partial)）: \(error.localizedDescription)"), eventCode:"playback.range_unavailable")
        }
        guard actual.valid, planned.valid, actual == planned else {
            let reason = actual.valid && planned.valid ? ui("一致しない") : ui("不正な")
            throw Failure(message: ui("再生範囲が\(reason)ため停止します（予定 \(planned) / 実際 \(actual)）。Musicの開始・終了位置を確認してください"), eventCode:"playback.range_mismatch")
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
                    throw Failure(message: ui("再生状態の確認: \(error.localizedDescription)"))
                }
                try wait(0.1)
            }
        }
        throw Failure(message: ui("再生状態を確認できません"))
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
        catch { errors.append(ui("Musicの再生停止に失敗しました: \(error.localizedDescription)")) }
        for (key, name, value) in saved.reversed() {
            do { try set(key, to: value) }
            catch { errors.append(ui("Music設定 \(name) (\(key)) の復元に失敗しました: \(error.localizedDescription)")) }
        }
        saved.removeAll()
        modified = false
        return errors
    }
}

// Restore every changed setting even after a partial setup or cancellation.
// Report all cleanup failures, while preserving any earlier failure and its exit code.
func withRecordingSettings(music: MusicControl?, route: AudioRoute?,
                           reportIssue: (String) -> Void = report, record: () throws -> Void) throws {
    let result = Result {
        try music?.connect()
        try route?.activate()
        try music?.prepare()
        try cancellation.check()
        try record()
    }
    let musicErrors = music?.restore() ?? []
    let errors = musicErrors + (route?.restore() ?? [])
    if let e = Events.active {
        let state = errors.isEmpty ? (music == nil && route == nil ? "not_required":"restored") : "failed"
        e.effects.append(["kind":"settings_restore","state":state])
        for message in errors { e.issue("restore.failed",message) }
    }
    for message in errors { reportIssue("ERROR \(clean(message))") }
    try result.get()
    try cancellation.check()
    guard errors.isEmpty else {
        throw Failure(message: ui("録音後の復元に失敗しました。保存済みの録音は保持しています。設定を確認してください"),eventCode:"restore.failed")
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
func testRecordingSelection() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let resolver = MediaProtectionResolver { url in
        switch url.lastPathComponent {
        case "3.movpkg": return .unflagged
        case "7.MOVPKG": return .protected
        case "8.movpkg": return .unknown
        default: throw Failure(message: "録音対象の保護判定で余分なファイルを検査しました")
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
        throw Failure(message: "DRM曲の選択・プレイリスト番号保持の検証に失敗しました")
    }
    // A changed package judgment must not silently change an existing session's recording list.
    var oldItems = items
    oldItems[6].protection = .unflagged
    let oldSession = RecordingSession(playlistID: "TEST", tracks: oldItems.map(ResumeTrack.init), ordinals: [2, 5])
    try validateSession(oldSession, songs: oldItems)
    if (try? validateSession(oldSession, songs: items)) != nil {
        throw Failure(message: "保護判定が変わった録音セッションを再開できてしまいました")
    }
    print("DRM曲のみ選択・欠番維持・from/limit/testの選択: OK")
}
func recordSong(_ song: Song, prefix: String, ffmpeg: String, device: Device?,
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
    let capture: any RecordingCapture
    if let device {
        capture = try NativeCapture(device: device, raw: raw, log: logs.appendingPathComponent("\(prefix)-capture.log"))
    } else {
        capture = try DirectCapture(raw: raw, log: logs.appendingPathComponent("\(prefix)-capture.log"))
    }
    defer { _ = capture.stop(); try? music.finishPlayback() }
    let bounds: PlaybackBounds
    do {
        bounds = try capturePlayback(song, music: music, capture: capture, output: output, testSeconds: testSeconds)
    } catch {
        (capture as? DirectCapture)?.note(error)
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
            if let testSeconds, let actual = Int(exactly:min(testSeconds,maximumPosition - bounds.start).rounded(.down)), actual > lastSecond {
                lastSecond = actual
                Events.active?.progress("sample",actual,Int(exactly:testSeconds.rounded(.up)),"seconds")
            }
            if let activeAt, let testSeconds, now() - activeAt >= testSeconds { break }
            if activeAt != nil && now() - lastAdvance > 45 { throw Failure(message: ui("再生位置が45秒以上進みません。録音を停止しました")) }
        } else if let activeAt {
            if state.state == "stopped" &&
                (maximumPosition >= bounds.end - 1.5 || now() - activeAt >= bounds.duration - 1.5) { break }
            if state.id != song.id && state.state == "playing" {
                throw Failure(message: ui("予定外の曲に切り替わりました。Musicの『次に再生』を空にして再実行してください"))
            }
            throw Failure(message: ui("曲の終了前に再生が停止・一時停止されました。録音を中止しました"))
        }
        if activeAt == nil && now() > startDeadline { throw Failure(message: ui("45秒以内に曲が再生されませんでした。Musicでこの曲を再生できるか確認してください")) }
        if now() > deadline { throw Failure(message: ui("再生終了を検出できません。録音を停止しました")) }
        try wait(0.15)
    }
    direct?.mark("drain")
    try music.finishPlayback()
    try wait(0.35)
    if let direct { try direct.finish() }
    else if capture.stop() != 0 { throw Failure(message: ui("録音の終了処理に失敗しました。録音ログを確認してください")) }
    return bounds
}

// Only a verified take may reach the pending journal or the playlist.
func finishCapture(_ song: Song, prefix: String, ffmpeg: String, output: URL, raw: URL) throws {
    let logs = output.appendingPathComponent("logs")
    let destination = output.appendingPathComponent("\(prefix) \(safeTitle(song.title)).m4a")
    try requireFreeRecordingName(destination)
    let artwork = Cover.library(song.mediaItem,id:song.id)
    if artwork == nil { Events.active?.coverWarning("artwork.unavailable"); report(ui("WARN [artwork.unavailable] \(song.ordinal) 表紙を取得できませんでした")) }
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
        guard descriptor >= 0 else { throw Failure(message: ui("録音ロックを開けません: \(String(cString: strerror(errno)))")) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1 else {
            close(descriptor); descriptor = -1
            throw Failure(message: ui("録音ロックの実体を確認できません"))
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor); descriptor = -1
            throw Failure(message: ui("別の録音が実行中です。終了してから再実行してください"))
        }
    }
    func release() { if descriptor >= 0 { close(descriptor); descriptor = -1 } }
    deinit { release() }
}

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
            let actual = verifiedRange?.description ?? ui("照合記録なし")
            throw Failure(message: ui("\(filename) の再生範囲を確認できません（予定 \(song.planned) / 実際 \(actual)）。音源を保持して停止します"))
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
            throw Failure(message: ui("録音の保存先を確認できません: \(url.path)"))
        }
        volumeUUID = try url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        device = info.st_dev
        inode = info.st_ino
    }

    func verify(_ folder: URL) throws {
        let current = try Self(folder)
        guard current.inode == inode,
              volumeUUID.map({ $0 == current.volumeUUID }) ?? (current.device == device) else {
            throw Failure(message: ui("録音の保存先が変更されています: \(folder.path)"))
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
            throw Failure(message: ui("録音セッションの形式または再開先が不正です"))
        }
        let audio = input.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        try destination.verify(audio)
        let workspace = audio.appendingPathComponent(".boombox-record-" + sidecars.id.uuidString, isDirectory: true)
        let layout = Self(workspace: workspace, audio: audio, destination: destination, sidecars: sidecars)
        guard input.lastPathComponent == layout.journal.lastPathComponent else {
            throw Failure(message: ui("セッションと音源の保存先が一致しません"))
        }
        return layout
    }

    func prepareWorkspace() throws {
        for url in [workspace, workspace.appendingPathComponent("raw"), workspace.appendingPathComponent("logs")] {
            if try entryInfo(url) == nil {
                try fm.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
            guard try entryInfo(url).map({ $0.st_mode & S_IFMT == S_IFDIR }) == true else {
                throw Failure(message: ui("録音の作業場所がフォルダではありません: \(url.path)"))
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
            throw Failure(message: ui("録音ログの実体が変わりました: \(url.path)"))
        }
        return handle
    }

    func save(_ session: RecordingSession, previous: inout Data?) throws {
        try destination.verify(audio)
        let encoded = try JSONEncoder().encode(session)
        if let previous {
            guard try entryInfo(journal).map({ $0.st_mode & S_IFMT == S_IFREG }) == true,
                  try Data(contentsOf: journal) == previous else { throw Failure(message: ui("再開情報が変更されています")) }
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
                throw Failure(message: ui("診断ログが通常ファイルではありません: \(file.path)"))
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
        throw Failure(message: ui("保存先に同名のファイルがあります: \(url.path)"))
    }
}

func pendingRecording(_ staged: URL, number: String, layout: RecordingLayout,
                      verifiedRange: PlaybackBounds?) throws -> PendingRecording {
    try layout.destination.verify(layout.audio)
    guard let info = try entryInfo(staged), info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
        throw Failure(message: ui("保存前の録音ファイルを確認できません: \(staged.path)"))
    }
    let file = FinishedRecording(filename: staged.lastPathComponent, sha256: try recordingDigest(staged),
                                 sample: false, verifiedRange: verifiedRange)
    return PendingRecording(number: number, file: file, inode: info.st_ino)
}

// The private staging directory shares the output volume. Journal the inode
// before the exclusive rename so a retry can distinguish either crash point.
func checkPendingRecording(_ pending: PendingRecording, expectedName: String, layout: RecordingLayout) throws -> URL? {
    guard pending.file.filename == expectedName, !pending.file.sample else {
        throw Failure(message: ui("保存待ち録音のファイル名または種別が不正です"))
    }
    let staged = layout.workspace.appendingPathComponent(expectedName)
    let destination = layout.audio.appendingPathComponent(expectedName)
    try layout.destination.verify(layout.audio)
    if let workspace = try entryInfo(layout.workspace), workspace.st_mode & S_IFMT != S_IFDIR {
        throw Failure(message: ui("録音の作業場所がフォルダではありません: \(layout.workspace.path)"))
    }
    guard let info = try entryInfo(staged) else {
        guard try entryInfo(destination)?.st_ino == pending.inode else {
            throw Failure(message: ui("保存待ち録音の実体が変わりました: \(expectedName)"))
        }
        try verifyFinished(pending.file, expectedName: expectedName, output: layout.audio)
        return nil
    }
    guard info.st_ino == pending.inode, info.st_nlink == 1 else { throw Failure(message: ui("録音の作業ファイルが変更されています")) }
    try verifyFinished(pending.file, expectedName: expectedName, output: layout.workspace)
    try requireFreeRecordingName(destination)
    return staged
}
func publishRecording(_ pending: PendingRecording, expectedName: String, layout: RecordingLayout) throws {
    guard let staged = try checkPendingRecording(pending, expectedName: expectedName, layout: layout) else { return }
    let destination = layout.audio.appendingPathComponent(expectedName)
    if renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
        let code = errno
        if code == EEXIST { throw Failure(message: ui("保存先に同名のファイルがあります: \(destination.path)")) }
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
        throw Failure(message: ui("再開情報と現在の対象が一致しません（曲順・曲ID・タイトル・長さ・録音対象を確認してください）"))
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
        throw Failure(message: ui("退避先がディレクトリではありません: \(recovery.path)"))
    }
    let archive = recovery.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: archive, withIntermediateDirectories: false)
    for file in existing { try fm.moveItem(at: file, to: archive.appendingPathComponent(file.lastPathComponent)) }
    report(ui("INFO 未完了・試し録音と関連ログを保存: \(archive.path)"))
}

func verifyFinished(_ item: FinishedRecording, expectedName: String, output: URL) throws {
    guard item.filename == expectedName else { throw Failure(message: ui("再開情報のファイル名が不正です")) }
    let file = output.appendingPathComponent(expectedName)
    guard let info = try entryInfo(file), info.st_mode & S_IFMT == S_IFREG,
          info.st_nlink == 1, info.st_size > 0,
          try recordingDigest(file) == item.sha256 else {
        throw Failure(message: ui("完成済み録音が欠落・変更されています: \(expectedName)"))
    }
}

struct Options {
    var dryRun = false, list = false, showDevices = false, selfTest = false, soundSource = false, direct = true
    var from = 1, limit: Int?, seconds: Double?, device: String?, id: String?, name: String?
    var grouped = false
    var output = fm.currentDirectoryPath
    var resume: String?
    var kind: CollectionKind?
    init(_ arguments: [String]) throws {
        var args = arguments
        var selectedMode: String?, explicitOutput: String?
        var test = false, fromSpecified = false
        func selectMode(_ mode: String) throws {
            guard selectedMode == nil || selectedMode == mode else { throw Failure(message: ui("録音モードは1つだけ指定してください"), exitCode: 2) }
            selectedMode = mode
        }
        func next() throws -> String {
            guard let value = args.first, !value.isEmpty, !value.hasPrefix("--") else {
                throw Failure(message: ui("オプションの値がありません"), exitCode: 2)
            }
            return args.removeFirst()
        }
        while let flag = args.first, flag.hasPrefix("--") {
            args.removeFirst()
            switch flag {
            case "--collection-folder": grouped = true
            case "--dry-run": dryRun = true
            case "--list": list = true
            case "--devices": showDevices = true
            case "--self-test": selfTest = true
            case "--soundsource": try selectMode("soundsource")
            case "--direct": try selectMode("direct")
            case "--blackhole": try selectMode("blackhole")
            case "--resume":
                guard resume == nil else { throw Failure(message: ui("--resume は1つだけ指定してください"), exitCode: 2) }
                resume = try next()
            case "--output":
                guard explicitOutput == nil else { throw Failure(message: ui("--output は1つだけ指定してください"), exitCode: 2) }
                explicitOutput = try next()
            case "--test": test = true
            case "--from":
                guard let value = Int(try next()), value >= 1 else { throw Failure(message: ui("--from は1以上です"), exitCode: 2) }
                guard !fromSpecified || from == value else { throw Failure(message: ui("--from の値が異なります"), exitCode: 2) }
                from = value
                fromSpecified = true
            case "--limit":
                guard let value = Int(try next()), value >= 1 else { throw Failure(message: ui("--limit は1以上です"), exitCode: 2) }
                guard limit == nil || limit == value else { throw Failure(message: ui("--limit の値が異なります"), exitCode: 2) }
                limit = value
            case "--seconds":
                guard let value = Double(try next()), value > 0, value.isFinite else { throw Failure(message: ui("--seconds は正の秒数です"), exitCode: 2) }
                guard seconds == nil || seconds == value else { throw Failure(message: ui("--seconds の値が異なります"), exitCode: 2) }
                seconds = value
            case "--device": device = try next()
            case "--album": try selectCollectionKind(&kind, .album)
            case "--playlist": try selectCollectionKind(&kind, .playlist)
            case "--album-id":
                try selectCollectionKind(&kind, .album)
                guard id == nil else { throw Failure(message: ui("IDは1つだけ指定してください"), exitCode: 2) }
                id = try next().uppercased()
            case "--playlist-id":
                try selectCollectionKind(&kind, .playlist)
                guard id == nil else { throw Failure(message: ui("IDは1つだけ指定してください"), exitCode: 2) }
                id = try next().uppercased()
            default: throw Failure(message: ui("未対応のオプション: \(flag)"), exitCode: 2)
            }
        }
        // Without an explicit mode, --device selects BlackHole.
        let mode = selectedMode ?? (device == nil ? "direct" : "blackhole")
        direct = mode == "direct"
        soundSource = mode == "soundsource"
        guard !direct || device == nil else { throw Failure(message: ui("--directと--deviceは併用できません"), exitCode: 2) }
        if test {
            guard (limit ?? 1) == 1, (seconds ?? 10) == 10 else {
                throw Failure(message: ui("--test は1曲・約10秒です。曲数や秒数を変えるには --test を外し、--seconds N と --limit M を指定してください"), exitCode: 2)
            }
            seconds = 10
        }
        if seconds != nil && limit == nil { limit = 1 }
        guard !args.contains(where: { $0.hasPrefix("--") }) else {
            throw Failure(message: ui("オプションは名前・出力先より前に指定してください"), exitCode: 2)
        }
        guard args.count <= (id == nil ? 2 : 1) else { throw Failure(message: ui("引数が多すぎます"), exitCode: 2) }
        if id == nil { name = args.first; if args.count == 2 { output = args[1] } }
        else if let path = args.first { output = path }
        if let explicitOutput {
            guard args.count <= (id == nil ? 1 : 0) else { throw Failure(message: ui("出力先は--outputか位置引数のどちらか一方で指定してください"), exitCode: 2) }
            output = explicitOutput
        }
        if let resume {
            guard !resume.isEmpty, !grouped, args.isEmpty, explicitOutput == nil, id == nil, kind == nil,
                  !fromSpecified, limit == nil, seconds == nil, !list, !showDevices, !selfTest else {
                throw Failure(message: ui("--resumeは録音セッションを指定し、名前・ID・出力先・範囲・試し録音とは併用できません"), exitCode: 2)
            }
        }
        guard !output.isEmpty else { throw Failure(message: ui("出力先が空です"), exitCode: 2) }
    }
}
func selfTest(_ ffmpeg: String) throws {
    guard trackMessage("002", "ERROR", "曲\n名", "理由\t詳細") == "002 ERROR 曲 名 (理由 詳細)",
          trackMessage("005", "ABORT", "曲", "中断") == "005 ABORT 曲 (中断)" else {
        throw Failure(message: "結果表示の形式が不正です")
    }

    try testRecordingSelection()
    try testCollectionSelection()
    try testReliability()
    let defaults = try Options(["Test"])
    guard defaults.direct, defaults.output == fm.currentDirectoryPath else { throw Failure(message: "既定モード・出力先が不正です") }
    let positional = try Options(["Test", "relative folder"])
    let named = try Options(["--output", "relative folder", "Test"])
    let interactive = try Options(["--output", "/tmp/test"])
    let byID = try Options(["--playlist-id", "ABC", "/tmp/test"])
    let legacy = try Options(["--blackhole", "Test"])
    let soundSource = try Options(["--soundsource", "Test"])
    guard positional.output == named.output, named.direct, interactive.name == nil,
          interactive.output == byID.output, !legacy.direct, !soundSource.direct,
          soundSource.soundSource else { throw Failure(message: "モード・出力先の引数解釈が不正です") }
    // Simulate a track ending between the player-state and persistent-ID reads.
    var stateReads = 0
    let endingMusic = MusicControl(sender: { _, _, parameters in
        let code = parameters.first!.1.forKeyword(fourCC("seld"))!.typeCodeValue
        if code == fourCC("pPlS") {
            stateReads += 1
            return NSAppleEventDescriptor(enumCode: fourCC(stateReads == 1 ? "kPSP" : "kPSS"))
        }
        throw Failure(message: "対象がありません", musicCode: -1728)
    })
    guard try endingMusic.status().state == "stopped", stateReads == 2 else {
        throw Failure(message: "曲終了時の状態変化を処理できません")
    }
    var persistentReads = 0
    let missingMusic = MusicControl(sender: { _, _, parameters in
        let code = parameters.first!.1.forKeyword(fourCC("seld"))!.typeCodeValue
        if code == fourCC("pPlS") { return NSAppleEventDescriptor(enumCode: fourCC("kPSP")) }
        persistentReads += 1
        throw Failure(message: "対象がありません", musicCode: -1728)
    })
    var missingRejected = false
    do { _ = try missingMusic.status() } catch { missingRejected = true }
    guard missingRejected, persistentReads == 4 else { throw Failure(message: "継続する曲ID取得エラーを見逃しました") }
    let directOptions = try Options(["--direct", "--test", "Test"])
    guard directOptions.direct, !directOptions.soundSource else { throw Failure(message: "直接録音の引数解釈に失敗しました") }
    for args in [["--direct", "--soundsource"], ["--soundsource", "--direct"], ["--direct", "--blackhole"], ["--direct", "--device", "BlackHole 2ch"], ["--output", "/tmp/a", "Test", "/tmp/b"]] {
        var rejected = false
        do { _ = try Options(args) } catch { rejected = true }
        guard rejected else { throw Failure(message: "直接録音と出力変更モードを併用できてしまいます") }
    }
    do {
        let description = try DirectCapture.description(processes: [42], useBundleID: false)
        guard !description.isExclusive, description.isPrivate, description.processes == [42],
              description.isMixdown, !description.isMono, description.muteBehavior == .unmuted else {
            throw Failure(message: "Music専用タップの対象指定が不正です")
        }
        var rejected = false
        do { _ = try DirectCapture.description(processes: [], useBundleID: false) } catch { rejected = true }
        guard rejected else { throw Failure(message: "対象なしの音声タップを許可してしまいます") }
        do {
            let byBundle = try DirectCapture.description(processes: [], useBundleID: true)
            guard byBundle.bundleIDs == ["com.apple.Music"], !byBundle.isExclusive else {
                throw Failure(message: "MusicのバンドルID指定が不正です")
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
              try pcmPeak(wrapped) == 0.5 else { throw Failure(message: "直接録音のPCM配置の検証に失敗しました") }
    }
    print("直接録音: Music限定の対象指定・空の対象の拒否・ステレオPCM配置 OK（実機へのタップ作成なし）")
    for code in [-600, -1743, -1712] {
        let message = MusicControl.communicationError(NSError(domain: NSOSStatusErrorDomain, code: code))
        guard message.contains("(\(code))") else {
            throw Failure(message: "Musicの通信エラー分類に失敗しました")
        }
        print("TEST Music OSStatus \(code) \(message)")
    }
    guard containsOnlyTargetDevice(["BlackHole"], target: "BlackHole"),
          containsOnlyTargetDevice(["BlackHole", "BlackHole"], target: "BlackHole"),
          !containsOnlyTargetDevice(["BlackHole", "Microphone"], target: "BlackHole"),
          !containsOnlyTargetDevice([], target: "BlackHole") else {
        throw Failure(message: "複合音声機器の判定検証に失敗しました")
    }
    var warmup = CaptureWarmup(sampleRate: 48000)
    warmup.observe(frames: 96000, peak: 0.2)
    guard !warmup.ready else { throw Failure(message: "残響がある入力を許可しました") }
    warmup.observe(frames: 12000, peak: 0)
    guard !warmup.ready else { throw Failure(message: "静音待機が短すぎます") }
    warmup.observe(frames: 12000, peak: 0.3)
    warmup.observe(frames: 12000, peak: 0)
    guard !warmup.ready else { throw Failure(message: "残響後の静音待機がリセットされません") }
    warmup.observe(frames: 12000, peak: 0)
    guard warmup.ready else { throw Failure(message: "静音待機が完了しません") }
    print("再生前の残響破棄・連続静音待機: OK（合成入力）")
    // 入力・出力の切り替えと、途中失敗を含む復元を実機を変更せず検証。
    for rejectInput in [false, true] {
        let outputKey = kAudioHardwarePropertyDefaultOutputDevice
        let systemKey = kAudioHardwarePropertyDefaultSystemOutputDevice
        let inputKey = kAudioHardwarePropertyDefaultInputDevice
        let original: [UInt32: AudioDeviceID] = [outputKey: 11, systemKey: 12, inputKey: 13]
        var current = original
        let route = try AudioRoute(Device(id: 22, name: "Test", sampleRate: 48000),
            read: { current[$0]! }, write: { key, value in
                if rejectInput && key == inputKey && value == 22 { throw Failure(message: "入力変更を拒否") }
                current[key] = value
            })
        var failed = false
        do { try route.activate() } catch { failed = true }
        if !failed && (current[inputKey] != 22 || current[outputKey] != 22 || current[systemKey] != 12) {
            throw Failure(message: "録音前の入力・出力切り替えが不正です")
        }
        guard route.restore().isEmpty, failed == rejectInput, current == original else { throw Failure(message: "入力・出力の復元検証に失敗しました") }
    }
    print("録音入力・出力の切り替えと失敗時の復元: OK（模擬応答）")
    let ssOptions = try Options(["--soundsource", "--test", "Test"])
    guard ssOptions.soundSource, ssOptions.seconds == 10 else { throw Failure(message: "SoundSourceオプションの解釈に失敗しました") }
    for invalidOutput in [false, true] {
        let outputKey = kAudioHardwarePropertyDefaultOutputDevice
        let systemKey = kAudioHardwarePropertyDefaultSystemOutputDevice
        let inputKey = kAudioHardwarePropertyDefaultInputDevice
        var current: [UInt32: AudioDeviceID] = [outputKey: invalidOutput ? 22 : 11, systemKey: 12, inputKey: 13]
        let original = current
        var writes: [UInt32] = []
        let route = try AudioRoute(Device(id: 22, name: "Test", sampleRate: 48000), changeOutput: false,
            read: { current[$0]! }, write: { writes.append($0); current[$0] = $1 })
        var failed = false
        do { try route.activate() } catch { failed = true }
        if !invalidOutput && current[inputKey] != 22 { throw Failure(message: "録音入力が変更されません") }
        guard route.restore().isEmpty, failed == invalidOutput, current == original,
              writes.allSatisfy({ $0 == inputKey }), !invalidOutput || writes.isEmpty else {
            throw Failure(message: "SoundSourceモードで出力先が書き換わりました")
        }
    }
    print("SoundSourceモード: 標準出力・通知音への書き込みなし、入力の復元 OK（模擬応答）")
    // Apple Event参照の構築だけを検証。Musicへの送信・再生は行わない。
    let reference = try MusicControl.object("prop", form: "prop", selector: NSAppleEventDescriptor(typeCode: fourCC("pVol")))
    guard reference.descriptorType == fourCC("obj "),
          reference.forKeyword(fourCC("seld"))?.typeCodeValue == fourCC("pVol") else {
        throw Failure(message: "Music APIオブジェクト参照の検証に失敗しました")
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
        let output = kAudioHardwarePropertyDefaultOutputDevice
        let system = kAudioHardwarePropertyDefaultSystemOutputDevice
        let input = kAudioHardwarePropertyDefaultInputDevice
        var devices: [UInt32: AudioDeviceID] = [output: 11, system: 12, input: 13]
        var restoring = false, recorded = false, completed = false
        var restoredKeys: [String] = [], restoredDevices: [UInt32] = [], errors: [String] = []
        let control = MusicControl(sender: { suite, command, parameters in
            if suite == "hook", command == "Stop" {
                if restoring && scenario == "restore" { throw Failure(message: "停止拒否") }
                return .null()
            }
            let code = parameters[0].1.forKeyword(fourCC("seld"))!.typeCodeValue
            if code == fourCC("pAPD") { return .list() }
            guard let key = settings.keys.first(where: { fourCC($0) == code }) else {
                throw Failure(message: "テスト設定が不正です")
            }
            if command == "getd" { return settings[key]! }
            if restoring {
                restoredKeys.append(key)
                if scenario != "success" && (key == "pRpt" || key == "pVol") { throw Failure(message: "復元拒否") }
            } else if scenario == "prepare" && key == "pMut" {
                restoring = true
                throw Failure(message: "準備失敗")
            }
            settings[key] = parameters[1].1
            return .null()
        })
        let route = try AudioRoute(Device(id: 22, name: "Test", sampleRate: 48000),
            read: { devices[$0]! }, write: { key, value in
                if restoring {
                    restoredDevices.append(key)
                    if scenario != "success" { throw Failure(message: "経路復元拒否") }
                }
                devices[key] = value
            })
        let replies = Pipe()
        if scenario == "restore" {
            Events.active = Events("record","record",output:replies.fileHandleForWriting)
        }
        defer { Events.active = nil }
        var code: Int32 = 0, reason = "", failureCode = ""
        do {
            try withRecordingSettings(music: control, route: route, reportIssue: { errors.append($0) }) {
                recorded = true
                restoring = true
                if let stream = Events.active {
                    stream.saved(1,"fixture.m4a")
                    stream.item(1,"saved","record.saved")
                }
                if scenario == "cancel" { throw Failure(message: "中断", exitCode: 130) }
                if scenario == "record" { throw Failure(message: "録音失敗", exitCode: 7) }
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
                throw Failure(message:"復元失敗時の保存結果が不正です")
            }
            print("PASS T12 restore.failed retains saved audio")
        }
        let expected: [String: (Int32, String)] = [
            "success": (0, ""), "restore": (1, ""), "prepare": (1, "準備失敗"),
            "record": (7, "録音失敗"), "cancel": (130, "中断")
        ]
        let (expectedCode, expectedReason) = expected[scenario]!
        let issueCount = ["success":0, "prepare":4, "restore":6, "record":5, "cancel":5][scenario]!
        guard completed == (scenario == "success"), recorded == (scenario != "prepare"),
              code == expectedCode, scenario != "restore" || failureCode == "restore.failed",
              scenario != "prepare" || failureCode == "music.set.pMut",
              restoredKeys == (scenario == "prepare" ? ["pVol"] : ["pFix", "pRpt", "pShE", "pEQ ", "pMut", "pVol"]),
              restoredDevices == [output, system, input], errors.count == issueCount else {
            throw Failure(message:"録音の設定復元結果を確認できません")
        }
        // Compare injected reasons separately from translated restoration
        // messages. The packaged bilingual test checks each message.
        print("TEST recovery \(scenario) \(reason)")
        for issue in errors { print("TEST issue \(scenario) \(issue)") }
        guard expectedReason.isEmpty || reason.contains(expectedReason) else {
            throw Failure(message: "録音後の復元失敗・元の終了理由の検証に失敗しました: \(scenario)")
        }
    }
    print("録音設定: 正常・複数復元失敗・準備失敗・録音失敗・中断で全項目を復元試行、原因と終了コードを保持 OK（模擬応答）")
    for rejected in ["pEQ ", "pMut"] {
        var values = initialSettings(), attempts: [String] = []
        let control = MusicControl(sender: { suite, command, parameters in
            if suite == "hook" { return .null() }
            guard let ref = parameters.first(where: { $0.0 == "----" })?.1,
                  let selector = ref.forKeyword(fourCC("seld")) else { throw Failure(message: "検証用の参照が不正です") }
            let code = selector.typeCodeValue
            if command == "getd" {
                if code == fourCC("pAPD") { return .list() }
                guard let value = values.first(where: { fourCC($0.key) == code })?.value else {
                    throw Failure(message: "検証用の設定がありません")
                }
                return value
            }
            guard let key = values.keys.first(where: { fourCC($0) == code }),
                  let desired = parameters.first(where: { $0.0 == "data" })?.1 else {
                throw Failure(message: "不要な設定変更を検出しました")
            }
            attempts.append(key)
            if key == rejected { throw Failure(message: "Musicの操作エラー -10001") }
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
            throw Failure(message: "Music設定失敗時の復元検証に失敗しました")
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
                if rejectStop { throw Failure(message: "停止拒否") }
            }
            return .null()
        }
        guard let ref = parameters.first(where: { $0.0 == "----" })?.1 else {
            throw Failure(message: "曲検索の参照がありません")
        }
        if suite == "hook", command == "Play" {
            guard searched, ref.data == track.data,
                  parameters.first(where: { $0.0 == "POne" })?.1.booleanValue == true else {
                throw Failure(message: "別の曲を再生しようとしました")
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
                throw Failure(message: "曲IDの検索条件が不正です")
            }
            searched = true
            let list = NSAppleEventDescriptor.list(); list.insert(track, at: 1); return list
        }
        guard ref.forKeyword(fourCC("from"))?.data == track.data else {
            throw Failure(message: "全曲IDの一括取得または別の曲へのアクセスを検出しました")
        }
        switch ref.forKeyword(fourCC("seld"))?.typeCodeValue {
        case fourCC("pPIS"): return NSAppleEventDescriptor(string: songID)
        case fourCC("pDur"): return NSAppleEventDescriptor(double: 180)
        case fourCC("pStr"), fourCC("pStp"): return NSAppleEventDescriptor(double: 0)
        default: throw Failure(message: "不要な曲情報の取得を検出しました")
        }
    })
    let bounds = try control.start(songID, planned: PlaybackBounds(total: 180))
    guard searched, played, bounds.duration == 180 else { throw Failure(message: "曲ID検索と再生の検証に失敗しました") }
    stopping = true
    try control.finishPlayback()
    try control.finishPlayback()
    guard stopCount == 1 else { throw Failure(message: "録音終了時の停止重複") }
    stopping = false
    _ = try control.start(songID, planned: PlaybackBounds(total: 180))
    stopping = true
    rejectStop = true
    do { try control.finishPlayback() }
    catch let failure as Failure where failure.message == "停止拒否" {}
    rejectStop = false
    try control.finishPlayback()
    try control.finishPlayback()
    guard stopCount == 3 else { throw Failure(message: "次の曲の停止または拒否後の再試行が不正です") }
    print("PASS single Stop per playback and retry after rejection")
    let playlistRef = try MusicControl.object("cPly", form: "indx", selector: NSAppleEventDescriptor(int32: 7))
    var fallbackPlayed = false, fallbackQueries = 0
    let fallback = MusicControl(playlistID: "PLAYLIST", sender: { suite, command, parameters in
        if command == "Stop" { return .null() }
        let ref = parameters.first(where: { $0.0 == "----" })!.1
        if command == "Play" {
            guard ref.data == track.data else { throw Failure(message: "別曲の再生を検出しました") }
            fallbackPlayed = true; return .null()
        }
        if ref.forKeyword(fourCC("form"))?.enumCodeValue == fourCC("test") {
            fallbackQueries += 1
            let result = NSAppleEventDescriptor.list()
            if ref.forKeyword(fourCC("want"))?.typeCodeValue == fourCC("cPly") {
                guard ref.forKeyword(fourCC("seld"))?.forKeyword(fourCC("obj2"))?.stringValue == "PLAYLIST" else {
                    throw Failure(message: "プレイリスト検索のIDが不正です")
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
        default: throw Failure(message: "想定外の情報取得です")
        }
    })
    _ = try fallback.start(songID, planned: PlaybackBounds(stop: 180, total: 180))
    guard fallbackPlayed, fallbackQueries == 3 else { throw Failure(message: "選択プレイリスト内の検索に失敗しました") }
    print("Musicの1曲検索・ID確認・再生要求: OK（模擬応答）")
    print("Music設定の拒否・復元処理: OK")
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
    guard try Data(contentsOf: testLog).isEmpty else { throw Failure(message: "既存ログの再利用に失敗しました") }
    try fm.removeItem(at: logTest.appendingPathComponent("logs"))
    var missingDetected = false
    do { try checkRecordingDirectories(logTest) } catch { missingDetected = (error as? Failure)?.systemCode == ENOENT }
    var detailDetected = false
    do { let unexpected = try logHandle(testLog); try unexpected.close() }
    catch { detailDetected = (error as? Failure)?.systemCode == ENOENT }
    guard missingDetected, detailDetected else { throw Failure(message: "保存先消失・ログ作成失敗の診断検証に失敗しました") }
    print("ログ事前作成・保存先の消失検出・OSエラー詳細: OK")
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
                throw Failure(message: "非同期保存用の音声コピーが破損しました")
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
        throw Failure(message: "期限切れの録音を受け入れました")
    } catch let error as ImportProcessError where error.timedOut {
        guard fm.fileExists(atPath: pcmURL.path), !fm.fileExists(atPath: nativeALAC.path) else {
            throw Failure(message: "期限切れの録音の保存状態が不正です")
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
        throw Failure(message: "アルバム元ディスク・トラックタグを保存できません")
    }
    let recoveredArt = root.appendingPathComponent("recovered-cover.jpg")
    try runFFmpeg(ffmpeg, ["-n", "-i", nativeALAC.path, "-map", "0:v:0", "-c:v", "copy", "-frames:v", "1", recoveredArt.path],
                  log: root.appendingPathComponent("artwork-check.log"))
    guard try Data(contentsOf: recoveredArt) == artData else {
        throw Failure(message: "埋め込んだアートワークが一致しません")
    }
    for url in [pcmURL, nativeALAC] {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) }
        catch { throw Failure(message: "検証ファイルの読込 \(url.lastPathComponent): \(error.localizedDescription)") }
        guard file.length == 96000, file.processingFormat.sampleRate == 48000,
              file.processingFormat.channelCount == 2 else { throw Failure(message: "PCM録音の長さ・音声形式が不正です") }
        let decodedURL = root.appendingPathComponent(url.lastPathComponent + ".f32")
        try runFFmpeg(ffmpeg, ["-n", "-i", url.path, "-map", "0:a:0", "-c:a", "pcm_f32le", "-f", "f32le", decodedURL.path],
                      log: root.appendingPathComponent(url.lastPathComponent + "-decode.log"))
        let decoded = try Data(contentsOf: decodedURL)
        guard decoded.count == 96000 * 2 * 4 else { throw Failure(message: "PCM録音のサンプル数が変わりました") }
        try decoded.withUnsafeBytes { bytes in
            for channel in 0..<2 {
                for frame in 0..<96000 {
                    let expected = Float(0.5 * sin(2 * Double.pi * Double(440 * (channel + 1)) * Double(frame) / 48000))
                    let bits = bytes.loadUnaligned(fromByteOffset: (frame * 2 + channel) * 4, as: UInt32.self).littleEndian
                    guard abs(Float(bitPattern: bits) - expected) < 0.000001 else {
                        throw Failure(message: "PCM録音の左右チャンネルまたは波形が変わりました")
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
    guard gapDetected else { throw Failure(message: "音声の欠落検出に失敗しました") }
    try DirectCapture.testTimeline(in: root)
    print("PCM保存→ALAC変換: 2秒・左右別波形の一致、サンプル欠落検出 OK")
    for (index, source) in ["sine=frequency=440:sample_rate=48000", "anullsrc=r=48000:cl=stereo"].enumerated() {
        let raw = root.appendingPathComponent("\(index).wav")
        let capture = try Capture(ffmpeg: ffmpeg, inputArguments: ["-re", "-f", "lavfi", "-i", source],
            raw: raw, log: root.appendingPathComponent("\(index)-capture.log"),
            progress: root.appendingPathComponent("\(index)-progress.txt"), sampleRate: 48000, safetySeconds: 10)
        defer { _ = capture.stop() }
        try capture.ready(); try wait(0.4)
        guard capture.stop() == 0 else { throw Failure(message: "録音プロセス終了の検証に失敗しました") }
        let encoded = root.appendingPathComponent("00\(index + 1) 日本語.m4a")
        do {
            try encode(ffmpeg, raw: raw, destination: encoded, title: "日本語", artist: "Test", album: "Test", number: 1,
                       log: root.appendingPathComponent("encode.log"), checkLog: root.appendingPathComponent("\(index)-check.log"))
        } catch let error as Failure where index == 1 && error.eventCode == "capture.silent" {
            continue
        }
        guard index == 0 else { throw Failure(message: "無音検出の検証に失敗しました") }
        try runFFmpeg(ffmpeg, ["-i", encoded.path, "-f", "null", "-"], log: root.appendingPathComponent("decode.log"))
        let probe = URL(fileURLWithPath:ffmpeg).deletingLastPathComponent().appendingPathComponent("ffprobe")
        let data = try ImportProcesses.output(probe,["-v","error","-select_streams","a:0","-show_entries",
            "stream=codec_name:format_tags=title","-of","json",encoded.path],timeout:10)
        let info = try JSONSerialization.jsonObject(with:data) as? EventFields
        guard (info?["streams"] as? [EventFields])?.first?["codec_name"] as? String == "alac",
              ((info?["format"] as? EventFields)?["tags"] as? EventFields)?["title"] as? String == "日本語" else { throw Failure(message: "ALAC・タイトルの検証に失敗しました") }
        try testRecordingPublication(encoded, root: root)
    }
    guard safeTitle("A/曲:名前") == "A_曲_名前", safeTitle(String(repeating: "日", count: 200)).utf8.count <= 180 else {
        throw Failure(message: "ファイル名の検証に失敗しました")
    }
    print("検証: OK（録音開始・正常終了・無音検出・ALAC変換・日本語タイトル）")
}
// The catalog test path substitutes only the Apple Event replies and the audio.
// A separate reply file models edits made after the playlist was selected.
func fixtureStart(_ song: Song, number: String, catalog: URL) throws -> PlaybackBounds {
    let file = catalog.appendingPathComponent("playback-\(number).json")
    let reply: [String: Any]
    if try entryInfo(file) != nil {
        guard let fields = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else {
            throw Failure(message: "合成再生情報が不正です")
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
            throw Failure(message: "合成再生で想定外の操作を検出しました")
        }
        if ref.forKeyword(fourCC("form"))?.enumCodeValue == fourCC("test") { return track }
        let key: String
        switch ref.forKeyword(fourCC("seld"))?.typeCodeValue {
        case fourCC("pPIS"): return NSAppleEventDescriptor(string: song.id)
        case fourCC("pDur"): key = "seconds"
        case fourCC("pStr"): key = "start"
        case fourCC("pStp"): key = "stop"
        default: throw Failure(message: "合成再生で想定外の照会を検出しました")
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
        func ranges(_ ordinals: [Int]) -> String {
            var result = [String]()
            var rest = ordinals[...]
            while let first = rest.popFirst() {
                var last = first
                while rest.first == last + 1 { last = rest.removeFirst() }
                result.append(first == last ? number(first) : number(first) + "-" + number(last))
            }
            return result.isEmpty ? "-" : result.joined(separator: ", ")
        }
        let status = cancelled ? "ABORT" : "ERROR"
        if let song = stoppedTrack {
            report(trackMessage(number(song.ordinal), status, song.title, error.localizedDescription))
        } else {
            report("\(status) (\(clean(error.localizedDescription)))")
        }
        guard !targets.isEmpty else { return }
        let rest = targets.filter { !verified.contains($0) && !saved.contains($0) && $0 != stoppedTrack?.ordinal }
        let failed = stoppedTrack != nil && !cancelled ? 1 : 0
        let interrupted = stoppedTrack != nil && cancelled ? 1 : 0
        let label = samples ? ui("試し録音の保存") : ui("保存")
        report(ui("SUMMARY \(label) \(saved.count)曲 [\(ranges(saved.sorted()))] / 失敗 \(failed)曲 / 中断 \(interrupted)曲 / 未処理 \(rest.count)曲 [\(ranges(rest))] / スキップ \(skipped + verified.count)曲"))
        if !verified.isEmpty { report(ui("INFO 再開時に確認済みの完成曲 [\(ranges(verified.sorted()))]")) }
        if let layout { report(ui("INFO 詳細ログ: \(clean(layout.details.path))")) }
        if uncertain || !journalReady {
            report(ui("WARN 保存状態を確定できません。音源、ログ、セッションを残し、再実行前に照合してください。"))
        }
        if samples {
            report(ui("INFO 試し録音は完成曲に含みません。原因を確認し、--test または元の --seconds 指定で再試行してください。--resume は本録音です。"))
        } else if let layout, journalReady {
            report(ui("INFO 原因を確認し、--dry-run --resume で予定を確認してから --resume で本録音を再開してください。指定先: \(clean(layout.journal.path))"))
        }
    }
}

func run(_ outcome: RecordingOutcome) throws {
    ImportProcesses.interrupted = { cancellation.requested }
    guard CommandLine.arguments.count >= 2 else { throw Failure(message: ui("FFmpegのパスがありません")) }
    let ffmpeg = CommandLine.arguments[1]
    var args = Array(CommandLine.arguments.dropFirst(2))
    if args.first == "--events" {
        args.removeFirst()
        let op = args.contains("--dry-run") ? "plan" : args.contains("--resume") ? "resume" :
            (args.contains("--test") || args.contains("--seconds")) ? "test":"record"
        Events.start("record",op)
        guard !args.contains(where: { ["--list","--self-test","--devices","--self-test-flat-output"].contains($0) }) else {
            throw Failure(message:ui("録音対象を指定してください"),exitCode:2)
        }
    }
    let stream = Events.active
    guard !args.contains("-h") else {
        throw Failure(message: ui("-h は先頭に指定してください。保存先の名前が -h なら ./-h を指定してください"), exitCode: 2)
    }
    if args.first == "--self-test-flat-output" {
        args.removeFirst()
        guard let path = args.first else { throw Failure(message: ui("合成ALACを指定してください")) }
        let options = try Options(Array(args.dropFirst()))
        let folder = URL(fileURLWithPath: options.output, isDirectory: true)
        let filename = "002 Second.m4a"
        let source = URL(fileURLWithPath: path).deletingLastPathComponent()
        let tracks = ["First","Second","Third"].enumerated().map { index, title in
            Track(title: title, id: String(index + 1), protected: index == 1, song: true,
                  location: source.appendingPathComponent(title + ".m4a"))
        }
        let playlist = options.seconds == nil ? try PlaylistOutput(id: "Fixture", name: "Fixture", tracks: tracks, output: folder) : nil
        if options.dryRun { try playlist?.preview(); print("002 RECORD Second"); return }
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
        var session = RecordingSession(playlistID: "Fixture", tracks: [], ordinals: [2],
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
    if catalog != nil && (!options.direct || options.showDevices || options.selfTest) { throw Failure(message: ui("合成入力では機器を使用できません")) }
    var loadedSession: RecordingSession?
    var resumeLayout: RecordingLayout?
    var loadedBytes: Data?
    if let path = options.resume {
        let input = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        do {
            let journal = input
            guard try entryInfo(journal).map({ $0.st_mode & S_IFMT == S_IFREG }) == true else {
                throw Failure(message: ui("再開情報ファイルが見つかりません"))
            }
            let bytes = try Data(contentsOf: journal)
            let session = try JSONDecoder().decode(RecordingSession.self, from: bytes)
            loadedSession = session
            loadedBytes = bytes
        } catch { throw Failure(message: ui("再開情報を読めません。指定したJSONファイルを確認してください。\(error.localizedDescription)")) }
        resumeLayout = try RecordingLayout.resume(at: input, session: loadedSession!)
        options.id = loadedSession!.playlistID
        guard let rawKind = loadedSession!.sourceKind, let savedKind = CollectionKind(rawValue: rawKind) else { throw Failure(message: ui("再開情報の対象種類が不正です")) }
        options.kind = savedKind
    }
    if options.selfTest { try selfTest(ffmpeg); return }
    if options.showDevices {
        let all = try devices()
        for device in all { print("\(device.id): \(device.name) / \(device.sampleRate) Hz") }
        if all.isEmpty { throw Failure(message: ui("機器一覧が空です。通常のターミナルから実行してください")) }
        return
    }
    stream?.progress("library")
    let collections = try loadCollections(fixture: catalog)
    if options.list {
        for collection in filteredCollections(collections, kind: options.kind, id: options.id, name: nil) { print(collection.description) }
        return
    }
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
    guard !chosen.isEmpty else { throw Failure(message: ui("指定した範囲に曲がありません")) }
    let width = max(3, String(songs.count).count)
    func prefix(_ s: Song) -> String { String(format: "%0*d", width, s.ordinal) }
    let recordableCount = chosen.filter { $0.recordingSkipReason == nil }.count
    report(ui("INFO \(selected.kind.label): \(selected.name) / 確認: \(chosen.count)曲 / DRM録音対象: \(recordableCount)曲"))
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
            throw Failure(message:ui("旧形式の再開情報です。別の出力先を指定してください"))
        } else {
            playlist = try PlaylistOutput(id: selected.id, name: selected.name, tracks: items, output: parent)
            if let saved = loadedSession?.playlistSignature, saved != playlist?.signature {
                stream?.reason = "resume.mismatch"
                throw Failure(message: ui("再開情報と現在のプレイリストの出力条件が異なります。曲順・再生範囲・音源を確認してください。照合できない場合は、別の出力先で新規録音を開始してください。"))
            }
            for song in chosen {
                if let reason = song.recordingSkipReason { playlist?.omit(prefix(song), reason: "SKIP " + reason) }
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
            throw Failure(message: ui("保存待ち録音が再開対象と一致しません"), eventCode: "resume.mismatch")
        }
        // A sample does not establish album ownership. A recording journal
        // alone cannot restore the exporter's part of the shared manifest.
        let sampleOnly = session.pending == nil && session.finished.values.allSatisfy(\.sample)
            && (!session.finished.isEmpty || session.compilation == nil)
        validate = { saved, completed in
            try layout.destination.verify(layout.audio)
            guard let info = try entryInfo(layout.journal), info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  try Data(contentsOf: layout.journal) == bytes else {
                throw Failure(message: ui("録音セッションが更新されました。再度 --resume を実行してください"), eventCode: "resume.mismatch")
            }
            if session.playlistSignature != nil {
                guard sampleOnly || (saved != nil && saved == session.compilation) else {
                    throw Failure(message: ui("初回のアルバム情報を確認できません。元の .playlist-\(session.playlistID).json を復元するか、別の空の保存先で新規録音を開始してください"), eventCode: "resume.mismatch")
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
                        throw Failure(message: ui("完成済み録音が欠落・変更されています: \(name)"), eventCode: "resume.mismatch")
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
                reason = ui("完成済み録音（本実行時に音声も検証）")
            } else if loadedSession?.pending?.number == prefix(song) {
                code = "resume.pending"
                reason = ui("録音済み（本実行時に保存を再開）")
            }
            if let stream {
                stream.item(song.ordinal,reason == nil ? "planned":"skipped",code,["occurrence":stream.occurrence(song.ordinal)])
                continue
            }
            print("\(prefix(song)) \(reason == nil ? "RECORD" : "SKIP") \(clean(song.title))" + (reason.map { " (" + clean($0) + ")" } ?? ""))
        }
        stream?.summary["remaining"] = recordableCount - matched
        stream?.summary["matched"] = matched
        return
    }
    if recordableCount == 0 {
        if options.seconds == nil { try playlist?.finish() }
        report(ui("INFO 指定範囲にDRM付きと判定された音楽がないため、録音は行いません。"))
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
            throw Failure(message: ui("録音ロック用のフォルダが安全ではありません"))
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
    let target: Device?
    if options.direct {
        target = nil
        report(ui("INFO Music専用の直接録音 / 標準入出力の変更なし"))
    } else {
    let candidates = try devices().filter { $0.name.lowercased().contains("blackhole") }
    if let name = options.device {
        guard let device = candidates.first(where: { $0.name == name }) else { throw Failure(message: ui("指定のBlackHoleがありません: \(name)")) }
        target = device
    } else {
        guard let device = candidates.first(where: { $0.name == "BlackHole 2ch" }) ?? candidates.first else {
            throw Failure(message: ui("BlackHoleが見つかりません。--devices で一覧を確認してください"))
        }
        target = device
    }
    }
    let route = try target.map { try AudioRoute($0, changeOutput: !options.soundSource) }
    if options.soundSource {
        report(ui("INFO SoundSourceモード: MusicだけをSoundSourceで \(target!.name) へ送ってください。Macの標準出力・通知音は変更しません。"))
        report(ui("INFO 終了後、SoundSourceのMusic出力は手動で『リダイレクトなし』に戻してください。"))
    }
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
        catch { report(ui("ERROR 詳細ログをまとめられません: \(error.localizedDescription)")) }
        layout.cleanEmptyWorkspace()
    }
    try layout.collectDetails()  // retain diagnostics left by an abrupt interruption
    let savedAudio = options.seconds == nil ? layout.audio : output
    report(ui("INFO 保存先: \(savedAudio.path)"))
    report(ui("INFO ログ: \(layout.log.path)"))
    report(ui("INFO --resume の指定先: \(layout.journal.path)"))
    if let target { report(ui("INFO 入力: \(target.name) / \(target.sampleRate) Hz / ALAC .m4a")) }
    else { report(ui("INFO 入力: Musicのみ / ALAC .m4a")) }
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
            throw Failure(message: ui("保存待ち録音が再開対象と一致しません"))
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
        return ui("SUMMARY 全対象が完成済みです。録音は行いません。")
    }
    var recorded = 0, skipped = 0
    try withRecordingSettings(music: catalog == nil ? music : nil, route: route) {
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
                if !UIMessage.quiet { report("\(number) SKIP \(clean(song.title)) (\(clean(reason)))") }
                rows.append([number, "SKIP", song.title, "", reason, song.id, String(song.originalDisc), String(song.originalTrack)])
                skipped += 1; try saveLog(); continue
            }
            if let done = session.finished[number], !done.sample {
                if !UIMessage.quiet { report(ui("\(number) SKIP \(clean(song.title)) (完成済み録音を検証済み)")) }
                skipped += 1; continue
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
                    guard let sample = items[song.ordinal - 1].location else { throw Failure(message: ui("合成音源がありません")) }
                    if sample.pathExtension.lowercased() == "caf" {
                        let raw = output.appendingPathComponent("raw/\(number).caf")
                        try fm.copyItem(at: sample, to: raw)
                        try finishCapture(song, prefix: number, ffmpeg: ffmpeg, output: output, raw: raw)
                    } else {
                        try fm.copyItem(at: sample, to: staged)
                    }
                } else {
                    verified = try recordSong(song, prefix: number, ffmpeg: ffmpeg, device: target,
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
                recorded += 1
                if !UIMessage.quiet { report("\(number) SAVED \(filename)") }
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
                playlist?.omit(number, reason: status)
                outcome.stoppedTrack = song
                if session.pending != nil { outcome.uncertain = true }
                if stream != nil { report(trackMessage(number, status, song.title, error.localizedDescription)) }
                rows.append([number, status, song.title, "", error.localizedDescription, song.id, String(song.originalDisc), String(song.originalTrack)])
                do { try saveLog() }
                catch { report(ui("ERROR (録音ログを保存できません: \(clean(error.localizedDescription)))")) }
                throw error
            }
        }
    }
    return ui("SUMMARY 完了: 録音 \(recorded)曲 / スキップ \(skipped)曲\nINFO 保存先: \(savedAudio.path)")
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
    guard rejected else { throw Failure(message: "録音の二重起動を拒否できません") }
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
          albumRestored.tracks[0].trackNumber == 3 else { throw Failure(message: "アルバム再開情報テスト失敗") }
    try validateSession(albumRestored, songs: [albumSong])
    var mismatch = false
    do { try validateSession(state, songs: [Song(ordinal: 1, title: "B", id: "DEF", artist: "", album: "", planned: PlaybackBounds(total: 1), musical: true)]) }
    catch { mismatch = true }
    guard mismatch else { throw Failure(message: "プレイリスト変更を検出できません") }
    let file = root.appendingPathComponent("001 A.m4a")
    try Data("fixture".utf8).write(to: file)
    let done = FinishedRecording(filename: file.lastPathComponent, sha256: try recordingDigest(file), sample: false)
    try verifyFinished(done, expectedName: file.lastPathComponent, output: root)
    try Data("changed".utf8).write(to: file)
    var changed = false
    do { try verifyFinished(done, expectedName: file.lastPathComponent, output: root) } catch { changed = true }
    guard changed else { throw Failure(message: "完成ファイルの変更を検出できません") }
    state.finished["001"] = FinishedRecording(filename: file.lastPathComponent, sha256: done.sha256, sample: true)
    let restored = try JSONDecoder().decode(RecordingSession.self, from: JSONEncoder().encode(state))
    guard restored.finished["001"]?.sample == true else { throw Failure(message: "試し録音の状態が失われました") }
    _ = try Options(["--resume", root.path])
    for args in [["--resume", root.path, "name"], ["--resume", root.path, "--test"], ["--resume", root.path, "--output", "x"]] {
        var failed = false
        do { _ = try Options(args) } catch { failed = true }
        guard failed else { throw Failure(message: "再開と他オプションの競合を検出できません") }
    }
    let artwork = root.appendingPathComponent("raw/001-artwork.png")
    try fm.createDirectory(at: artwork.deletingLastPathComponent(), withIntermediateDirectories: true)
    let imageBytes = Data("previous take".utf8)
    try imageBytes.write(to: artwork, options: .withoutOverwriting)
    try recoverRecordingFiles(output: root, number: "001", title: "A")
    let recovery = root.appendingPathComponent("recovery")
    guard let archive = try fm.contentsOfDirectory(at: recovery, includingPropertiesForKeys: nil).first,
          try Data(contentsOf: archive.appendingPathComponent(artwork.lastPathComponent)) == imageBytes else {
        throw Failure(message: "中断した録音の画像を退避できません")
    }
    guard !fm.fileExists(atPath: file.path),
          try fm.contentsOfDirectory(atPath: root.appendingPathComponent("recovery").path).count == 1 else {
        throw Failure(message: "未完了ファイルの退避に失敗しました")
    }
    print("録音ロック・解放・再開情報・曲変更・完成ファイル変更・SAMPLE区別・退避: OK")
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
    guard let retry = restored.pending else { throw Failure(message: "保存待ち録音が復元できません") }

    func mustReject(_ body: () throws -> Void) throws {
        do { try body() } catch { return }
        throw Failure(message: "共有保存先の衝突・変更を検出できません")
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
          !fm.fileExists(atPath: scratchLog.path) else { throw Failure(message: "曲の診断ログをまとめられません") }
    let savedLog = root.appendingPathComponent("original log")
    try fm.moveItem(at: layout.log, to: savedLog)
    let replacement = Data("user file".utf8)
    try replacement.write(to: layout.log)
    try mustReject { try layout.save(state, previous: &previous) }
    guard try Data(contentsOf: layout.log) == replacement else { throw Failure(message: "既存のログを上書きしました") }
    try fm.removeItem(at: layout.log)
    try fm.moveItem(at: savedLog, to: layout.log)
    let foreign = Data("another track".utf8)
    try foreign.write(to: file)
    try mustReject { try publishRecording(retry, expectedName: filename, layout: resumed) }
    guard try Data(contentsOf: file) == foreign else { throw Failure(message: "他のファイルが変更されました") }
    try fm.removeItem(at: file)
    try fm.createSymbolicLink(atPath: file.path, withDestinationPath: "missing")
    try mustReject { try publishRecording(retry, expectedName: filename, layout: resumed) }
    guard try fm.destinationOfSymbolicLink(atPath: file.path) == "missing" else { throw Failure(message: "リンクが変更されました") }
    try fm.removeItem(at: file)
    try publishRecording(retry, expectedName: filename, layout: resumed)
    try publishRecording(retry, expectedName: filename, layout: resumed) // crash after rename, before journal commit
    guard try recordingDigest(file) == expected, try fm.contentsOfDirectory(atPath: folder.path).filter({ $0.hasSuffix(".m4a") }) == [filename] else {
        throw Failure(message: "完成音源の直下保存に失敗しました")
    }
    try fm.moveItem(at: file, to: root.appendingPathComponent("keep-original"))
    try fm.copyItem(at: source, to: file) // same bytes, different owner
    try mustReject { try publishRecording(retry, expectedName: filename, layout: resumed) }
    try recoverRecordingFiles(output: resumed.workspace, number: "002", title: "Second")
    guard try recordingDigest(file) == expected else { throw Failure(message: "再開時に他の音源が移動されました") }
    try fm.moveItem(at: folder, to: root.appendingPathComponent("original folder"))
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    try mustReject { _ = try RecordingLayout.resume(at: layout.journal, session: restored) }
    print("録音の直下保存・既存音源/リンクの保護・確定前後の再開・保存先の入替: OK")
}
