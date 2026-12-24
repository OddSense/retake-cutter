import AVFoundation

/// Writes the kept pieces as one video: every frame straight from the recording, on an even beat, with the sound of
/// the same stretches underneath. The frames are copied (see `Splicer`) if the recording allows it, and otherwise all
/// of them are compressed anew.
final class Joiner: @unchecked Sendable {
    private struct Part {
        let keep: Keep
        /// Where it starts in the new video, and how many frames it lasts.
        let start: Int, frames: Int
    }

    private let recording: Recording
    private let parts: [Part]
    private let total: Int

    init(_ recording: Recording, _ keeps: [Keep]) {
        self.recording = recording
        let frame = recording.frameSeconds
        let keeps = keeps.filter { $0.length / frame > 0.5 }
        // Each piece starts where the game's clock says, to the nearest frame, and the one before it lasts until then.
        // Rounding every place on its own keeps what's lost by it from adding up.
        var starts: [Int] = []
        for keep in keeps { starts.append(max(Int((keep.place / frame).rounded()), starts.last.map { $0 + 1 } ?? 0)) }
        if let last = keeps.last { starts.append(starts.last! + max(1, Int((last.length / frame).rounded()))) }
        parts = keeps.indices.map { Part(keep: keeps[$0], start: starts[$0], frames: starts[$0 + 1] - starts[$0]) }
        total = starts.last ?? 0
    }

    /// The sound follows the same clock, but it isn't tied to whole frames.
    private var sounds: [SoundStream.Stretch] {
        var at = parts.map { max(0, $0.keep.place + ($0.keep.soundFrom - $0.keep.from) * $0.keep.speed) }
        at.append(length)
        for n in at.indices.dropFirst() { at[n] = max(at[n], at[n - 1]) }
        return parts.indices.map {
            SoundStream.Stretch(from: parts[$0].keep.soundFrom, length: at[$0 + 1] - at[$0], at: at[$0], speed: parts[$0].keep.speed, cut: parts[$0].keep.seam != nil)
        }
    }

    var length: Double { Double(total) * recording.frameSeconds }
    /// Where every piece starts in the new video, in seconds.
    var starts: [(Keep, Double)] { parts.map { ($0.keep, Double($0.start) * recording.frameSeconds) } }

    func write(to url: URL, progress: @escaping (Double) -> Void) async throws {
        guard total > 0 else { throw CutterError.failed("There's nothing left to keep.") }
        if let splicer = Splicer(recording, parts.map { ($0.keep, $0.start, $0.frames) }, total: total) {
            do { return try await write(to: url, splicer, progress: progress) } catch {
                try? FileManager.default.removeItem(at: url)
            }
        }
        try await write(to: url, nil, progress: progress)
    }

    private func write(to url: URL, _ splicer: Splicer?, progress: @escaping (Double) -> Void) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension.lowercased() == "mov" ? .mov : .mp4)
        let video = splicer?.makeInput() ?? makeVideoInput()
        let adaptor = splicer == nil ? AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil) : nil
        guard writer.canAdd(video) else { throw CutterError.failed("This kind of video can't be written.") }
        writer.add(video)
        var sounds: [(AVAssetWriterInput, SoundStream)] = []
        for track in recording.audio {
            guard let format = try await track.load(.formatDescriptions).first, let stream = SoundStream(recording, track, format) else { continue }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: stream.settings)
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { continue }
            writer.add(input)
            sounds.append((input, stream))
        }
        guard writer.startWriting() else { throw CutterError.failed(writer.error?.localizedDescription ?? "") }
        writer.startSession(atSourceTime: .zero)

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                let picture = PictureStream(recording, parts.map { ($0.keep, $0.start, $0.frames) })
                let frame = recording.frame, total = total
                let adaptor = Box(adaptor)
                group.addTask {
                    var n = 0
                    if let splicer {
                        return try await Joiner.feed(video, "video") {
                            guard let sample = try splicer.sample() else { return false }
                            guard video.append(sample) else { throw CutterError.failed(writer.error?.localizedDescription ?? "") }
                            n += 1
                            if n % 30 == 0 { progress(splicer.progress) }
                            return true
                        }
                    }
                    try await Joiner.feed(video, "video") {
                        guard let image = try picture.next() else { return false }
                        guard adaptor.value!.append(image, withPresentationTime: CMTime(value: frame.value * CMTimeValue(n), timescale: frame.timescale)) else {
                            throw CutterError.failed(writer.error?.localizedDescription ?? "")
                        }
                        n += 1
                        if n % 30 == 0 { progress(Double(n) / Double(total)) }
                        return true
                    }
                }
                for (input, stream) in sounds {
                    stream.plan(self.sounds)
                    group.addTask {
                        try await Joiner.feed(input, "sound") {
                            guard let sample = try stream.next() else { return false }
                            guard input.append(sample) else { throw CutterError.failed(writer.error?.localizedDescription ?? "") }
                            return true
                        }
                    }
                }
                try await group.waitForAll()
            }
        } catch {
            writer.cancelWriting()
            throw error
        }
        writer.endSession(atSourceTime: CMTime(value: recording.frame.value * CMTimeValue(total), timescale: recording.frame.timescale))
        await writer.finishWriting()
        guard writer.status == .completed else { throw CutterError.failed(writer.error?.localizedDescription ?? "") }
        progress(1)
    }

    private static func feed(_ input: AVAssetWriterInput, _ name: String, _ more: @escaping () throws -> Bool) async throws {
        let input = Box(input), more = Box(more)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let finished = Box(false)
            input.value.requestMediaDataWhenReady(on: DispatchQueue(label: name, qos: .userInitiated)) {
                while !finished.value && input.value.isReadyForMoreMediaData {
                    do {
                        if try autoreleasepool(invoking: more.value) { continue }
                        finished.value = true
                        input.value.markAsFinished()
                        done.resume()
                    } catch {
                        finished.value = true
                        input.value.markAsFinished()
                        done.resume(throwing: error)
                    }
                }
            }
        }
    }

    private func makeVideoInput() -> AVAssetWriterInput {
        let speed = 1 / recording.frameSeconds
        // It gets compressed a second time, so give it more room than the recording had.
        let pixels = recording.size.width * recording.size.height
        let bits = min(max(recording.bitRate * 1.5, pixels * speed * 0.13), 400_000_000)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: Int(bits),
            AVVideoExpectedSourceFrameRateKey: Int(speed.rounded()),
            AVVideoMaxKeyFrameIntervalDurationKey: 2,
            AVVideoProfileLevelKey: recording.deep ? "HEVC_Main10_AutoLevel" : "HEVC_Main_AutoLevel"
        ]
        compression[AVVideoAllowFrameReorderingKey] = true
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(recording.size.width),
            AVVideoHeightKey: Int(recording.size.height),
            AVVideoCompressionPropertiesKey: compression
        ]
        if let colors = recording.colors { settings[AVVideoColorPropertiesKey] = colors }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        input.transform = recording.transform
        input.mediaTimeScale = recording.frame.timescale
        return input
    }
}

