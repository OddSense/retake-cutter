import AVFoundation

/// The sound of the new video: the same stretches as the picture, with the joins blended over a hundredth of a second.
/// Cutting a sound wave dead makes a click even when both sides are the same sound.
final class SoundStream: @unchecked Sendable {
    private static let blend = 0.010
    private static let chunk = 4096

    private let recording: Recording
    private let track: AVAssetTrack
    private let rate: Double
    private let channels: Int
    private let format: CMAudioFormatDescription
    let settings: [String: Any]

    private var parts: [(from: Double, samples: Int)] = []
    private var part = 0, done = 0, written = 0
    private var source: Source?
    /// What the last piece would have gone on with.
    private var tail: [Float] = []

    init?(_ recording: Recording, _ track: AVAssetTrack, _ description: CMFormatDescription) {
        guard let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee, basic.mSampleRate > 0, basic.mChannelsPerFrame > 0 else { return nil }
        self.recording = recording
        self.track = track
        rate = min(basic.mSampleRate, 48000)
        // Every player understands stereo. Game sound is never more than that.
        channels = min(Int(basic.mChannelsPerFrame), 2)
        var plain = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
                                                mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var made: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &plain, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &made)
        guard let made else { return nil }
        format = made
        settings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                    AVEncoderBitRateKey: (rate < 40000 ? 64000 : 160_000) * channels]
    }

    /// Times in seconds: where each piece starts in the recording, how long it is, and where it goes.
    func plan(_ pieces: [(from: Double, length: Double, at: Double)]) {
        // Rounded from the start of the video, so the sound can't slowly run away from the picture.
        parts = pieces.map { ($0.from, Int((($0.at + $0.length) * rate).rounded()) - Int(($0.at * rate).rounded())) }
    }

    func next() throws -> CMSampleBuffer? {
        while part < parts.count && done >= parts[part].samples {
            tail = try source?.read(Int(SoundStream.blend * rate)) ?? []
            source = nil
            part += 1
            done = 0
        }
        guard part < parts.count else { return nil }
        if source == nil { source = try Source(recording.asset, track, from: parts[part].from, rate: rate, channels: channels) }
        let count = min(SoundStream.chunk, parts[part].samples - done)
        var samples = try source!.read(count)
        let blending = tail.count / channels
        if done < blending {
            for i in done..<min(blending, done + count) {
                let new = (Float(i) + 0.5) / Float(blending)
                for c in 0..<channels {
                    let at = (i - done) * channels + c
                    samples[at] = samples[at] * new + tail[i * channels + c] * (1 - new)
                }
            }
        }
        done += count
        defer { written += count }
        return try wrap(samples, count)
    }

    private func wrap(_ samples: [Float], _ count: Int) throws -> CMSampleBuffer {
        let bytes = samples.count * 4
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block else { throw CutterError.failed("Out of memory.") }
        _ = samples.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
                                                             presentationTimeStamp: CMTime(value: CMTimeValue(written), timescale: CMTimeScale(rate)),
                                                             packetDescriptions: nil, sampleBufferOut: &sample)
        guard let sample else { throw CutterError.failed("Couldn't write the sound.") }
        return sample
    }

    /// Reads a track from one moment on. Silent where the recording has no sound.
    private final class Source {
        private let reader: AVAssetReader
        private let output: AVAssetReaderTrackOutput
        private let channels: Int, rate: Double
        /// The sample to hand out next, and the first one waiting. Counted from the start of the recording.
        private var position: Int, waitingFrom = 0
        private var waiting: [Float] = []
        private var ended = false

        init(_ asset: AVAsset, _ track: AVAssetTrack, from: Double, rate: Double, channels: Int) throws {
            self.channels = channels
            self.rate = rate
            position = Int((from * rate).rounded())
            reader = try AVAssetReader(asset: asset)
            // A little early, because compressed sound needs a run-up to decode right.
            reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, from - 0.25), preferredTimescale: 90000), end: .positiveInfinity)
            output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels])
            output.alwaysCopiesSampleData = false
            reader.add(output)
            guard reader.startReading() else { throw CutterError.failed("The sound can't be read.") }
        }

        deinit { reader.cancelReading() }

        func read(_ count: Int) throws -> [Float] {
            var result = [Float](repeating: 0, count: count * channels)
            var filled = 0
            while filled < count {
                if waiting.isEmpty { try refill() }
                if waiting.isEmpty { break }
                let have = waiting.count / channels
                let from = position + filled - waitingFrom
                if from < 0 {
                    // Silence until the next bit of sound.
                    filled += min(-from, count - filled)
                } else if from >= have {
                    waiting = []
                } else {
                    let take = min(have - from, count - filled)
                    for i in 0..<take * channels { result[filled * channels + i] = waiting[from * channels + i] }
                    filled += take
                }
            }
            position += count
            return result
        }

        private func refill() throws {
            while !ended {
                guard let sample = output.copyNextSampleBuffer() else {
                    if reader.status == .failed { throw CutterError.failed("The sound can't be read.") }
                    ended = true
                    return
                }
                guard let block = sample.dataBuffer, sample.numSamples > 0 else { continue }
                var bytes = [Float](repeating: 0, count: sample.numSamples * channels)
                let size = min(bytes.count * 4, CMBlockBufferGetDataLength(block))
                _ = bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress!) }
                waitingFrom = Int((sample.presentationTimeStamp.seconds * rate).rounded())
                waiting = bytes
                return
            }
        }
    }
}
