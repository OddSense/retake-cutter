import AVFoundation
import VideoToolbox

/// Puts the new video together out of the recording's own compressed frames, so almost nothing gets compressed again.
///
/// A compressed frame only says what changed since the ones before it, so a copy can only start at a full picture, and
/// recorders put one in about every second. What's between a cut and the next full picture is compressed anew, and
/// everything else is copied as it is: many times faster, and without losing any quality.
final class Splicer: @unchecked Sendable {
    /// One compressed frame of the recording, in the order they're stored.
    private struct Stored {
        let time: CMTime
        /// Nothing after it needs anything from before it.
        var full: Bool
    }

    /// A frame of the recording, and which frame of the new video it becomes.
    private struct Shown {
        let stored: Int
        let slot: Int
    }

    private enum Stretch {
        case copy(Range<Int>)
        case anew([Shown])
    }

    private let recording: Recording
    private let total: Int
    private var stored: [Stored] = []
    private var stretches: [Stretch] = []
    /// By stored frame, for each stretch that's copied: the frame of the new video.
    private var slots: [[Int: Int]] = []
    /// How long every frame of the new video stays up, by where it starts.
    private var lasts: [Int: Int] = [:]

    // Times are counted finer than whole frames, because the order frames are stored in needs times in between.
    private static let parts: CMTimeScale = 20
    private var clock: CMTimeScale { recording.frame.timescale * Splicer.parts }
    private func time(_ parts: Int) -> CMTime { CMTime(value: CMTimeValue(parts) * recording.frame.value, timescale: clock) }

    /// Nil if this kind of recording can't be copied.
    init?(_ recording: Recording, _ pieces: [(keep: Keep, start: Int, frames: Int)], total: Int) {
        self.recording = recording
        self.total = total
        guard Splicer.codec(recording) != nil, let cursor = recording.video.makeSampleCursorAtFirstSampleInDecodeOrder() else { return nil }
        repeat {
            stored.append(Stored(time: cursor.presentationTimeStamp, full: cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue))
        } while cursor.stepInDecodeOrder(byCount: 1) == 1
        guard stored.count > 1, stored[0].full else { return nil }
        // With some recorders, frames stored after a full picture still belong before it. Copying can't start there.
        var latest = CMTime.negativeInfinity
        for i in stored.indices {
            if stored[i].time < latest { stored[i].full = false }
            latest = max(latest, stored[i].time)
        }
        var earliest = CMTime.positiveInfinity
        for i in stored.indices.reversed() {
            if stored[i].time > earliest { stored[i].full = false }
            earliest = min(earliest, stored[i].time)
        }
        let order = stored.indices.sorted { stored[$0].time < stored[$1].time }
        // If the recorder had no frames for the time that's cut out, the ones on either side follow each other directly,
        // and the cut needs nothing but new times.
        var runs: [(shown: [Shown], next: Int)] = []
        for piece in pieces {
            let first = order.partitioningIndex { stored[$0].time.seconds > piece.keep.firstFrame - recording.frameSeconds / 8 }
            let shown = frames(piece.keep, start: piece.start, frames: piece.frames, order[first...])
            guard !shown.isEmpty else { continue }
            if piece.keep.speed != 1 {
                // Hardly anything can be copied out of slow motion, as most of its frames go. A little at a time, or all of
                // it would have to fit into memory.
                for from in stride(from: 0, to: shown.count, by: 240) { runs.append((Array(shown[from..<min(from + 240, shown.count)]), -1)) }
            } else if let last = runs.last, last.next == first {
                runs[runs.count - 1] = (last.shown + shown, first + shown.count)
            } else {
                runs.append((shown, first + shown.count))
            }
        }
        for run in runs { plan(run.shown) }
        let all = (stretches.enumerated().flatMap { n, stretch -> [Int] in
            switch stretch {
            case .copy: Array(slots[n].values)
            case .anew(let frames): frames.map(\.slot)
            }
        }).sorted()
        guard all.first == 0 else { return nil }
        for (n, slot) in all.enumerated() { lasts[slot] = (n + 1 < all.count ? all[n + 1] : total) - slot }
    }

    private static func codec(_ recording: Recording) -> CMVideoCodecType? {
        switch CMFormatDescriptionGetMediaSubType(recording.format) {
        case kCMVideoCodecType_H264: kCMVideoCodecType_H264
        case kCMVideoCodecType_HEVC, kCMVideoCodecType_HEVCWithAlpha: kCMVideoCodecType_HEVC
        default: nil
        }
    }

