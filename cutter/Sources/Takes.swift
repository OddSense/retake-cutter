import Foundation

/// One save or rewind that the mod noted while playing. Times are in seconds, on one shared clock.
struct Moment {
    enum Kind { case save, rewind }
    let kind: Kind
    /// Saves have no other name that stays unique across worlds, so this is when the save was made.
    let save: String
    let number: Int
    /// The moment itself: the picture that was saved, or the game carrying on after a rewind.
    var time: Double
    /// Rewinds only: when the saved picture came up. Earlier than `time` if the key was held.
    var shown: Double
    /// Rewinds only: when the key was pressed. The old picture stands still from here until `shown`.
    var pressed: Double
    /// Saves only: when the game went on. Its own clock stood still in between. Nil if it's from before Retake 0.39.0,
    /// where the clock went on, and for a short one since 0.40.0, where the game catches up on it by itself.
    var resumed: Double?
    /// Rewinds only: when the game's clock said the same as at the save. Everything between the save and this never
    /// happened, down to the millisecond.
    var clock: Double

    func moved(by offset: Double) -> Moment {
        var m = self
        m.time += offset
        m.shown += offset
        m.pressed += offset
        m.resumed = m.resumed.map { $0 + offset }
        m.clock += offset
        return m
    }
}

/// A stretch with the saves menu on screen. The game stands still for all of it.
struct Menu {
    /// The game drew the menu for the first time.
    var from: Double
    /// The game drew its first picture without it, or infinity if the menu was never closed.
    var to: Double
    /// How long the game's clock really stood still for it, or nil if it's from before Retake 0.40.0.
    var still: Double?

    func moved(by offset: Double) -> Menu { Menu(from: from + offset, to: to + offset, still: still) }
}

/// How fast the game was running. In slow motion a recording is longer than what happened in it.
struct Pace {
    /// From `at` on, until the next one. The speed is 1 at the usual 20 ticks a second.
    var changes: [(at: Double, speed: Double)] = []

    func moved(by offset: Double) -> Pace { Pace(changes: changes.map { ($0.at + offset, $0.speed) }) }

    func speed(at time: Double) -> Double { changes.last { $0.at <= time }?.speed ?? 1 }

    /// How much time passed in the game from one moment to another.
    func game(_ from: Double, _ to: Double) -> Double {
        if from > to { return -game(to, from) }
        var sum = 0.0, now = from, speed = speed(at: from)
        for change in changes where change.at > from && change.at < to {
            sum += (change.at - now) * speed
            (now, speed) = change
        }
        return sum + (to - now) * speed
    }

    /// When that much time had passed in the game since `from`.
    func time(_ game: Double, after from: Double) -> Double {
        var left = game, now = from, speed = speed(at: from)
        for change in changes where change.at > from {
            if (change.at - now) * speed >= left { break }
            left -= (change.at - now) * speed
            (now, speed) = change
        }
        return now + left / speed
    }

    /// Whether it was anything but the usual at any time in between.
    func slow(_ from: Double, _ to: Double) -> Bool { speed(at: from) != 1 || changes.contains { $0.at > from && $0.at < to && $0.speed != 1 } }
}

/// Which way the camera pointed, frame by frame, for a few seconds.
struct Turn {
    /// Degrees.
    var looks: [(time: Double, yaw: Double, pitch: Double)]
    /// How many degrees it turned in all.
    var turned: Double { zip(looks, looks.dropFirst()).reduce(0) { $0 + abs($1.1.yaw - $1.0.yaw) + abs($1.1.pitch - $1.0.pitch) } }

    func moved(by offset: Double) -> Turn { Turn(looks: looks.map { ($0.time + offset, $0.yaw, $0.pitch) }) }
}

/// Everything the mod noted.
struct Notes {
    var moments: [Moment] = []
    var menus: [Menu] = []
    var pace = Pace()
    var turns: [Turn] = []
}

/// A stretch of the recording that belongs to the clean run.
struct Piece {
    /// The rewind it starts after, or nil for the start of the recording.
    let from: Moment?
    /// The save it ends at, or nil for the end of the recording.
    let to: Moment?
}

enum Takes {
    private struct Line: Decodable {
        let what: String
        let save: String?
        let number: Int?
        let wall: Int64
        let nanos: Int64
        let shown: Int64?
        let pressed: Int64?
        let resumed: Int64?
        let clock: Int64?
        let millis: Double?
        let open: Bool?
        let rate: Double?
        let frames: [Double]?
    }

