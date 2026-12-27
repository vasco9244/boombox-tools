import AudioToolbox
import CryptoKit
import Foundation

// Fixed 0.2 s of mono silence, ffmpeg -f lavfi -i anullsrc=r=44100:cl=mono -t 0.2 -f adts.
// Do not involve the encoder under test or the product scanner here.
let encoded = "//FQQAOf/N4CAExhdmM2My4yNC4xMDAAAABADv/xUEABf/wAACAH//FQQAF//AAAIAf/8VBAAX/8AAAgB//xUEABf/wAACAH//FQQAF//AAAIAf/8VBAAX/8AAAgB//xUEABf/wAACAH//FQQAF//AAAIAf/8VBAAX/8AAAgBw=="
guard let data = Data(base64Encoded: encoded),
      SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() ==
        "94095e4dcf6d2ff6fbc3bd18f7886830eb27cdc0a79b96ad119983c53bd63425" else {
    fatalError("Invalid ADTS fixture")
}
let url = URL(fileURLWithPath: CommandLine.arguments[1])
try data.write(to: url, options: .withoutOverwriting)
var file: AudioFileID?
let opened = AudioFileOpenURL(url as CFURL, .readPermission, 0, &file)
var codec = kAudioFormatMPEG4AAC, decoderBytes: UInt32 = 0
let query = AudioFormatGetPropertyInfo(kAudioFormatProperty_Decoders,
    UInt32(MemoryLayout.size(ofValue: codec)), &codec, &decoderBytes)
print("AudioFileOpenURL=\(opened) decoderQuery=\(query) decoderBytes=\(decoderBytes)")
guard opened == noErr, let file, query == noErr, decoderBytes > 0 else { exit(77) }
var reader: ExtAudioFileRef?
let wrap = ExtAudioFileWrapAudioFileID(file, false, &reader)
print("wrap=\(wrap)")
guard wrap == noErr, let reader else { exit(77) }
var pcm = AudioStreamBasicDescription(mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM,
    mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
    mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
    mBitsPerChannel: 16, mReserved: 0)
let setFormat = ExtAudioFileSetProperty(reader, kExtAudioFileProperty_ClientDataFormat,
    UInt32(MemoryLayout.size(ofValue: pcm)), &pcm)
print("setPCM=\(setFormat)")
guard setFormat == noErr else { exit(77) }
var samples = [Int16](repeating: 0, count: 1024)
var frames: UInt32 = 1024
let readStatus = samples.withUnsafeMutableBytes { bytes -> OSStatus in
    var buffer = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
        mNumberChannels: 1, mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress))
    return ExtAudioFileRead(reader, &frames, &buffer)
}
print("read=\(readStatus) frames=\(frames)")
guard ExtAudioFileDispose(reader) == noErr, AudioFileClose(file) == noErr else { exit(1) }
guard readStatus == noErr, frames > 0 else { exit(77) }