final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

extension Recording {
    /// Whether frames are stored in another order than they're shown in.
    var reorders: Bool { video.requiresFrameReordering }

    private func detail(_ key: CFString) -> Any? { CMFormatDescriptionGetExtension(format, extensionKey: key) }

    /// More than 8 bits per color.
    var deep: Bool { (detail(kCMFormatDescriptionExtension_BitsPerComponent) as? Int ?? 8) > 8 || (detail(kCMFormatDescriptionExtension_Depth) as? Int ?? 24) > 32 }

    /// The recording's own kind of pixels, so nothing gets converted on the way.
    var pixelFormat: OSType {
        let full = detail(kCMFormatDescriptionExtension_FullRangeVideo) as? Bool ?? false
        if deep { return full ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange }
        return full ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    var colors: [String: Any]? {
        guard let primaries = detail(kCMFormatDescriptionExtension_ColorPrimaries), let transfer = detail(kCMFormatDescriptionExtension_TransferFunction),
              let matrix = detail(kCMFormatDescriptionExtension_YCbCrMatrix) else { return nil }
        return [AVVideoColorPrimariesKey: primaries, AVVideoTransferFunctionKey: transfer, AVVideoYCbCrMatrixKey: matrix]
    }
}

/// Hands out the frames of the new video one by one.
private final class PictureStream: @unchecked Sendable {
    private let recording: Recording
    private let parts: [(keep: Keep, start: Int, frames: Int)]
    private var part = -1, n = 0
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var current: CVPixelBuffer?
    private var upcoming: (time: Double, image: CVPixelBuffer)?

    init(_ recording: Recording, _ parts: [(Keep, Int, Int)]) {
        self.recording = recording
        self.parts = parts.map { (keep: $0.0, start: $0.1, frames: $0.2) }
    }

    func next() throws -> CVPixelBuffer? {
        while part < 0 || n >= parts[part].frames {
            part += 1
            n = 0
            guard part < parts.count else {
                reader?.cancelReading()
                return nil
            }
            try open(parts[part].keep)
        }
        // Half a frame of room, so a recorder that's a little early or late never makes one repeat or go missing. The last
        // one may have to stay up for longer, but what comes after it in the recording never shows.
        let keep = parts[part].keep, frame = recording.frameSeconds
        let moment = keep.speed == 1 ? keep.from + Double(n) * frame : keep.moment(Double(parts[part].start + n) * frame)
        let time = min(moment + frame / 2, keep.to - frame * 0.48)
        while let next = upcoming, next.time <= time || current == nil {
            current = next.image
            upcoming = try read()
        }
        n += 1
        guard let current else { throw CutterError.failed("The recording has a gap.") }
        return current
    }

    private func open(_ keep: Keep) throws {
        reader?.cancelReading()
        let from = max(0, min(keep.from, keep.firstFrame) - recording.frameSeconds / 4)
        let reader = try AVAssetReader(asset: recording.asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 90000),
                                       end: CMTime(seconds: keep.to + recording.frameSeconds, preferredTimescale: 90000))
        let output = AVAssetReaderTrackOutput(track: recording.video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: recording.pixelFormat,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw CutterError.unreadable }
        self.reader = reader
        self.output = output
        current = nil
        upcoming = try read()
    }

    private func read() throws -> (time: Double, image: CVPixelBuffer)? {
        while let sample = output?.copyNextSampleBuffer() {
            // Reading starts with whatever was up just before, and at a cut that belongs to the thrown away take.
            guard sample.presentationTimeStamp.seconds > parts[part].keep.firstFrame - recording.frameSeconds / 8 else { continue }
            if let image = sample.imageBuffer { return (sample.presentationTimeStamp.seconds, image) }
        }
        if reader?.status == .failed { throw CutterError.failed("Part of the recording can't be read.") }
        return nil
    }
}
