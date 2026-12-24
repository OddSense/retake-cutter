import AVFoundation

enum CutterError: LocalizedError {
    case unreadable, noTakes, noRewinds, failed(String)

    var errorDescription: String? {
        switch self {
        case .unreadable: "Not a video this app can read"
        case .noTakes: "No saves or rewinds found. Retake 0.34.0 or newer has to be running while recording."
        case .noRewinds: "No rewinds or slow motion found in this recording"
        case .failed(let why): "Couldn't make the video. \(why)"
        }
    }
}

/// A frame shrunk to a small grid of brightness, which is all that's needed to tell how much two frames differ.
/// Every cell is the average of hundreds of pixels, so the noise from video compression mostly cancels out.
struct Look {
    let time: Double
    let cells: [UInt16]
    /// The first one read in a stretch, so the one listed before it wasn't really the frame before it.
    var first = false

    /// How far apart two frames are, on average, out of 255.
    func difference(_ other: Look) -> Double {
        var sum: UInt32 = 0
        cells.withUnsafeBufferPointer { a in
            other.cells.withUnsafeBufferPointer { b in
                for i in 0..<min(a.count, b.count) {
                    let x = Int32(a[i]), y = Int32(b[i])
                    sum &+= UInt32(abs(x - y))
                }
            }
        }
        return Double(sum) / Double(max(1, cells.count)) / Double(Look.scale)
    }

    /// How many cells the picture moved to the right and down until `next`.
    func shift(to next: Look) -> (Double, Double) {
        let (w, h) = Looker.fine
        guard cells.count == w * h, next.cells.count == w * h else { return (0, 0) }
        /// The average of every column and of every row, without the hand and the hotbar at the bottom.
        func sums(_ cells: [UInt16]) -> ([Double], [Double]) {
            var across = [Double](repeating: 0, count: w), down = [Double](repeating: 0, count: h * 7 / 10)
            for y in down.indices { for x in 0..<w { let c = Double(cells[y * w + x]); across[x] += c; down[y] += c } }
            return (across.map { $0 / Double(down.count * Look.scale) }, down.map { $0 / Double(w * Look.scale) })
        }
        func moved(_ one: [Double], _ two: [Double], _ reach: Int) -> Double {
            func off(_ by: Int) -> Double {
                let from = max(0, -by), to = min(one.count, one.count - by)
                var sum = 0.0
                for i in from..<to { sum += (one[i] - two[i + by]) * (one[i] - two[i + by]) }
                return sum / Double(to - from)
            }
            let all = (-reach...reach).map(off), best = all.indices.min { all[$0] < all[$1] }!
            guard best > 0, best < all.count - 1 else { return Double(best - reach) }
            // Between two cells, where a curve through the best one and its neighbors is lowest.
            let bend = all[best - 1] - 2 * all[best] + all[best + 1]
            return Double(best - reach) + (bend > 0 ? (all[best - 1] - all[best + 1]) / (2 * bend) : 0)
        }
        let (one, two) = (sums(cells), sums(next.cells))
        return (moved(one.0, two.0, 20), moved(one.1, two.1, 14))
    }

    static let scale = 128
}

/// What the app knows about a recording.
struct Recording {
    let asset: AVURLAsset
    let url: URL
    let video: AVAssetTrack
    let audio: [AVAssetTrack]
    let format: CMFormatDescription
    let size: CGSize
    let transform: CGAffineTransform
    let bitRate: Double
    /// Where the picture starts and ends, in seconds.
    let start: Double, end: Double
    /// How long one frame lasts.
    let frame: CMTime

    var frameSeconds: Double { frame.seconds }

    static func open(_ url: URL) async throws -> Recording {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let video = try? await asset.loadTracks(withMediaType: .video).first,
              let format = try await video.load(.formatDescriptions).first else { throw CutterError.unreadable }
        let range = try await video.load(.timeRange)
        var recording = Recording(asset: asset, url: url, video: video, audio: try await asset.loadTracks(withMediaType: .audio),
                                  format: format, size: try await video.load(.naturalSize), transform: try await video.load(.preferredTransform),
                                  bitRate: Double(try await video.load(.estimatedDataRate)), start: range.start.seconds, end: range.end.seconds,
                                  frame: CMTime(value: 1, timescale: 60))
        recording = recording.with(frame: try recording.measureFrame())
        return recording
    }