    /// The frames of one kept piece.
    private func frames(_ keep: Keep, start: Int, frames: Int, _ order: ArraySlice<Int>) -> [Shown] {
        let frame = recording.frameSeconds
        var shown: [Shown] = [], last = -1
        if keep.speed != 1 {
            // Whichever picture is nearest to the moment that each frame of the new video stands for.
            var at = order.startIndex
            for slot in start..<start + frames where at < order.endIndex {
                let moment = keep.moment(Double(slot) * frame)
                while at + 1 < order.endIndex, case let next = stored[order[at + 1]].time.seconds, next <= moment + frame / 2, next < keep.to - frame * 0.48 { at += 1 }
                if shown.last?.stored != order[at] { shown.append(Shown(stored: order[at], slot: slot)) }
            }
            return shown
        }
        for i in order {
            // The recorder's times wobble by a few milliseconds. On an even beat, every frame gets its own turn.
            let slot = max(last + 1, Int(((stored[i].time.seconds - keep.from) / frame - 0.02).rounded()))
            guard slot < frames, stored[i].time.seconds < keep.to - frame * 0.48 else { break }
            shown.append(Shown(stored: i, slot: start + slot))
            last = slot
        }
        // The first one may have come up before the piece starts, but it's there from its first moment on.
        if !shown.isEmpty { shown[0] = Shown(stored: shown[0].stored, slot: start) }
        return shown
    }

    /// Decides which frames are copied and which are made anew.
    private func plan(_ shown: [Shown]) {
        guard let first = shown.firstIndex(where: { stored[$0.stored].full }) else { return add(.anew(shown)) }
        // As far as every frame stored up to there is also shown by then.
        let from = shown[first].stored
        let place = Dictionary(uniqueKeysWithValues: shown.enumerated().map { ($1.stored, $0) })
        var to = from, reach = first - 1
        for i in from..<stored.count {
            guard let at = place[i] else { break }
            reach = max(reach, at)
            if reach - first == i - from { to = i + 1 }
        }
        let after = first + (to - from)
        guard to - from > 8 else { return add(.anew(shown)) }
        if first > 0 { add(.anew(Array(shown[..<first]))) }
        add(.copy(from..<to), Dictionary(uniqueKeysWithValues: shown[first..<after].map { ($0.stored, $0.slot) }))
        if after < shown.count { add(.anew(Array(shown[after...]))) }
    }

    private func add(_ stretch: Stretch, _ where: [Int: Int] = [:]) {
        stretches.append(stretch)
        slots.append(`where`)
    }

    /// How many frames are made anew, out of all of them.
    var anew: Int { stretches.reduce(0) { if case .anew(let frames) = $1 { $0 + frames.count } else { $0 } } }

