import CoreImage
import AVFoundation

/// Makes a recording with a known right answer. Real footage plays the part of the game: "playing" shows its next
/// frames, a save remembers the spot, a rewind goes back to it. The expected result is what the game's own timeline
/// holds at the end, and `Verify` compares the cutter's video with it frame by frame.
///
/// The game has a clock too, that runs on between frames and stands still for menus and noted saves. With `clock` it's
/// written down like Retake 0.40.0 does it: exactly, and always a whole number of 1/30 seconds. Without, like before.
///
/// With `slow`, the game goes into slow motion now and then, and everything is noted like Retake 0.41.0 does it. With `turn`,
/// the camera looks around, and with `norewind` there's nothing but that to line the notes up by.
///
/// MakeTest source from seconds seed folder [options: tap hold vfr cam big low30 still nodate quick menu dark stall noted clock slow turn norewind fast]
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
let exact = options.contains("clock")
let last = Int(seconds * 60) - 4

// The script: which source frame is on screen in each frame of the recording, and whether sound plays under it.
/// `gone` is a frame the recorder missed because it couldn't keep up.
enum Bit { case play(Int, Double), quiet(Int), menu(Int, Int), gone(Int, Double) }
typealias Kept = (game: Int, at: Int, clock: Double, sound: Double)
var recording: [Bit] = []
var history: [Kept] = []
/// The source frame on screen, and the game's clock in frames. The clock is mostly somewhere between two frames.
var game = 0, clock = 0.0
/// The clock of frames the recorder missed.
var holes: [Double] = []
var moments: [(what: String, id: Int, at: Double, shown: Double, pressed: Double)] = []
var resumed: [Int: Double] = [:]
var saves: [(id: Int, game: Int, clock: Double, history: [Kept], at: Int)] = []
let frame = 1.0 / Double(fps)
/// How long before the next frame something happens, in frames. Retake 0.40.0 keeps that the same all the time.
let beat = dice.pick(0.05...0.95)
func early() -> Double { exact ? beat : dice.pick(0.05...0.95) }
/// Lets the clock run on to `to`, with the picture following in whole frames.
func run(to: Double, step: Int = 1) { game += (Int(to.rounded(.down)) - Int(clock.rounded(.down))) * step * every; clock = to }
/// Which source frame the sound is at, between two of them just like the clock.
func sound() -> Double { Double(game) + (clock - clock.rounded(.down)) * Double(every) }
/// The clock always stands still for whole steps of 1/30 seconds.
func steps(_ frames: Int) -> Int { exact && fps == 60 ? frames + frames % 2 : frames }

func show(_ bit: Bit) { recording.append(bit) }
func play(_ count: Int, step: Int) {
    let menuAt = options.contains("menu") && dice.pick(0...4) < 3 ? dice.pick(5...max(5, count - 1)) : -1
    for n in 0..<count where game + step * every < last {
        if n == menuAt { menu(step) }
        run(to: clock + 1, step: step); history.append((game, recording.count, clock, sound())); show(.play(game, sound()))
    }
}

