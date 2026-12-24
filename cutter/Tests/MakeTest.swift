import CoreImage
import AVFoundation

/// Makes a recording with a known right answer. Real footage plays the part of the game: "playing" shows its next
/// frames, a save remembers the spot, a rewind goes back to it. The expected result is what the game's own timeline
/// holds at the end, and `Verify` compares the cutter's video with it frame by frame.
///
/// MakeTest source from seconds seed folder [options: tap hold vfr cam big low30 still nodate quick menu dark stall noted]
let arguments = CommandLine.arguments
let source = AVURLAsset(url: URL(fileURLWithPath: arguments[1]))
let from = Double(arguments[2])!, seconds = Double(arguments[3])!
var dice = Dice(state: UInt64(arguments[4])!)
let folder = URL(fileURLWithPath: arguments[5])
let options = Set(arguments.dropFirst(6))

struct Dice { var state: UInt64
    mutating func next() -> UInt64 { state &+= 0x9E3779B97F4A7C15; var z = state; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
    mutating func pick(_ r: ClosedRange<Int>) -> Int { r.lowerBound + Int(next() % UInt64(r.count)) }
    mutating func pick(_ r: ClosedRange<Double>) -> Double { r.lowerBound + Double(next() % 1_000_000) / 1e6 * (r.upperBound - r.lowerBound) }
}

let fps = options.contains("low30") ? 30 : 60
let every = 60 / fps
let last = Int(seconds * 60) - 4

// The script: which source frame is on screen in each frame of the recording, and whether sound plays under it.
/// `gone` is a frame the recorder missed because it couldn't keep up.
enum Bit { case play(Int), quiet(Int), menu(Int, Int), gone(Int) }
var recording: [Bit] = []
var history: [(game: Int, at: Int)] = []
var game = 0
var moments: [(what: String, id: Int, at: Double, shown: Double, pressed: Double)] = []
var resumed: [Int: Double] = [:]
var saves: [(id: Int, game: Int, history: [(game: Int, at: Int)], at: Int)] = []
let frame = 1.0 / Double(fps)

func show(_ bit: Bit) { recording.append(bit) }
func play(_ count: Int, step: Int) {
    let menuAt = options.contains("menu") && dice.pick(0...4) < 3 ? dice.pick(5...max(5, count - 1)) : -1
    for n in 0..<count where game + step * every < last {
        if n == menuAt { menu(step) }
        game += step * every; history.append((game, recording.count)); show(.play(game))
    }
}

/// The saves menu. It comes up over the game's next frame, which is also what's there once it closes.
var menus: [(open: Bool, at: Double)] = []
var menuLook = 0
func now() -> Double { (Double(recording.count) - dice.pick(0.05...0.95)) * frame }
func menu(_ step: Int, closes: Bool = true, notedOpen: Bool = true) {
    let behind = min(last, game + step * every)
    if notedOpen {
        menus.append((true, now()))
        // The first time it has to load, and the old picture stays up.
        if dice.pick(0...2) == 0 { for _ in 0..<dice.pick(1...9) { show(.quiet(game)) } }
    }
    func up(_ count: Int) {
        for _ in 0..<count {
            // Now and then the mouse moves, or the list gets scrolled.
            if dice.pick(0...5) == 0 { menuLook += dice.pick(1...3) }
            if dice.pick(0...40) == 0 { menuLook += 1000 }
            show(.menu(behind, menuLook))
        }
    }
    up(dice.pick(0...3) == 0 ? dice.pick(3...12) : some(0.2, 2.5))
    guard closes else { return }
    menus.append((false, now()))
    if dice.pick(0...3) == 0 { up(dice.pick(1...5)) }
}
func save() {
    // The save falls somewhere within the time the current frame is up.
    let id = saves.count + 1
    moments.append(("save", id, (Double(recording.count) - dice.pick(0.05...0.95)) * frame, 0, 0))
    saves.append((id, game, history, recording.count))
    // The game's clock stands still for a noted pause, so those frames don't belong to the run.
    if options.contains("noted") {
        for _ in 0..<dice.pick(1...8) { show(.quiet(game)) }
        resumed[id] = (Double(recording.count) - dice.pick(0.05...0.95)) * frame
        return
    }
    let hitch = options.contains("quick") ? 0 : dice.pick(1...2)
    for _ in 0..<hitch { history.append((game, recording.count)); show(.quiet(game)) }
}
func rewind(_ save: (id: Int, game: Int, history: [(game: Int, at: Int)], at: Int)) {
    // Picked in the menu, which stays up until the saved picture does.
    var old = Bit.quiet(game)
    if options.contains("menu") && dice.pick(0...2) == 0 { menu(1); old = recording.last! }
    let pressed = (Double(recording.count) - dice.pick(0.05...0.95)) * frame
    let stall = options.contains("stall") && dice.pick(0...2) > 0
    for n in 0..<dice.pick(3...30) { show(stall && n > 0 ? .gone(game) : old) }
    let shown = (Double(recording.count) - dice.pick(0.05...0.95)) * frame
    let held = options.contains("tap") ? 0 : options.contains("hold") ? dice.pick(15...70) : dice.pick(0...2) == 0 ? 0 : dice.pick(10...60)
    game = save.game
    history = save.history
    for _ in 0..<held { show(.quiet(game)) }
    moments.append(("rewind", save.id, held == 0 ? shown : (Double(recording.count) - dice.pick(0.05...0.95)) * frame, shown, pressed))
    // The game goes on, and the recorder catches up a bit later.
    if stall && held == 0 { for _ in 0..<dice.pick(1...20) { game += every; show(.gone(game)) } }
}

func some(_ least: Double, _ most: Double) -> Int { Int(dice.pick(least...most) * Double(fps)) }
// The recording starts while the menu is still open.
if options.contains("menu") && dice.pick(0...4) == 0 { menus.append((true, -dice.pick(0.5...9))); menu(1, notedOpen: false) }
play(some(1, 4), step: 1)
let rounds = dice.pick(3...6)
for round in 0..<rounds where round == 0 || game < last - 9 * 60 {
    save()
    // A save nobody goes back to, now and then.
    if dice.pick(0...3) == 0 { play(some(0.5, 2), step: 1); save() }
    for _ in 0..<dice.pick(1...2) {
        play(some(0.3, 3), step: dice.pick(1...3))
        // Mostly the newest save, sometimes one further back.
        rewind(dice.pick(0...4) == 0 ? saves[dice.pick(0...saves.count - 1)] : saves.last!)
        if options.contains("still") { let id = saves.last!; _ = id; for _ in 0..<some(0.5, 1.5) { history.append((game, recording.count)); show(.quiet(game)) } }
    }
    play(some(0.8, 3), step: 1)
    _ = round
}
// And ends with it open again.
if options.contains("menu") && dice.pick(0...3) == 0 { menu(1, closes: false); if dice.pick(0...1) == 0 { menus.append((false, Double(recording.count) * frame + dice.pick(0.5...9))) } }

// Written down like the mod does it. The recording started at `began`, and the file is off by a bit.
let began = 1_766_000_000.0 + dice.pick(0.0...900000.0)
let latency = dice.pick(0.005...0.045)
var notes = ""
func micros(_ t: Double) -> Int64 { Int64(((began + t - latency) * 1e6).rounded()) }
let boot = dice.pick(1000.0...90000.0)
func nanos(_ t: Double) -> Int64 { Int64(((t - latency + boot) * 1e9).rounded()) }
// Something from before this recording, that has to be left alone.
notes += "{\"what\":\"save\",\"save\":\"old\",\"number\":90,\"wall\":\(micros(-50)),\"nanos\":\(nanos(-50))}\n"
notes += "{\"what\":\"rewind\",\"save\":\"old\",\"number\":90,\"wall\":\(micros(-40)),\"nanos\":\(nanos(-40)),\"pressed\":\(nanos(-40.2)),\"shown\":\(nanos(-40))}\n"
for m in moments {
    notes += "{\"what\":\"\(m.what)\",\"save\":\"\(arguments[4])s\(m.id)\",\"number\":\(m.id),\"wall\":\(micros(m.at)),\"nanos\":\(nanos(m.at))"
    notes += m.what == "rewind" ? ",\"pressed\":\(nanos(m.pressed)),\"shown\":\(nanos(m.shown))}\n" : (resumed[m.id].map { ",\"resumed\":\(nanos($0))" } ?? "") + "}\n"
}
for m in menus { notes += "{\"what\":\"menu\",\"open\":\(m.open),\"wall\":\(micros(m.at)),\"nanos\":\(nanos(m.at))}\n" }
notes += "{\"what\":\"rewind\",\"save\":\"old\",\"number\":90,\"wall\":\(micros(4000)),\"nanos\":\(nanos(4000)),\"pressed\":\(nanos(3999.8)),\"shown\":\(nanos(4000))}\n"
try? FileManager.default.removeItem(at: folder)
try! FileManager.default.createDirectory(at: folder.appendingPathComponent("notes"), withIntermediateDirectories: true)
try! notes.write(to: folder.appendingPathComponent("notes/a.jsonl"), atomically: true, encoding: .utf8)
try! JSONSerialization.data(withJSONObject: ["expected": history.map(\.game), "at": history.map(\.at), "from": from, "seconds": seconds, "fps": fps] as [String: Any])
    .write(to: folder.appendingPathComponent("expected.json"))

// Now film it.
let big = options.contains("big")
let (w, h) = big ? (2940, 1656) : (1920, 1080)
let url = folder.appendingPathComponent("recording.mov")
let writer = try! AVAssetWriter(outputURL: url, fileType: .mov)
let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
    AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
    AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: big ? 24_000_000 : 12_000_000, AVVideoExpectedSourceFrameRateKey: fps]])