    func makeInput() -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: recording.format)
        input.expectsMediaDataInRealTime = false
        input.transform = recording.transform
        input.mediaTimeScale = clock
        return input
    }

    // MARK: Handing out the frames

    private var stretch = 0
    private var ready: [CMSampleBuffer] = []
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var next = 0
    /// Where the last frame handed out was stored.
    private var before = -1
    private var done = 0
    private var workers: Workers?

    var progress: Double { Double(done) / Double(max(1, lasts.count)) }

    /// The next compressed frame of the new video, in the order they're stored.
    func sample() throws -> CMSampleBuffer? {
        if workers == nil { workers = Workers(stretches.map { if case .anew(let frames) = $0 { { try self.compress(frames) } } else { nil } }) }
        while ready.isEmpty {
            guard stretch < stretches.count else { return nil }
            switch stretches[stretch] {
            case .anew:
                ready = try finish(workers!.result(stretch)).reversed()
                stretch += 1
            case .copy(let range):
                ready = try copy(range).reversed()
                if ready.isEmpty {
                    reader?.cancelReading()
                    reader = nil
                    stretch += 1
                }
            }
        }
        done += 1
        return ready.removeLast()
    }

    /// The next few frames of a stretch, up to a point where nothing that's still to come is shown earlier.
    private func copy(_ range: Range<Int>) throws -> [CMSampleBuffer] {
        if reader == nil {
            let reader = try AVAssetReader(asset: recording.asset)
            reader.timeRange = CMTimeRange(start: stored[range.lowerBound].time, end: .positiveInfinity)
            let output = AVAssetReaderTrackOutput(track: recording.video, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            reader.add(output)
            guard reader.startReading() else { throw CutterError.unreadable }
            self.reader = reader
            self.output = output
            next = range.lowerBound
        }
        var samples: [CMSampleBuffer] = [], at: [Int] = []
        let places = slots[stretch]
        while next < range.upperBound {
            guard let sample = output!.copyNextSampleBuffer() else { throw CutterError.failed("Part of the recording can't be read.") }
            guard CMSampleBufferGetNumSamples(sample) > 0, CMSampleBufferGetDataBuffer(sample) != nil else { continue }
            // Reading may begin at an earlier full picture.
            if samples.isEmpty, next == range.lowerBound, sample.presentationTimeStamp != stored[next].time { continue }
            guard CMSampleBufferGetNumSamples(sample) == 1, sample.presentationTimeStamp == stored[next].time, let slot = places[next] else {
                throw CutterError.failed("The recording can't be copied.")
            }
            samples.append(sample)
            at.append(slot)
            next += 1
            if at.count >= 30, next < range.upperBound, stored[next].full { break }
        }
        return try retime(samples, at)
    }

    /// Gives compressed frames their time in the new video. `slots` in the order the frames are stored.
    private func retime(_ samples: [CMSampleBuffer], _ slots: [Int]) throws -> [CMSampleBuffer] {
        // A frame has to be stored before it's shown, and before every frame after it. So each one is stored at the time
        // the earliest frame from there on is shown, and those that share one are spread out in front of it.
        var due = slots.map { $0 * Int(Splicer.parts) }
        for i in due.indices.dropLast().reversed() { due[i] = min(due[i], due[i + 1]) }
        var result: [CMSampleBuffer] = []
        var i = 0
        while i < samples.count {
            var end = i
            while end + 1 < samples.count, due[end + 1] == due[i] { end += 1 }
            for n in i...end {
                let left = end - n
                let stored = left == 0 ? due[i] : max(before + 1, due[i] - left * max(1, min(Int(Splicer.parts) / 2, (due[i] - before) / (end - i + 1))))
                var timing = CMSampleTimingInfo(duration: time(lasts[slots[n], default: 1] * Int(Splicer.parts)),
                                                presentationTimeStamp: time(slots[n] * Int(Splicer.parts)), decodeTimeStamp: time(stored))
                var copy: CMSampleBuffer?
                CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: samples[n], sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy)
                guard let copy else { throw CutterError.failed("Out of memory.") }
                result.append(copy)
                before = stored
            }
            i = end + 1
        }
        return result
    }

    // MARK: Compressing

    /// Compressed frames, still with their place in the new video as their time.
    private func compress(_ frames: [Shown]) throws -> [CMSampleBuffer] {
        let reader = try AVAssetReader(asset: recording.asset)
        let from = stored[frames[0].stored].time, to = stored[frames.last!.stored].time
        reader.timeRange = CMTimeRange(start: from, end: to + CMTime(value: 1, timescale: 1000))
        let output = AVAssetReaderTrackOutput(track: recording.video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: recording.pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw CutterError.unreadable }
        defer { reader.cancelReading() }

        let session = try makeSession()
        defer { VTCompressionSessionInvalidate(session) }
        let result = Box<[CMSampleBuffer]>([]), failed = Box(false), lock = NSLock()
        var n = 0
        while n < frames.count, let sample = output.copyNextSampleBuffer() {
            guard let image = sample.imageBuffer else { continue }
            let due = stored[frames[n].stored].time
            if sample.presentationTimeStamp < due { continue }
            guard sample.presentationTimeStamp == due else { throw CutterError.failed("Part of the recording can't be read.") }
            let status = VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: beat(frames[n].slot), duration: .invalid,
                                                         frameProperties: n == 0 ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil, infoFlagsOut: nil) { status, _, sample in
                lock.withLock { if status == noErr, let sample { result.value.append(sample) } else { failed.value = true } }
            }
            guard status == noErr else { throw CutterError.failed("The video can't be compressed (\(status)).") }
            n += 1
        }
        VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        guard !failed.value, result.value.count == frames.count else { throw CutterError.failed("The video can't be compressed.") }
        return result.value
    }

    private func finish(_ samples: [CMSampleBuffer]) throws -> [CMSampleBuffer] {
        try retime(samples.map(fitting), samples.map { Int(($0.presentationTimeStamp.seconds / beat(1).seconds).rounded()) })
    }

    /// A place in the new video as a real time. The encoder divides its data by how fast the frames follow each other, so
    /// with made up times the picture turns soft.
    private func beat(_ slot: Int) -> CMTime {
        CMTime(value: CMTimeValue(slot) * 1000, timescale: CMTimeScale((1000 / recording.frameSeconds).rounded()))
    }

    private func makeSession() throws -> VTCompressionSession {
        var made: VTCompressionSession?
        VTCompressionSessionCreate(allocator: nil, width: Int32(recording.size.width), height: Int32(recording.size.height), codecType: Splicer.codec(recording)!,
                                   encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &made)
        guard let made else { throw CutterError.failed("The video can't be compressed.") }
        func set(_ key: CFString, _ value: Any) { VTSessionSetProperty(made, key: key, value: value as CFTypeRef) }
        let speed = 1 / recording.frameSeconds
        set(kVTCompressionPropertyKey_ProfileLevel, profile)
        // The same settings the Mac records with, which makes both kinds of frames fit together without a seam.
        set(kVTCompressionPropertyKey_AllowFrameReordering, recording.reorders)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, Int(speed.rounded()))
        // Twice what the recording had, as compressing again would lose a little otherwise.
        set(kVTCompressionPropertyKey_AverageBitRate, Int(min(max(recording.bitRate * 2, recording.size.width * recording.size.height * speed * 0.2), 230_000_000)))
        // And however much is moving, never soft: the copied frames right behind it are sharp, and the difference would show.
        set(kVTCompressionPropertyKey_MaxAllowedFrameQP, 20)
        for (key, name) in [(kVTCompressionPropertyKey_ColorPrimaries, AVVideoColorPrimariesKey), (kVTCompressionPropertyKey_TransferFunction, AVVideoTransferFunctionKey),
                            (kVTCompressionPropertyKey_YCbCrMatrix, AVVideoYCbCrMatrixKey)] {
            if let value = recording.colors?[name] { set(key, value) }
        }
        return made
    }

    private var profile: CFString {
        if Splicer.codec(recording) == kCMVideoCodecType_HEVC { return recording.deep ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel }
        // The second byte of a stream's own description says how it was compressed.
        let kind = Splicer.setup(recording.format).map { $0.count > 1 ? $0[$0.startIndex + 1] : 0 } ?? 0
        return kind == 77 ? kVTProfileLevel_H264_Main_AutoLevel : kind == 66 ? kVTProfileLevel_H264_Baseline_AutoLevel : kVTProfileLevel_H264_High_AutoLevel
    }

    /// What a player needs to know before it can read any frame of a stream.
    private static func setup(_ format: CMFormatDescription) -> Data? {
        let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        return (atoms?["avcC"] ?? atoms?["hvcC"]) as? Data
    }

    /// If the frame can be read with the recording's own setup, it goes under that, and the new video needs only one.
    private func fitting(_ sample: CMSampleBuffer) throws -> CMSampleBuffer {
        guard let format = sample.formatDescription, let data = sample.dataBuffer, Splicer.setup(format) == Splicer.setup(recording.format) else { return sample }
        var timing = CMSampleTimingInfo(duration: sample.duration, presentationTimeStamp: sample.presentationTimeStamp, decodeTimeStamp: sample.decodeTimeStamp)
        var size = CMBlockBufferGetDataLength(data), made: CMSampleBuffer?
        CMSampleBufferCreateReady(allocator: nil, dataBuffer: data, formatDescription: recording.format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                  sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &made)
        guard let made else { throw CutterError.failed("Out of memory.") }
        CMPropagateAttachments(sample, destination: made)
        if let old = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]])?.first,
           let new = CMSampleBufferGetSampleAttachmentsArray(made, createIfNecessary: true) {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(new, 0), to: CFMutableDictionary.self)
            for (key, value) in old { CFDictionarySetValue(first, Unmanaged.passUnretained(key).toOpaque(), Unmanaged.passUnretained(value as AnyObject).toOpaque()) }
        }
        return made
    }

    /// Compresses a few stretches ahead while others are being copied.
    private final class Workers: @unchecked Sendable {
        private let jobs: [(() throws -> [CMSampleBuffer])?]
        private var results: [Int: Result<[CMSampleBuffer], Error>] = [:]
        private var started = 0, running = 0, wanted = 0
        private let state = NSCondition()

        init(_ jobs: [(() throws -> [CMSampleBuffer])?]) {
            self.jobs = jobs
            state.withLock { startMore() }
        }

        func result(_ n: Int) throws -> [CMSampleBuffer] {
            try state.withLock {
                wanted = n
                startMore()
                while results[n] == nil { state.wait() }
                return try results.removeValue(forKey: n)!.get()
            }
        }

        private func startMore() {
            // Never more than a few waiting: a stretch of large frames takes up a lot of memory.
            while started < jobs.count, running < 2, results.count < 6 || started <= wanted {
                let n = started
                started += 1
                guard let job = jobs[n] else { continue }
                running += 1
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = Result { try autoreleasepool(invoking: job) }
                    self.state.withLock {
                        self.results[n] = result
                        self.running -= 1
                        self.startMore()
                        self.state.broadcast()
                    }
                }
            }
        }
    }
}
