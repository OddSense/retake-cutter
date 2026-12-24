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
    /// where the clock went on.
    var resumed: Double?

    func moved(by offset: Double) -> Moment {
        var m = self
        m.time += offset
        m.shown += offset
        m.pressed += offset
        m.resumed = m.resumed.map { $0 + offset }
        return m
    }
}

/// A stretch with the saves menu on screen. The game stands still for all of it.
struct Menu {
    /// The game drew the menu for the first time.
    var from: Double
    /// The game drew its first picture without it, or infinity if the menu was never closed.
    var to: Double

    func moved(by offset: Double) -> Menu { Menu(from: from + offset, to: to + offset) }
}

/// Everything the mod noted.
struct Notes {
    var moments: [Moment] = []
    var menus: [Menu] = []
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
        let open: Bool?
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
        let lines = text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Line.self, from: Data($0.utf8)) }
            .sorted { $0.nanos < $1.nanos }
        var start: Double?, opened: Double?
        for line in lines {
            let steady = Double(line.nanos) / 1e9
            let here = Double(line.wall) / 1e6 - steady
            if start == nil || abs(here - start!) > 0.25 { start = here }
            let time = steady + start!
            if line.what == "menu" {
                if line.open == true { opened = opened ?? time }
                else if let from = opened {
                    notes.menus.append(Menu(from: from, to: time))
                    opened = nil
                }
            }
            guard line.what == "save" || line.what == "rewind", let save = line.save, let number = line.number else { continue }
            notes.moments.append(Moment(kind: line.what == "save" ? .save : .rewind, save: save, number: number, time: time,
                                        shown: Double(line.shown ?? line.nanos) / 1e9 + start!,
                                        pressed: Double(line.pressed ?? line.nanos) / 1e9 + start!,
                                        resumed: line.resumed.map { Double($0) / 1e9 + start! }))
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
