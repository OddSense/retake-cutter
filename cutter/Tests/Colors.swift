import AVFoundation

/// Colors make in.mov out.mov deep|full|p3   writes the same recording in another kind of pixels.
/// Colors compare recording.mov out.mov result.json   how far each color channel moved, on average and at worst.
@main struct Colors {
    static func main() async throws {
        let a = CommandLine.arguments
        if a[1] == "make" { try await make(a[2], a[3], a[4]) } else { try await compare(a[2], a[3], a[4]) }
    }

    static func make(_ from: String, _ to: String, _ kind: String) async throws {
        let r = try await Recording.open(URL(fileURLWithPath: from))
        let pixels = kind == "deep" ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kind == "full" ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let reader = try AVAssetReader(asset: r.asset), video = AVAssetReaderTrackOutput(track: r.video, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: pixels])
        let sound = AVAssetReaderTrackOutput(track: r.audio[0], outputSettings: nil)
        reader.add(video); reader.add(sound); reader.startReading()
        try? FileManager.default.removeItem(atPath: to)
        let writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: to), fileType: .mov)
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: kind == "full" ? AVVideoColorPrimaries_ITU_R_709_2 : AVVideoColorPrimaries_P3_D65, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 30_000_000, AVVideoProfileLevelKey: kind == "deep" ? "HEVC_Main10_AutoLevel" : "HEVC_Main_AutoLevel"]])
        let s = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: try await r.audio[0].load(.formatDescriptions)[0])
        writer.add(v); writer.add(s); writer.metadata = try await r.asset.load(.metadata)
        writer.startWriting(); writer.startSession(atSourceTime: .zero)
        await withTaskGroup(of: Void.self) { g in
            for (input, output) in [(v, video), (s, sound)] {
                g.addTask { while true { while !input.isReadyForMoreMediaData { usleep(500) }; guard let b = output.copyNextSampleBuffer() else { break }
                    if input === v { // The new label has to stick, not the old one.
                        CVBufferRemoveAllAttachments(b.imageBuffer!) }
                    input.append(b) }; input.markAsFinished() }
            }
        }
        await writer.finishWriting()
        print("made", kind, writer.status == .completed ? "ok" : "\(writer.error!)")
    }

    static func compare(_ from: String, _ to: String, _ report: String) async throws {
        let x = try await Recording.open(URL(fileURLWithPath: from)), y = try await Recording.open(URL(fileURLWithPath: to))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: report))) as! [String: Any]
        let first = (json["keeps"] as! [[String: Double]])[0]["to"]!
        func name(_ r: Recording) -> String { let c = r.colors; return "\(r.deep ? "10" : "8")-bit \(r.pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ? "full" : "video") \(c?[AVVideoColorPrimariesKey] ?? "?") \(c?[AVVideoTransferFunctionKey] ?? "?")" }
        func read(_ r: Recording) throws -> [[[Double]]] {
            let reader = try AVAssetReader(asset: r.asset); reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: min(first, 1.5), preferredTimescale: 600))
            let o = AVAssetReaderTrackOutput(track: r.video, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: r.deep ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : r.pixelFormat])
            reader.add(o); reader.startReading(); var all: [[[Double]]] = []
            while let s = o.copyNextSampleBuffer(), let i = s.imageBuffer {
                CVPixelBufferLockBaseAddress(i, .readOnly); defer { CVPixelBufferUnlockBaseAddress(i, .readOnly) }
                all.append((0..<2).map { p in
                    let w = CVPixelBufferGetWidthOfPlane(i, p) * (p + 1), h = CVPixelBufferGetHeightOfPlane(i, p), row = CVPixelBufferGetBytesPerRowOfPlane(i, p), b = CVPixelBufferGetBaseAddressOfPlane(i, p)!
                    var v: [Double] = []; for yy in stride(from: 1, to: h, by: 7) { for xx in stride(from: p == 1 ? (yy % 2) : 0, to: w, by: 6) { v.append(r.deep ? Double((b + yy * row).assumingMemoryBound(to: UInt16.self)[xx] >> 6) / 4 : Double((b + yy * row).assumingMemoryBound(to: UInt8.self)[xx])) } }
                    return v }) }
            return all
        }
        let p = try read(x), q = try read(y)
        var lines: [String] = []
        for plane in 0..<2 {
            var shift = 0.0, error = 0.0, n = 0.0
            for (f, g) in zip(p, q) { for (u, v) in zip(f[plane], g[plane]) { shift += v - u; error += (v - u) * (v - u); n += 1 } }
            lines.append("\(plane == 0 ? "brightness" : "color") moved \(String(format: "%+.3f", shift / n)), detail \(String(format: "%.1f", 10 * log10(255 * 255 / (error / n)))) dB")
        }
        print(name(x) == name(y) ? "same format (\(name(x)))" : "FORMAT CHANGED \(name(x)) -> \(name(y))", "|", lines.joined(separator: ", "))
    }
}
