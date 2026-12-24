import AVFoundation

/// The sound of the new video: the same stretches as the picture, with the joins blended over a hundredth of a second.
/// Cutting a sound wave dead makes a click even when both sides are the same sound.
final class SoundStream: @unchecked Sendable {
    /// Where a piece starts in the recording, how long it is in the new video and where it goes, all in seconds.
    struct Stretch {
        let from: Double, length: Double, at: Double
        /// How fast the game was running for it, 1 being the usual.
        let speed: Double
        /// Whether it comes after a cut. If not, only the speed changes, and the sound goes on where it was.
        let cut: Bool
    }

    private static let blend = 0.010, softBlend = 0.003
    private static let chunk = 4096

    private let recording: Recording
    private let track: AVAssetTrack
    private let rate: Double
    private let channels: Int
    private let format: CMAudioFormatDescription
    let settings: [String: Any]

    private var parts: [(stretch: Stretch, samples: Int)] = []
    private var part = 0, done = 0, written = 0
    private var source: ((Int) throws -> [Float])?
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

    func plan(_ pieces: [Stretch]) {
        // Rounded from the start of the video, so the sound can't slowly run away from the picture.
        parts = pieces.map { ($0, Int((($0.at + $0.length) * rate).rounded()) - Int(($0.at * rate).rounded())) }
    }

    func next() throws -> CMSampleBuffer? {
        while part < parts.count && done >= parts[part].samples {
            let blend = part + 1 < parts.count && !parts[part + 1].stretch.cut ? SoundStream.softBlend : SoundStream.blend
            tail = try source?(Int(blend * rate)) ?? []
            source = nil
            part += 1
            done = 0
        }
        guard part < parts.count else { return nil }
        if source == nil {
            let stretch = parts[part].stretch, slow = stretch.speed != 1
            let start = Int((stretch.from * rate).rounded(slow ? .down : .toNearestOrAwayFromZero)) - (slow ? Faster.reach(stretch.speed) : 0)
            let plain = try Source(recording.asset, track, from: start, rate: rate, channels: channels)
            if slow {
                let faster = Faster(plain, stretch.speed, first: stretch.from * rate - Double(start), channels)
                source = faster.read
            } else {
                source = plain.read
            }
        }
        let count = min(SoundStream.chunk, parts[part].samples - done)
        var samples = try source!(count)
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

    /// Slow motion's sound at its usual speed. The game played it slower and that much deeper, so playing it faster again
    /// gives back exactly what it would have been. Every new sample lies somewhere between the recorded ones, and is
    /// put together from all of those around it (a "windowed sinc"), without what's too high to be heard at this speed.
    private final class Faster {
        /// How many samples of the new video each one takes into account, to either side.
        private static let width = 16, steps = 512, keeps = 0.94
        /// The weight of a sample by how far away it is.
        private static let weights: [Float] = (0...width * steps + 1).map { n in
            let x = Double(n) / Double(steps), y = x * keeps * .pi, w = Double.pi * min(1, x / Double(width))
            return Float((n == 0 ? 1 : sin(y) / y) * (0.42 + 0.5 * cos(w) + 0.08 * cos(2 * w)))
        }

        static func reach(_ speed: Double) -> Int { Int((Double(width) / speed).rounded(.up)) + 1 }

        private let source: Source
        private let speed: Double, first: Double
        private let channels: Int
        private var done = 0
        /// Recorded samples, and the number of the first one that's still there.
        private var near: [Float] = [], nearFrom = 0

        /// `first` is where the first new sample lies, counted from where the source starts.
        init(_ source: Source, _ speed: Double, first: Double, _ channels: Int) {
            (self.source, self.speed, self.first, self.channels) = (source, speed, first, channels)
        }

        func read(_ count: Int) throws -> [Float] {
            let reach = Double(Faster.width) / speed
            func place(_ n: Int) -> Double { first + Double(done + n) / speed }
            let start = Int((place(0) - reach).rounded(.up)), end = Int((place(max(0, count - 1)) + reach).rounded(.down)) + 1
            // Nothing can be left out that hasn't been read yet.
            let gone = min(near.count / channels, max(0, start - nearFrom))
            near.removeFirst(gone * channels)
            nearFrom += gone
            let missing = end - nearFrom - near.count / channels
            if missing > 0 { near += try source.read(missing) }
            var result = [Float](repeating: 0, count: count * channels)
            let steps = Float(Faster.steps), channels = channels
            near.withUnsafeBufferPointer { near in
                Faster.weights.withUnsafeBufferPointer { weights in
                    result.withUnsafeMutableBufferPointer { result in
                        for n in 0..<count {
                            let place = place(n), from = Int((place - reach).rounded(.up)), to = Int((place + reach).rounded(.down))
                            var left: Float = 0, right: Float = 0, sum: Float = 0
                            for i in from...to {
                                let far = Float(abs(Double(i) - place) * speed) * steps, cell = Int(far), part = far - Float(cell)
                                let weight = weights[cell] * (1 - part) + weights[cell + 1] * part, at = (i - nearFrom) * channels
                                sum += weight
                                left += near[at] * weight
                                if channels > 1 { right += near[at + 1] * weight }
                            }
                            result[n * channels] = left / sum
                            if channels > 1 { result[n * channels + 1] = right / sum }
                        }
                    }
                }
            }
            done += count
            return result
        }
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

        /// `from` counts samples from the start of the recording.
        init(_ asset: AVAsset, _ track: AVAssetTrack, from: Int, rate: Double, channels: Int) throws {
            self.channels = channels
            self.rate = rate
            position = from
            reader = try AVAssetReader(asset: asset)
            // A little early, because compressed sound needs a run-up to decode right.
            reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, Double(from) / rate - 0.25), preferredTimescale: 90000), end: .positiveInfinity)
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
