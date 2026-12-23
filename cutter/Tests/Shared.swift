import AVFoundation

func readSound(_ asset: AVAsset, _ track: AVAssetTrack, _ from: Double, _ seconds: Double) -> [Float] {
    let reader = try! AVAssetReader(asset: asset)
    reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, from - 0.25), preferredTimescale: 90000), duration: CMTime(seconds: seconds + 1, preferredTimescale: 90000))
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2])
    reader.add(output); reader.startReading()
    var all = [Float](repeating: 0, count: Int(seconds * 48000) * 2)
    let zero = Int((from * 48000).rounded())
    while let s = output.copyNextSampleBuffer() {
        guard let block = s.dataBuffer else { continue }
        var part = [Float](repeating: 0, count: s.numSamples * 2)
        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: part.count * 4, destination: &part)
        let start = (Int((s.presentationTimeStamp.seconds * 48000).rounded()) - zero) * 2
        for i in 0..<part.count where start + i >= 0 && start + i < all.count { all[start + i] = part[i] }
    }
    return all
}

func wrap(_ samples: [Float], at: Int) -> CMSampleBuffer {
    var d = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
    var f: CMAudioFormatDescription?; CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &f)
    var b: CMBlockBuffer?; CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: samples.count * 4, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: samples.count * 4, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &b)
    _ = samples.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: b!, offsetIntoDestination: 0, dataLength: samples.count * 4) }
    var s: CMSampleBuffer?; CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: b!, formatDescription: f!, sampleCount: samples.count / 2, presentationTimeStamp: CMTime(value: CMTimeValue(at), timescale: 48000), packetDescriptions: nil, sampleBufferOut: &s)
    return s!
}