    /// Every place a game folder with notes from the mod could be.
    static func folders() -> [URL] {
        let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        var games = [support.appendingPathComponent("minecraft")]
        for launcher in ["ModrinthApp/profiles", "PrismLauncher/instances", "com.modrinth.theseus/profiles"] {
            let all = (try? FileManager.default.contentsOfDirectory(at: support.appendingPathComponent(launcher), includingPropertiesForKeys: nil)) ?? []
            for one in all { games += [one, one.appendingPathComponent("minecraft"), one.appendingPathComponent(".minecraft")] }
        }
        return games.map { $0.appendingPathComponent("retake/takes") }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func load(_ folders: [URL]) -> Notes {
        var all = Notes()
        for folder in folders {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "jsonl" { read(file, into: &all) }
        }
        all.moments.sort { $0.time < $1.time }
        all.menus.sort { $0.from < $1.from }
        all.pace.changes.sort { $0.at < $1.at }
        all.turns.sort { $0.looks[0].time < $1.looks[0].time }
        // The game was closed with the menu open. Whatever is noted next comes from another time playing.
        for n in all.menus.indices where all.menus[n].to == .infinity {
            let from = all.menus[n].from
            let next = [all.moments.first { $0.time > from }?.time, n + 1 < all.menus.count ? all.menus[n + 1].from : nil].compactMap { $0 }
            all.menus[n].to = next.min() ?? .infinity
        }
        return all
    }

    /// The steady clock places the moments, and the wall clock only says where that clock started. The steady one stands
    /// still while the Mac sleeps, so its start is looked up again whenever the two drift apart.
    private static func read(_ file: URL, into notes: inout Notes) {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let written = text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Line.self, from: Data($0.utf8)) }
        // A change of speed is noted a moment ahead, and one that comes up before it takes its place.
        var speeds: [Int64: Double] = [:]
        for line in written where line.what == "speed" {
            speeds = speeds.filter { $0.key < line.nanos }
            if let rate = line.rate, rate > 0 { speeds[line.nanos] = rate / 20 }
        }
        let lines = written.sorted { $0.nanos < $1.nanos }
        var start: Double?, opened: Double?
        let first = notes.menus.count
        for line in lines {
            let steady = Double(line.nanos) / 1e9
            let here = Double(line.wall) / 1e6 - steady
            if start == nil || abs(here - start!) > 0.25 { start = here }
            let time = steady + start!
            // Slow motion ends with the game it was in.
            if notes.pace.changes.isEmpty || line.nanos == lines[0].nanos { notes.pace.changes.append((time, 1)) }
            if line.what == "speed", let speed = speeds[line.nanos] { notes.pace.changes.append((time, speed)) }
            if line.what == "turns", let frames = line.frames, frames.count >= 6 {
                notes.turns.append(Turn(looks: stride(from: 0, to: frames.count - 2, by: 3).map { (time + frames[$0] / 1e6, frames[$0 + 1] / 1000, frames[$0 + 2] / 1000) }))
            }
            if line.what == "menu" {
                if line.open == true { opened = opened ?? time }
                else if let from = opened {
                    notes.menus.append(Menu(from: from, to: time))
                    opened = nil
                }
            }
            // Only known a frame after the menu is gone.
            if line.what == "still", notes.menus.count > first, let millis = line.millis { notes.menus[notes.menus.count - 1].still = millis / 1000 }
            guard line.what == "save" || line.what == "rewind", let save = line.save, let number = line.number else { continue }
            notes.moments.append(Moment(kind: line.what == "save" ? .save : .rewind, save: save, number: number, time: time,
                                        shown: Double(line.shown ?? line.nanos) / 1e9 + start!,
                                        pressed: Double(line.pressed ?? line.nanos) / 1e9 + start!,
                                        resumed: line.resumed.map { Double($0) / 1e9 + start! },
                                        clock: Double(line.clock ?? line.nanos) / 1e9 + start!))
        }
        if let opened { notes.menus.append(Menu(from: opened, to: .infinity)) }
    }

    /// Follows the final run backward from the end of the recording. What's on screen at the end came after the last
    /// rewind; before that came whatever led up to the save it went to; and so on. Everything else was thrown away in
    /// the game too. Times count from the start of the recording.
    static func cleanRun(_ moments: [Moment], length: Double) -> [Piece] {
        let inside = moments.filter { $0.time >= 0 && $0.time <= length }
        var pieces: [Piece] = []
        var end: Moment?
        while true {
            let limit = end?.time ?? .infinity
            guard let rewind = inside.last(where: { $0.kind == .rewind && $0.time < limit }) else {
                pieces.append(Piece(from: nil, to: end))
                break
            }
            pieces.append(Piece(from: rewind, to: end))
            // A save from before the recording: the run can't go back any further.
            guard let save = inside.last(where: { $0.kind == .save && $0.save == rewind.save && $0.time < rewind.time }) else { break }
            end = save
        }
        return pieces.reversed()
    }
}