video.mediaTimeScale = 6000
let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256000])
writer.add(video); writer.add(audio)
if !options.contains("nodate") {
    let date = AVMutableMetadataItem()
    date.identifier = .quickTimeMetadataCreationDate
    let f = ISO8601DateFormatter()
    date.value = f.string(from: Date(timeIntervalSince1970: began + dice.pick(-0.9...0.9))) as NSString
    writer.metadata = [date]
}

let done = DispatchSemaphore(value: 0)
Task {
    let track = try! await source.loadTracks(withMediaType: .video)[0], sound = try! await source.loadTracks(withMediaType: .audio)[0]
    // All the sound of the stretch, at 48 kHz.
    let samples = readSound(source, sound, from, seconds)
    writer.startWriting(); writer.startSession(atSourceTime: .zero)

    let audioQueue = DispatchQueue(label: "a"), finished = DispatchGroup()
    finished.enter()
    let perFrame = 48000 / fps
    var a = 0
    audio.requestMediaDataWhenReady(on: audioQueue) {
        while audio.isReadyForMoreMediaData {
            guard a < recording.count else { audio.markAsFinished(); finished.leave(); return }
            var piece = [Float](repeating: 0, count: perFrame * 2)
            var heard: Int?
            if case .play(let g) = recording[a] { heard = g }
            if case .gone(let g) = recording[a] { heard = g }
            if let g = heard {
                let start = g * 800 * 2
                for i in 0..<perFrame * 2 where start + i < samples.count { piece[i] = samples[start + i] }
            }
            audio.append(wrap(piece, at: a * perFrame)); a += 1
        }
    }

    let context = CIContext()
    var reader: AVAssetReader?, output: AVAssetReaderTrackOutput?, at = -1, image: CVPixelBuffer?
    var shown = (-1, -1)
    // What the menu looks like: everything behind it darker, and a grid of pictures on top.
    let cards = (0..<8).map { n in CIImage(color: CIColor(red: dice.pick(0.05...0.7), green: dice.pick(0.05...0.7), blue: dice.pick(0.05...0.7))).cropped(to: CGRect(x: 0, y: 0, width: 330, height: 186)) }
    let cursor = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 14, height: 20))
    for (n, bit) in recording.enumerated() {
        let g: Int
        var look = -1
        switch bit {
        case .play(let x), .quiet(let x): g = x
        case .menu(let x, let l): (g, look) = (x, l)
        case .gone: continue
        }
        if g != at {
            if g < at || g > at + 30 || reader == nil {
                reader?.cancelReading()
                reader = try! AVAssetReader(asset: source)
                reader!.timeRange = CMTimeRange(start: CMTime(seconds: from + (Double(g) - 1.25) / 60, preferredTimescale: 15360), end: .positiveInfinity)
                output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
                reader!.add(output!); reader!.startReading()
            }
            while at != g, let s = output!.copyNextSampleBuffer() {
                guard let i = s.imageBuffer else { continue }
                // Reading may start partway into a frame, and that one's time is cut short.
                let found = Int(((s.presentationTimeStamp.seconds - from) * 60).rounded())
                if found < g { continue }
                image = i; at = found
                if at > g { print("missing \(g) got \(at)"); at = g }
            }
        }
        // Screen recorders only add a frame when something changed, and never quite on the beat.
        if options.contains("vfr") && (g, look) == shown { continue }
        shown = (g, look)
        var pixels = image!
        if big || look >= 0 || options.contains("cam") || options.contains("dark") {
            var new: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &new)
            var picture = CIImage(cvPixelBuffer: pixels)
            if big { picture = picture.transformed(by: CGAffineTransform(scaleX: Double(w) / 1920, y: Double(h) / 1080)) }
            func dim(_ by: Double) { picture = picture.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: by, y: 0, z: 0), "inputGVector": CIVector(x: 0, y: by, z: 0), "inputBVector": CIVector(x: 0, y: 0, z: by)]) }
            // Deep in a cave.
            if options.contains("dark") { dim(0.12) }
            if look >= 0 {
                dim(0.5)
                for (n, card) in cards.enumerated() {
                    let y = 620 - Double(n / 4) * 240 + Double(look / 1000 % 3) * 60
                    picture = card.transformed(by: CGAffineTransform(translationX: 150 + Double(n % 4) * 420, y: y)).composited(over: picture)
                }
                picture = cursor.transformed(by: CGAffineTransform(translationX: 300 + Double(look * 7 % 1200), y: 300 + Double(look * 5 % 500))).composited(over: picture)
            }
            if options.contains("cam") {
                // A face camera keeps going through every rewind.
                let hue = CIImage(color: CIColor(red: 0.5 + 0.4 * sin(Double(n) / 9), green: 0.5, blue: 0.4)).cropped(to: CGRect(x: 1500 + 40 * sin(Double(n) / 15), y: 40, width: 300, height: 260))
                picture = hue.composited(over: picture)
            }
            context.render(picture, to: new!, bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: CGColorSpace(name: CGColorSpace.itur_709))
            pixels = new!
        }
        while !video.isReadyForMoreMediaData { usleep(500) }
        let jitter = options.contains("vfr") && n > 0 ? dice.pick(-10...10) : 0
        adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(n * 6000 / fps + jitter), timescale: 6000))
    }
    video.markAsFinished()
    finished.wait()
    writer.endSession(atSourceTime: CMTime(value: CMTimeValue(recording.count * 6000 / fps), timescale: 6000))
    await writer.finishWriting()
    if writer.status != .completed { print("failed", writer.error as Any) }
    if options.contains("nodate") { try! FileManager.default.setAttributes([.creationDate: Date(), .modificationDate: Date()], ofItemAtPath: url.path) }
    else { try! FileManager.default.setAttributes([.creationDate: Date(), .modificationDate: Date()], ofItemAtPath: url.path) }
    done.signal()
}
done.wait()