    /// When the frame came up that's on screen at a moment. That can be long before it, if nothing has moved since.
    func onScreen(_ time: Double) -> Double {
        video.makeSampleCursor(presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 90000))?.presentationTimeStamp.seconds ?? time
    }

    private func with(frame: CMTime) -> Recording {
        Recording(asset: asset, url: url, video: video, audio: audio, format: format, size: size, transform: transform,
                  bitRate: bitRate, start: start, end: end, frame: frame)
    }

    /// Screen recorders skip frames while nothing moves, so the average speed says little. But every gap between two frames
    /// is a whole number of frames long.
    private func measureFrame() throws -> CMTime {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var times: [Double] = []
        while times.count < 3000, let sample = output.copyNextSampleBuffer() {
            if sample.numSamples > 0 { times.append(sample.presentationTimeStamp.seconds) }
        }
        reader.cancelReading()
        times.sort()
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }.filter { $0 > 0.002 }
        guard !gaps.isEmpty else { throw CutterError.unreadable }
        let sorted = gaps.sorted()
        let speeds = [(24000, 1001), (24, 1), (25, 1), (30000, 1001), (30, 1), (48, 1), (50, 1), (60000, 1001), (60, 1), (72, 1), (75, 1), (90, 1), (100, 1), (120000, 1001), (120, 1), (144, 1), (240, 1)]
        func off(_ speed: (Int, Int), _ gap: Double) -> Double { abs(Double(speed.1) / Double(speed.0) / gap - 1) }
        // Starts out with the shortest gaps, and takes in longer and longer ones: a single gap can't tell 60 from 59.94, but
        // many frames in a row can. Gaps of many seconds stay out, as nobody knows how many frames would have gone in there.
        var frame = sorted[gaps.count * 15 / 100]
        for reach in [1.5, 2.5, 5, 20, 200] {
            let sure = sorted.prefix { $0 < frame * reach }
            frame = sure.reduce(0, +) / sure.reduce(0) { $0 + max(1, ($1 / frame).rounded()) }
        }
        let close = sorted.prefix { $0 < frame * 5 }.map { $0 / frame }
        let misfit = (close.reduce(0) { $0 + ($1 - $1.rounded()) * ($1 - $1.rounded()) } / Double(close.count)).squareRoot()
        // Some recorders keep no beat at all. Then the most common gap comes closest.
        if misfit > 0.24 { frame = sorted[gaps.count / 2] }
        // Whole speeds win a near tie: a recorder that says 60 rarely means 59.94.
        let whole = speeds.filter { $0.1 == 1 }.min { off($0, frame) < off($1, frame) }!
        let best = speeds.first { $0.1 != 1 && off($0, frame) < 0.0004 } ?? whole
        return CMTime(value: CMTimeValue(best.1), timescale: CMTimeScale(best.0))
    }
}

/// Stretches of a recording that are read before they're needed, several side by side.
final class Ahead: @unchecked Sendable {
    private var results: [String: Result<[Look], Error>] = [:]
    private var waiting: Set<String> = []
    private let state = NSCondition()
    private let queue = OperationQueue()

    init() { queue.maxConcurrentOperationCount = 4 }

    private static func name(_ from: Double, _ to: Double) -> String { "\(from) \(to)" }

    func start(_ stretches: [(Double, Double)], _ read: @escaping (Double, Double) throws -> [Look]) {
        for (from, to) in stretches {
            let name = Ahead.name(from, to)
            guard state.withLock({ results[name] == nil && waiting.insert(name).inserted }) else { continue }
            queue.addOperation {
                let result = Result { try read(from, to) }
                self.state.withLock {
                    self.results[name] = result
                    self.state.broadcast()
                }
            }
        }
    }

    /// Nil if nobody asked for this stretch ahead of time.
    func take(_ from: Double, _ to: Double) throws -> [Look]? {
        let name = Ahead.name(from, to)
        return try state.withLock {
            guard waiting.contains(name) else { return nil }
            while results[name] == nil { state.wait() }
            waiting.remove(name)
            return try results.removeValue(forKey: name)!.get()
        }
    }
}

/// Reads frames of a recording as `Look`s.
struct Looker {
    static let fine = (160, 100), coarse = (40, 25)

    let recording: Recording
    var ahead: Ahead?

    /// Starts reading stretches that will be asked for next, a few at a time.
    func prepare(_ stretches: [(Double, Double)]) {
        let plain = Looker(recording: recording)
        ahead?.start(stretches) { try plain.looks(from: $0, to: $1) }
    }

    func looks(from: Double, to: Double, grid: (Int, Int) = Looker.fine, progress: ((Double) -> Void)? = nil) throws -> [Look] {
        if progress == nil, let read = try ahead?.take(from, to) { return read }
        let from = max(from, recording.start), to = min(to, recording.end)
        guard to > from else { return [] }
        let reader = try AVAssetReader(asset: recording.asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 90000), end: CMTime(seconds: to, preferredTimescale: 90000))
        let output = AVAssetReaderTrackOutput(track: recording.video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw CutterError.unreadable }
        var looks: [Look] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let image = sample.imageBuffer else { continue }
            autoreleasepool { looks.append(Look(time: sample.presentationTimeStamp.seconds, cells: Looker.shrink(image, grid))) }
            if looks.count % 200 == 0 { progress?((looks.last!.time - from) / (to - from)) }
        }
        if reader.status == .failed { throw CutterError.unreadable }
        looks.sort { $0.time < $1.time }
        if !looks.isEmpty { looks[0].first = true }
        return looks
    }

    static func shrink(_ image: CVPixelBuffer, _ grid: (Int, Int)) -> [UInt16] {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let w = CVPixelBufferGetWidthOfPlane(image, 0), h = CVPixelBufferGetHeightOfPlane(image, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0)?.assumingMemoryBound(to: UInt8.self) else { return [] }
        let (gw, gh) = (min(grid.0, w), min(grid.1, h))
        var cells = [UInt16](repeating: 0, count: gw * gh)
        var sums = [UInt32](repeating: 0, count: w)
        // On large recordings every other row says enough.
        let step = h / gh >= 12 ? 2 : 1
        sums.withUnsafeMutableBufferPointer { sums in
            for gy in 0..<gh {
                let y0 = gy * h / gh, y1 = (gy + 1) * h / gh
                for x in 0..<w { sums[x] = 0 }
                var rows = 0
                var y = y0
                while y < y1 {
                    let row = base + y * stride
                    for x in 0..<w { sums[x] &+= UInt32(row[x]) }
                    rows += 1
                    y += step
                }
                for gx in 0..<gw {
                    let x0 = gx * w / gw, x1 = (gx + 1) * w / gw
                    var sum = 0
                    for x in x0..<x1 { sum += Int(sums[x]) }
                    cells[gy * gw + gx] = UInt16(sum * Look.scale / (rows * (x1 - x0)))
                }
            }
        }
        return cells
    }
}