/// The saves menu. It comes up over the game's next frame, which is also what's there once it closes.
var menus: [(open: Bool, at: Double, still: Double?)] = []
var menuLook = 0
func now() -> Double { (Double(recording.count) - early()) * frame }
func menu(_ step: Int, closes: Bool = true, notedOpen: Bool = true) {
    let behind = min(last, game + step * every), start = recording.count
    if notedOpen {
        menus.append((true, now(), nil))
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
    menus.append((false, now(), nil))
    if dice.pick(0...3) == 0 { up(dice.pick(1...5)) }
    up(steps(recording.count - start) - (recording.count - start))
    if exact { menus[menus.count - 1].still = Double(recording.count - start) * frame }
}
func save() {
    // The save falls somewhere within the time the current frame is up.
    let id = saves.count + 1, before = early(), was = (game, clock)
    moments.append(("save", id, (Double(recording.count) - before) * frame, 0, 0))
    run(to: clock + 1 - before)
    saves.append((id, game, clock, history, recording.count))
    // The game's clock stands still for a noted pause, so those frames don't belong to the run.
    if options.contains("noted") {
        for _ in 0..<steps(dice.pick(1...8)) { show(.quiet(game)) }
        let after = early()
        resumed[id] = (Double(recording.count) - after) * frame
        // The next frame is a whole one later than this.
        run(to: clock + after - 1)
        return
    }
    (game, clock) = was
    let hitch = options.contains("quick") ? 0 : dice.pick(1...2)
    for _ in 0..<hitch { clock += 1; history.append((game, recording.count, clock, sound())); show(.quiet(game)) }
}
func rewind(_ save: (id: Int, game: Int, clock: Double, history: [Kept], at: Int)) {
    // Picked in the menu, which stays up until the saved picture does.
    var old = Bit.quiet(game)
    if options.contains("menu") && dice.pick(0...2) == 0 { menu(1); old = recording.last! }
    let pressed = (Double(recording.count) - early()) * frame
    let stall = options.contains("stall") && dice.pick(0...2) > 0
    let up = dice.pick(3...30)
    var held = options.contains("tap") ? 0 : options.contains("hold") ? dice.pick(15...70) : dice.pick(0...2) == 0 ? 0 : dice.pick(10...60)
    let total = recording.count + up + held - save.at, more = steps(total) - total
    if held > 0 { held += more }
    for n in 0..<up + (held > 0 ? 0 : more) { show(stall && n > 0 ? .gone(game, Double(game)) : old) }
    let first = early(), after = held == 0 ? first : early()
    let shown = (Double(recording.count) - first) * frame
    (game, clock) = (save.game, save.clock)
    history = save.history
    for _ in 0..<held { show(.quiet(game)) }
    moments.append(("rewind", save.id, (Double(recording.count) - after) * frame, shown, pressed))
    // The next frame is a whole one later than this.
    run(to: clock + after - 1)
    // The game goes on, and the recorder catches up a bit later.
    if stall && held == 0 { for _ in 0..<dice.pick(1...20) { run(to: clock + 1); holes.append(clock); show(.gone(game, sound())) } }
}

func some(_ least: Double, _ most: Double) -> Int { Int(dice.pick(least...most) * Double(fps)) }

// Slow motion. Here every time is counted in frames, and a frame shows what the game's clock says right when it comes up.
var slowNotes: [(at: Double, text: String)] = []
/// How much time passes in the game within a frame, for the sound under it.
var tempo: [Int: (Double) -> Double] = [:]
/// Where the camera points in each frame of the recording, in degrees.
var looks: [Int: (Double, Double)] = [:]
/// The game's clock for every frame of the recording.
var film: [Double] = []
if options.contains("slow") {
    var changes: [(at: Double, speed: Double)] = [], rate = 20, lost = -0.3, camera = (0.0, 0.0), turned: [Int] = []
    var saved: [(id: Int, game: Int, clock: Double, total: Double, history: [Kept], camera: (Double, Double))] = []
    let unit = fps == 60 ? 2.0 : 1.0, waves = (0..<8).map { _ in (dice.pick(0.02...0.35), dice.pick(0.0...6.0)) }
    func total(_ x: Double) -> Double {
        var sum = 0.0, now = 0.0, speed = 1.0
        for c in changes where c.at < x { sum += (c.at - now) * speed; (now, speed) = c }
        return sum + (x - now) * speed
    }
    /// The longest whole number of steps in it.
    func whole(_ time: Double) -> Double { (time / unit + 1e-7).rounded(.down) * unit }
    func note(_ what: String, _ at: Double, _ more: String) { slowNotes.append((at * frame, "\"what\":\"\(what)\"\(more)")) }
    func set(_ to: Int, _ now: Double) {
        var at = now + 0.001 / frame
        let speed = changes.last { $0.at <= at }?.speed ?? 1, longer = at - total(at)
        if to == 20 { if speed < 1 { at += ((longer / unit - 1e-7).rounded(.up) * unit - longer) / (1 - speed) } }
        changes.removeAll { $0.at >= at }
        changes.append((at, Double(to) / 20))
        note("speed", at, ",\"rate\":\(to)")
        turned.append(recording.count)
    }
    func here() -> Double { Double(recording.count) }
    func look() {
        if options.contains("turn") {
            // The mouse is as fast as ever, whatever the game does.
            func v(_ n: Int) -> Double { let (a, b) = waves[n]; return sin(here() * a + b) }
            camera.0 += (v(0) + v(1) + v(2) * v(3)) * 0.9 - camera.0 * 0.06; camera.1 += (v(4) + v(5) * v(6)) * 0.5 - camera.1 * 0.06
        }
        looks[recording.count] = camera
    }
    func go(_ count: Int) {
        for _ in 0..<count where game + 3 < last {
            look()
            run(to: total(here()) - lost)
            history.append((game, recording.count, clock, sound()))
            let n = here(); tempo[recording.count] = { (total(n + $0) - total(n)) * Double(every) }
            film.append(clock); show(.play(game, sound()))
        }
    }
    func hold(_ bit: Bit, _ at: Double? = nil) { looks[recording.count] = camera; film.append(at ?? clock); show(bit) }
    func save() {
        let x = here(), id = saved.count + 1, pause = dice.pick(0...2) * (rate == 20 ? Int(unit) : 1)
        run(to: total(x) - lost)
        saved.append((id, game, clock, total(x), history, camera))
        for _ in 0..<pause {
            // Too short to be cut out: the game catches up on it.
            if rate != 20 { clock = total(here()) - lost; history.append((game, recording.count, clock, sound())) }
            hold(.quiet(game))
        }
        if rate == 20 { lost += Double(pause) }
        note("save", x, ",\"save\":\"\(arguments[4])s\(id)\",\"number\":\(id)" + (rate == 20 && pause > 0 ? ",\"resumed\":@\((x + Double(pause)) * frame)@" : ""))
    }
    func back(to s: (id: Int, game: Int, clock: Double, total: Double, history: [Kept], camera: (Double, Double))) {
        let pressed = here(), held = options.contains("tap") || dice.pick(0...1) == 0 ? 0 : dice.pick(10...60)
        if rate != 20 { set(20, pressed) }
        for _ in 0..<dice.pick(7...30) { hold(.quiet(game)) }
        var shown = here()
        camera = s.camera
        for _ in 0..<held { hold(.quiet(s.game), s.clock) }
        // Goes on at the first frame that's no further than one from the right moment.
        func off() -> Double { let gone = total(here()) - s.total; return gone - whole(gone) }
        while off() >= 1 { if held > 0 { hold(.quiet(s.game), s.clock) } else { hold(.quiet(game)) } }
        if held == 0 { shown = here() }
        let at = here(), right = at - off()
        lost = total(right) - s.clock
        (game, clock, history) = (s.game, s.clock, s.history)
        note("rewind", at, ",\"save\":\"\(arguments[4])s\(s.id)\",\"number\":\(s.id),\"pressed\":@\(pressed * frame)@,\"shown\":@\(shown * frame)@,\"clock\":@\(right * frame)@")
        if rate != 20 { set(rate, at) }
    }
    func menu() {
        let opened = here()
        run(to: total(opened) - lost)
        note("menu", opened, ",\"open\":true")
        if rate != 20 { set(20, opened) }
        for _ in 0..<some(0.3, 2) { if dice.pick(0...5) == 0 { menuLook += dice.pick(1...3) }; hold(.menu(game, menuLook)) }
        func gone() -> Double { total(here()) - total(opened) }
        while gone() - whole(gone()) >= 1 { hold(.menu(game, menuLook)) }
        lost += whole(gone())
        note("menu", here(), ",\"open\":false")
        note("still", here() + 1, ",\"millis\":\(whole(gone()) * frame * 1000)")
        if rate != 20 { set(rate, here()) }
    }
    func toggle() { rate = rate == 20 ? [10, 10, 8, 5, 3, 2, 1][dice.pick(0...6)] : 20; set(rate, here()) }
    go(some(1, 3))
    for _ in 0..<dice.pick(3...5) {
        if dice.pick(0...1) == 0 { toggle(); go(some(0.4, 2)) }
        if !options.contains("norewind") { save(); go(some(0.3, 2)) }
        for _ in 0..<dice.pick(1...2) {
            if dice.pick(0...3) > 0 { toggle(); go(some(0.3, 3)) }
            if options.contains("menu"), dice.pick(0...1) == 0 { menu(); go(some(0.3, 1)) }
            if !options.contains("norewind") { back(to: dice.pick(0...4) == 0 ? saved[dice.pick(0...saved.count - 1)] : saved.last!); go(some(0.5, 2)) }
        }
        if rate == 20 || dice.pick(0...3) > 0 { toggle(); go(some(0.5, 2)) }
    }
    if !changes.contains(where: { $0.speed < 1 }) { toggle(); go(some(1, 2)) }
    // Where the camera pointed around every change, a line for each second. What's held still isn't written down.
    let moving = Set(tempo.keys), wanted = Set(turned.flatMap { $0 - fps...$0 + fps * 3 }).intersection(moving).sorted()
    var line: [Int] = []
    for n in wanted + [Int.max] {
        if line.count >= 60 || line.last.map({ n != $0 + 1 }) ?? false {
            let first = line[0]
            note("turns", Double(first), ",\"frames\":[" + line.flatMap { n in
                // The game mostly runs faster than the recorder.
                (0..<(options.contains("fast") ? 3 : 1)).map { k in
                    let on = Double(k) / 3, one = looks[n]!, two = looks[n + 1] ?? one
                    func angle(_ a: Double, _ b: Double) -> Int { Int(((a + (b - a) * on) * 1000).rounded()) }
                    return "\(Int((Double(n - first) + on) * frame * 1e6)),\(angle(one.0, two.0)),\(angle(one.1, two.1))"
                }
            }.joined(separator: ",") + "]")
            line = []
        }
        line.append(n)
    }
} else {
// The recording starts while the menu is still open.
if options.contains("menu") && dice.pick(0...4) == 0 { menus.append((true, -dice.pick(0.5...9), nil)); menu(1, notedOpen: false) }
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
        if options.contains("still") { let id = saves.last!; _ = id; for _ in 0..<some(0.5, 1.5) { clock += 1; history.append((game, recording.count, clock, sound())); show(.quiet(game)) } }
    }
    play(some(0.8, 3), step: 1)
    _ = round
}
// And ends with it open again.
if options.contains("menu") && dice.pick(0...3) == 0 { menu(1, closes: false); if dice.pick(0...1) == 0 { menus.append((false, Double(recording.count) * frame + dice.pick(0.5...9), nil)) } }
}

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
for line in slowNotes {
    // Anything between two @ is a time.
    let parts = line.text.split(separator: "@", omittingEmptySubsequences: false)
    notes += "{" + parts.enumerated().map { $0.offset % 2 == 1 ? "\(nanos(Double($0.element)!))" : String($0.element) }.joined() + ",\"wall\":\(micros(line.at)),\"nanos\":\(nanos(line.at))}\n"
}
for m in moments {
    notes += "{\"what\":\"\(m.what)\",\"save\":\"\(arguments[4])s\(m.id)\",\"number\":\(m.id),\"wall\":\(micros(m.at)),\"nanos\":\(nanos(m.at + (exact && m.what == "rewind" ? dice.pick(0...0.4) * frame : 0)))"
    if exact && m.what == "rewind" { notes += ",\"clock\":\(nanos(m.at))" }
    notes += m.what == "rewind" ? ",\"pressed\":\(nanos(m.pressed)),\"shown\":\(nanos(m.shown))}\n" : (resumed[m.id].map { ",\"resumed\":\(nanos($0))" } ?? "") + "}\n"
}
for m in menus {
    notes += "{\"what\":\"menu\",\"open\":\(m.open),\"wall\":\(micros(m.at)),\"nanos\":\(nanos(m.at))}\n"
    if let still = m.still { notes += "{\"what\":\"still\",\"millis\":\(still * 1000),\"wall\":\(micros(m.at)),\"nanos\":\(nanos(m.at + frame))}\n" }
}
notes += "{\"what\":\"rewind\",\"save\":\"old\",\"number\":90,\"wall\":\(micros(4000)),\"nanos\":\(nanos(4000)),\"pressed\":\(nanos(3999.8)),\"shown\":\(nanos(4000))}\n"
try? FileManager.default.removeItem(at: folder)
try! FileManager.default.createDirectory(at: folder.appendingPathComponent("notes"), withIntermediateDirectories: true)
try! notes.write(to: folder.appendingPathComponent("notes/a.jsonl"), atomically: true, encoding: .utf8)
try! JSONSerialization.data(withJSONObject: ["expected": history.map(\.game), "at": history.map(\.at), "clock": history.map(\.clock), "sound": history.map(\.sound), "holes": holes, "from": from, "seconds": seconds, "fps": fps, "film": film, "start": began - latency] as [String: Any])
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
            var heard: Double?
            if case .play(_, let at) = recording[a] { heard = at }
            if case .gone(_, let at) = recording[a] { heard = at }
            if let at = heard, let passed = tempo[a] {
                // Between two samples it's a mix of the ones around, weighted by how close they are.
                for i in 0..<perFrame {
                    let place = (at + passed(Double(i) / Double(perFrame))) * 800, middle = Int(place.rounded(.down))
                    for c in 0..<2 {
                        var sum: Float = 0
                        for k in middle - 11...middle + 12 where k >= 0 && k * 2 + 1 < samples.count {
                            let x = (place - Double(k)) * .pi
                            sum += samples[k * 2 + c] * Float(abs(x) < 1e-6 ? 1 : sin(x) / x * (0.5 + 0.5 * cos(x / 12.5)))
                        }
                        piece[i * 2 + c] = sum
                    }
                }
            } else if let at = heard {
                let start = max(0, Int((at * 800).rounded())) * 2
                for i in 0..<perFrame * 2 where start + i < samples.count { piece[i] = samples[start + i] }
            }
            audio.append(wrap(piece, at: a * perFrame)); a += 1
        }
    }

    let context = CIContext()
    var reader: AVAssetReader?, output: AVAssetReaderTrackOutput?, at = -1, image: CVPixelBuffer?
    var shown = (-1, -1), pointed = (0.0, 0.0)
    // What the menu looks like: everything behind it darker, and a grid of pictures on top.
    let cards = (0..<8).map { n in CIImage(color: CIColor(red: dice.pick(0.05...0.7), green: dice.pick(0.05...0.7), blue: dice.pick(0.05...0.7))).cropped(to: CGRect(x: 0, y: 0, width: 330, height: 186)) }
    let cursor = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 14, height: 20))
    for (n, bit) in recording.enumerated() {
        let g: Int
        var look = -1
        switch bit {
        case .play(let x, _), .quiet(let x): g = x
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
        let camera = options.contains("turn") ? looks[n] ?? (0, 0) : (0, 0)
        if options.contains("vfr") && (g, look) == shown && camera == pointed { continue }
        shown = (g, look); pointed = camera
        if writer.status != .writing { FileHandle.standardError.write("Not filmed, take another seed: \(String(describing: writer.error))\n".data(using: .utf8)!); exit(3) }
        var pixels = image!
        if big || look >= 0 || options.contains("turn") || options.contains("cam") || options.contains("dark") {
            var new: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &new)
            var picture = CIImage(cvPixelBuffer: pixels)
            // Closer up, so there's room to look around in.
            if options.contains("turn") {
                picture = picture.transformed(by: CGAffineTransform(translationX: -960, y: -540)).transformed(by: CGAffineTransform(scaleX: 1.3, y: 1.3))
                    .transformed(by: CGAffineTransform(translationX: 960 - max(-19, min(19, camera.0)) * 15, y: 540 + max(-10, min(10, camera.1)) * 15))
            }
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
        while !video.isReadyForMoreMediaData {
            // The encoder gives up on a made up picture now and then. That's no test of anything.
            if writer.status != .writing { FileHandle.standardError.write("Not filmed, take another seed: \(String(describing: writer.error))\n".data(using: .utf8)!); exit(3) }
            usleep(500)
        }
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
