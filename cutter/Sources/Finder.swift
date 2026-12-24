import AVFoundation

/// A piece of the recording to keep, exact to the frame. Seconds, counted like the recording's own frames.
struct Keep {
    var from: Double { didSet { (soundFrom, earlier) = (from, []) } }
    var to: Double
    /// The frame on screen at `from` can be older than that if the recorder skipped frames while nothing moved.
    var firstFrame: Double
    /// Where it belongs in the new video, going by the game's own clock. See `Finder.placed`.
    var place = 0.0
    /// Where its sound takes over. That's never missing, even if the first pictures are.
    var soundFrom: Double
    /// Pictures of the new take in front of `from`, that looked like the saved one all over again.
    var earlier: [Double] = []
    /// How the cut in front of this piece looks, or nil for the first piece.
    var seam: Seam?
    /// How fast the game was running, 1 being the usual.
    var speed = 1.0

    init(from: Double, to: Double, firstFrame: Double, seam: Seam? = nil) {
        (self.from, self.to, self.firstFrame, self.seam, soundFrom) = (from, to, firstFrame, seam, from)
    }

    /// How long it is in the new video.
    var length: Double { (to - from) * speed }
    /// Which moment of the recording belongs to one of the new video.
    func moment(_ time: Double) -> Double { min(max(from, from + (time - place) / speed), to) }
}

struct Seam {
    /// Difference between the last frame before the cut and the first one after it.
    let jump: Double
    /// Difference between neighboring frames on either side of it, so what normal movement looks like here.
    let movement: Double

    var looksClean: Bool { jump <= max(movement * 2.5, 0) + 1.0 }
}

/// Matches the mod's notes with a recording.
final class Finder {
    private let recording: Recording
    private let looker: Looker
    /// How fast the game was running, in the recording's own time.
    var pace = Pace()

    init(_ recording: Recording) {
        self.recording = recording
        looker = Looker(recording: recording, ahead: Ahead())
    }

    // MARK: When did the recording start?

    /// The video file says roughly when it was made, but not to the frame. So this looks for the rewinds themselves:
    /// the picture jumps at each one, and what comes up is a picture from earlier in the video, exactly as long before
    /// as the notes say. Returns the shared clock's time at the video's zero.
    func findStart(_ moments: [Moment], _ turns: [Turn], progress: @escaping (Double) -> Void) async throws -> Double {
        let length = recording.end, guesses = await guesses()
        // The date is mostly right to within a second, so a short look around each rewind is enough. That only counts if
        // nearly all of them fit without a doubt. If not, it takes a longer look.
        for slack in [1.2, 4.0] {
            for guess in guesses {
                let here = moments.map { $0.moved(by: -guess) }
                let rewinds = here.filter { $0.kind == .rewind && $0.shown > 0 && $0.shown < length }
                guard !rewinds.isEmpty else { continue }
                var windows: [(Double, Double)] = []
                var pairs: [(rewind: Moment, save: Moment?)] = []
                for rewind in Finder.spread(rewinds, 6) {
                    let save = here.last { $0.kind == .save && $0.save == rewind.save && $0.time < rewind.time }
                    pairs.append((rewind, save.flatMap { $0.time > 0 ? $0 : nil }))
                    windows.append((rewind.shown - slack, rewind.time + slack))
                    if let save = pairs.last?.save { windows.append((save.time - slack, save.time + slack)) }
                }
                let merged = Finder.merge(windows)
                var looks: [Look] = []
                looker.prepare(merged)
                for (n, window) in merged.enumerated() {
                    looks += try looker.looks(from: window.0, to: window.1)
                    progress(0.5 * Double(n + 1) / Double(merged.count))
                }
                if let offset = Finder.bestOffset(pairs, looks, frame: recording.frameSeconds, within: slack - 0.2, strict: slack < 4) { return guess - offset }
            }
        }
        // No rewinds, only slow motion.
        for guess in guesses { if let offset = try offset(turns.map { $0.moved(by: -guess) }) { return guess - offset } }
        // The file's dates are no help, for example after sending it to another computer. Look through all of it.
        guard moments.contains(where: { $0.kind == .rewind }) else { throw CutterError.noRewinds }
        let looks = try looker.looks(from: recording.start, to: recording.end, grid: Looker.coarse) { progress(0.5 + 0.5 * $0) }
        if let start = Finder.searchEverything(moments, looks, frame: recording.frameSeconds, length: length) { return start }
        throw CutterError.noRewinds
    }

    /// Finds the camera's noted turns in the picture, which moves the other way whenever the camera does. Returns how much
    /// later everything is in the recording than `turns` say, or nil if nothing fits.
    private func offset(_ turns: [Turn]) throws -> Double? {
        let frame = recording.frameSeconds, reach = 4.0
        // Only where the camera moved, and no more than it takes.
        let turns = Finder.spread(turns.filter { $0.looks[0].time > -reach && $0.looks.last!.time < recording.end + reach && $0.turned > 2 }, 16)
        let windows = Finder.merge(turns.map { ($0.looks[0].time - reach, $0.looks.last!.time + reach) })
        guard !windows.isEmpty else { return nil }
        looker.prepare(windows)
        var moves: [(from: Double, to: Double, x: Double, y: Double)] = []
        for window in windows {
            let looks = try looker.looks(from: window.0, to: window.1)
            for (one, two) in zip(looks, looks.dropFirst()) where two.time - one.time < frame * 1.5 {
                let (x, y) = one.shift(to: two)
                moves.append((one.time, two.time, x, y))
            }
        }
        /// How far the camera had turned at a moment, or nil if it isn't noted.
        func turned(_ time: Double, _ turn: Turn) -> (yaw: Double, pitch: Double)? {
            let next = turn.looks.partitioningIndex { $0.time > time }
            guard next > 0, next < turn.looks.count, turn.looks[next].time - turn.looks[next - 1].time < 0.1 else { return nil }
            return (turn.looks[next - 1].yaw, turn.looks[next - 1].pitch)
        }
        /// How well what's seen fits what's noted. Every move counts at most as much as it was noted, so a flash or a
        /// sudden jump can't drown out the rest.
        func fit(_ offset: Double) -> Double {
            var pairs: [(seen: (x: Double, y: Double), noted: (x: Double, y: Double))] = []
            for turn in turns {
                let from = moves.partitioningIndex { $0.from - offset >= turn.looks[0].time }
                for move in moves[from...] {
                    if move.to - offset > turn.looks.last!.time { break }
                    guard let one = turned(move.from - offset, turn), let two = turned(move.to - offset, turn) else { continue }
                    let x = one.yaw - two.yaw, y = one.pitch - two.pitch
                    // Too far to be found again in the next picture.
                    if abs(x) > 8 || abs(y) > 6 { continue }
                    pairs.append(((move.x, move.y), (x, y)))
                }
            }
            // How far the picture moves for one degree depends on the field of view.
            let scales = pairs.filter { hypot($0.noted.x, $0.noted.y) > 0.2 }
                .map { ($0.seen.x * $0.noted.x + $0.seen.y * $0.noted.y) / ($0.noted.x * $0.noted.x + $0.noted.y * $0.noted.y) }.sorted()
            guard scales.count >= 12, scales[scales.count / 2] > 0.2 else { return 0 }
            let scale = scales[scales.count / 2]
            var sum = 0.0, most = 0.0
            for (seen, noted) in pairs {
                let x = noted.x * scale, y = noted.y * scale, weight = min(4, hypot(x, y))
                sum += weight * 2 * (seen.x * x + seen.y * y) / (seen.x * seen.x + seen.y * seen.y + x * x + y * y + 0.02)
                most += weight
            }
            return sum / most
        }
        let step = frame / 4, tries = (-Int(reach / step)...Int(reach / step)).map { (offset: Double($0) * step, fit: fit(Double($0) * step)) }
        guard let best = tries.max(by: { $0.fit < $1.fit }), best.fit > 0.5 else { return nil }
        let other = tries.filter { abs($0.offset - best.offset) > 0.4 }.map(\.fit).max() ?? 0
        guard other < best.fit * 0.85 else { return nil }
        // Anywhere within one of the game's frames fits just as well. What's noted is when it was made, and that's at the
        // end of it.
        let around = tries.filter { abs($0.offset - best.offset) < frame * 2 }
        let least = best.fit - (best.fit - around.map(\.fit).min()!) * 0.02
        let good = around.filter { $0.fit >= least }.map(\.offset)
        let gaps = turns.flatMap { zip($0.looks.dropFirst(), $0.looks).map { $0.time - $1.time } }.sorted()
        return (good.first! + good.last!) / 2 + min(frame, gaps[gaps.count / 2]) / 2
    }

    /// When the recording may have started, most trusted first.
    private func guesses() async -> [Double] {
        var starts: [Double] = []
        let length = recording.end
        func add(_ date: Date?) {
            guard let time = date?.timeIntervalSince1970, time > 1_600_000_000 else { return }
            // Some programs write down when they started, others when they finished.
            starts += [time, time - length]
        }
        for item in (try? await recording.asset.load(.metadata)) ?? [] {
            let name = item.identifier?.rawValue.lowercased() ?? ""
            guard name.contains("creationdate") || name.contains("date") else { continue }
            if let date = try? await item.load(.dateValue) { add(date) }
            else if let text = try? await item.load(.stringValue) { add(ISO8601DateFormatter().date(from: text)) }
        }
        if let item = try? await recording.asset.load(.creationDate), let date = try? await item.load(.dateValue) { add(date) }
        add(Finder.date(inName: recording.url.lastPathComponent))
        let file = try? recording.url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        add(file?.creationDate)
        add(file?.contentModificationDate)
        var kept: [Double] = []
        for start in starts where !kept.contains(where: { abs($0 - start) < 1.5 }) { kept.append(start) }
        return kept
    }

    /// Recorders name files like "2026-12-22 16-15-38.mov" or "Screen Recording 2026-12-22 at 4.15.38 PM.mov".
    static func date(inName name: String) -> Date? {
        let clean = name.replacingOccurrences(of: "\u{202F}", with: " ")
        guard let match = clean.firstMatch(of: /(\d{4})-(\d\d)-(\d\d)\D{1,6}(\d{1,2})[.:\-_](\d\d)[.:\-_](\d\d)\s*([AaPp][Mm])?/) else { return nil }
        var parts = DateComponents()
        (parts.year, parts.month, parts.day) = (Int(match.1), Int(match.2), Int(match.3))
        var hour = Int(match.4) ?? 0
        if let half = match.7?.lowercased() { hour = hour % 12 + (half == "pm" ? 12 : 0) }
        (parts.hour, parts.minute, parts.second) = (hour, Int(match.5), Int(match.6))
        return Calendar(identifier: .gregorian).date(from: parts)
    }

    private static func spread<T>(_ all: [T], _ count: Int) -> [T] {
        all.count <= count ? all : (0..<count).map { all[$0 * (all.count - 1) / (count - 1)] }
    }

    private static func merge(_ windows: [(Double, Double)]) -> [(Double, Double)] {
        var merged: [(Double, Double)] = []
        for window in windows.sorted(by: { $0.0 < $1.0 }) {
            if let last = merged.last, window.0 <= last.1 + 0.5 { merged[merged.count - 1].1 = max(last.1, window.1) } else { merged.append(window) }
        }
        return merged
    }

    /// How much each frame differs from the one before it. Frames from different windows aren't neighbors.
    private static func jumps(_ looks: [Look]) -> [Double] {
        looks.indices.map { i in looks[i].first || i == 0 ? 0 : looks[i].difference(looks[i - 1]) }
    }

    private static func bestOffset(_ pairs: [(rewind: Moment, save: Moment?)], _ looks: [Look], frame: Double, within: Double, strict: Bool) -> Double? {
        let jumps = jumps(looks)
        var tries: [Double] = []
        for pair in pairs {
            let near = looks.indices.filter { abs(looks[$0].time - pair.rewind.shown) <= within && jumps[$0] > 0.5 }
            let biggest = near.sorted { jumps[$0] > jumps[$1] }.prefix(15)
            tries += biggest.map { looks[$0].time - pair.rewind.shown }
            // Or the picture came up while the recorder couldn't keep up, and only when it froze is certain.
            tries += biggest.filter { looks[$0].time - looks[$0 - 1].time > pair.rewind.shown - pair.rewind.pressed + frame * 3 }
                .map { looks[$0 - 1].time + frame / 2 - pair.rewind.pressed }
        }
        return pick(tries, pairs, looks, jumps, frame, strict)
    }

    static func searchEverything(_ moments: [Moment], _ looks: [Look], frame: Double, length: Double) -> Double? {
        let jumps = jumps(looks)
        let biggest = looks.indices.filter { jumps[$0] > 1 }.sorted { jumps[$0] > jumps[$1] }.prefix(150)
        let rewinds = moments.filter { $0.kind == .rewind }
        var best: (score: Double, start: Double)?
        for first in rewinds {
            for i in biggest {
                let start = first.shown - looks[i].time
                let from = rewinds.partitioningIndex { $0.shown >= start }, to = rewinds.partitioningIndex { $0.shown > start + length }
                guard from < to else { continue }
                let pairs = spread(Array(rewinds[from..<to]), 12).map { rewind in
                    (rewind: rewind.moved(by: -start), save: moments.last { $0.kind == .save && $0.save == rewind.save && $0.time < rewind.time }
                        .flatMap { $0.time > start ? $0.moved(by: -start) : nil })
                }
                if let score = score(0, pairs, looks, jumps, frame, strict: true), score > best?.score ?? 0 {
                    best = (score, start - center(0, pairs, looks, jumps, frame))
                }
            }
        }
        return best?.start
    }

    private static func pick(_ tries: [Double], _ pairs: [(rewind: Moment, save: Moment?)], _ looks: [Look], _ jumps: [Double], _ frame: Double, _ strict: Bool) -> Double? {
        var best: (score: Double, offset: Double)?
        for offset in tries {
            if let score = score(offset, pairs, looks, jumps, frame, strict: strict), score > best?.score ?? 0 { best = (score, offset) }
        }
        return best.map { center($0.offset, pairs, looks, jumps, frame) }
    }

    /// A rewind can happen anywhere between two frames, so a single one is up to a frame off. The middle of all of them
    /// is closer.
    private static func center(_ offset: Double, _ pairs: [(rewind: Moment, save: Moment?)], _ looks: [Look], _ jumps: [Double], _ frame: Double) -> Double {
        func middle(_ all: [Double]) -> Double? {
            let all = all.sorted()
            return all.isEmpty ? nil : (all[all.count / 2] + all[(all.count - 1) / 2]) / 2
        }
        let found = pairs.compactMap { pair in arrival(looks, jumps, pair.rewind, offset, frame).map { (at: $0.at, late: $0.late, rewind: pair.rewind) } }
        return middle(found.filter { !$0.late }.map { looks[$0.at].time - $0.rewind.shown })
            ?? middle(found.map { looks[$0.at - 1].time + frame / 2 - $0.rewind.pressed }) ?? offset
    }

    /// The first new picture of a rewind, and whether it's late because the recorder couldn't keep up.
    private static func arrival(_ looks: [Look], _ jumps: [Double], _ rewind: Moment, _ offset: Double, _ frame: Double) -> (at: Int, late: Bool)? {
        let shown = rewind.shown + offset, around = near(looks, shown, frame * 2.6)
        if let jump = comesUp(looks, jumps, around, shown, frame), jumps[jump] > 0.8 { return (jump, false) }
        let next = around.upperBound
        guard next > 0, next < looks.count, !looks[next].first, jumps[next] > 0.8, looks[next].time < shown + 0.6,
              looks[next - 1].time < shown - frame * 0.6, abs(looks[next - 1].time + frame / 2 - rewind.pressed - offset) <= frame * 1.6 else { return nil }
        return (next, true)
    }

    /// Whether the old picture froze long before the key was pressed, although a lot was moving. That happens with a menu
    /// open, but otherwise it's a sign of a wrong match, so it only decides between two that fit equally well.
    private static func frozeEarly(_ looks: [Look], _ jumps: [Double], _ rewind: Moment, _ offset: Double, _ frame: Double, at jump: Int) -> Bool {
        var last = jump - 1
        while last > 0, jumps[last] <= stillness(jumps, last, back: 8, ahead: 0) { last -= 1 }
        return last > 8 && looks[last].time < rewind.pressed + offset - frame * 3 && movement(jumps, last, 8, 0) > 0.5
    }

    /// How well the notes fit with this offset, or nil if they don't.
    private static func score(_ offset: Double, _ pairs: [(rewind: Moment, save: Moment?)], _ looks: [Look], _ jumps: [Double], _ frame: Double, strict: Bool = false) -> Double? {
        var total = 0.0, matched = 0, checked = 0, certain = 0, unseen = 0, late = 0
        for pair in pairs {
            let around = near(looks, pair.rewind.shown + offset, frame * 2.6)
            let arrived = arrival(looks, jumps, pair.rewind, offset, frame)
            if let arrived, arrived.late {
                // By now the picture has moved on from the saved one. But the old one froze right when the key was pressed,
                // and that says as much if something was moving.
                if pair.save != nil, movement(jumps, arrived.at - 1, 8, 0) > 0.5 { late += 1 }
                continue
            }
            guard let jump = arrived?.at ?? comesUp(looks, jumps, around, pair.rewind.shown + offset, frame) else { continue }
            guard let save = pair.save else { continue }
            // In a fast scene the first new picture can be a frame past the saved one, so a few on each side get a chance.
            let saved = near(looks, save.time + offset + frame * 1.5, frame * 5)
            let new = jump..<max(jump + 1, looks.partitioningIndex { $0.time > looks[jump].time + frame * 3.5 })
            guard let closest = saved.map({ i in new.map { looks[i].difference(looks[$0]) }.min()! }).min() else { continue }
            checked += 1
            // The new picture has to be much closer to the saved moment than to the frame it replaced. And around it,
            // the game stands still: on the old picture while rewinding, and on the new one while the key is held.
            // Without that, anything sudden that happens the same way in both takes would fit too.
            var steps: [Double] = []
            for i in looks.partitioningIndex({ $0.time > pair.rewind.pressed + offset + frame * 1.6 })..<looks.count {
                guard looks[i].time < pair.rewind.time + offset - frame * 1.6 else { break }
                if abs(looks[i].time - pair.rewind.shown - offset) > frame * 1.6 { steps.append(jumps[i]) }
            }
            let restless = steps.isEmpty ? 0 : steps.reduce(0, +) / Double(steps.count)
            let early = arrived != nil && frozeEarly(looks, jumps, pair.rewind, offset, frame, at: jump)
            let fit = max(0, 1 - closest / max(jumps[jump], 0.01)) * min(1, jumps[jump] / 2) / (1 + restless * 4) * (early ? 0.5 : 1)
            total += fit
            // Rewinding while nothing had moved looks like nothing at all, and says nothing either way.
            if jumps[jump] <= 0.8 && closest <= 0.8 { unseen += 1 }
            if jumps[jump] > 0.8 && closest < jumps[jump] * 0.5 && restless < jumps[jump] * 0.3 { matched += 1 }
            if !early && jumps[jump] > 2 && closest < jumps[jump] * 0.2 && restless < jumps[jump] * 0.05 { certain += 1 }
        }
// With no date to go by there are thousands of ways to line things up, and one lucky match means nothing.
        if strict && (certain < 3 || certain * 5 < checked * 4 || total < Double(checked) * 0.75) { return nil }
        matched += late
        return matched > 0 && matched * 3 >= (checked + late - unseen) * 2 ? (total + 0.5 * Double(late)) / Double(checked + late) + Double(matched) : nil
    }

    private static func near(_ looks: [Look], _ time: Double, _ reach: Double) -> Range<Int> {
        let from = looks.partitioningIndex { $0.time >= time - reach }
        return from..<max(from, looks.partitioningIndex { $0.time > time + reach })
    }

    /// Where the saved picture comes up: a jump right after the old picture stood still. In a fast scene every frame is
    /// a jump, but only this one comes out of a standstill.
    private static func comesUp(_ looks: [Look], _ jumps: [Double], _ around: Range<Int>, _ time: Double, _ frame: Double) -> Int? {
        guard let biggest = around.max(by: { jumps[$0] < jumps[$1] }) else { return nil }
        let sudden = around.filter { i in
            i > 0 && jumps[i] > jumps[biggest] * 0.3 && (looks[i].time - looks[i - 1].time > frame * 1.8 || jumps[i - 1] < jumps[i] * 0.2)
        }
        return sudden.min { abs(looks[$0].time - time) < abs(looks[$1].time - time) } ?? biggest
    }

    // MARK: Exactly which frames?

    /// `pieces` in video time.
    func exact(_ pieces: [Piece], progress: (Double) -> Void) throws -> [Keep] {
        let frame = recording.frameSeconds
        var keeps: [Keep] = [Keep(from: recording.start, to: recording.end, firstFrame: recording.start)]
        func arriving(_ rewind: Moment) -> (Double, Double) { (rewind.shown - 0.35, rewind.time + 1) }
        func leaving(_ save: Moment) -> (Double, Double) { (save.time - 0.6, save.time + 0.4) }
        looker.prepare(pieces.enumerated().flatMap { n, piece in piece.from.map { [arriving($0)] + (n > 0 ? pieces[n - 1].to.map { [leaving($0)] } ?? [] : []) } ?? [] })
        for (n, piece) in pieces.enumerated() {
            defer { progress(Double(n + 1) / Double(pieces.count)) }
            guard let rewind = piece.from else { continue }
            let after = try looker.looks(from: arriving(rewind).0, to: arriving(rewind).1)
            guard !after.isEmpty else { throw CutterError.failed("The recording has a gap at a rewind.") }

            // The frame where the saved picture comes up.
            // The old one stands still from the key press on, so whatever came up before that isn't it.
            let early = min(max(rewind.shown - frame * 2.6, rewind.pressed + frame * 1.5), rewind.shown - frame * 0.6)
            let around = after.partitioningIndex { $0.time >= early }..<after.partitioningIndex { $0.time > rewind.shown + 0.12 }
            let jumps = Finder.jumps(after)
            var up = Finder.comesUp(after, jumps, around, rewind.shown, frame) ?? 0
            if around.isEmpty || jumps[up] < 0.5 {
                // Nothing visibly changed, so the clock has to do.
                up = max(0, after.partitioningIndex { $0.time >= rewind.shown - frame / 2 } - (around.isEmpty ? 1 : 0))
                // Unless the recorder has no frames for a while because it couldn't keep up. Then the frame still up is
                // from the thrown away take, and the next one there is comes first.
                if around.isEmpty, up + 1 < after.count, after[up].time < rewind.shown - frame / 2, jumps[up + 1] >= 0.5 { up += 1 }
            }
            // While the key was held, the same picture stays up. The last of those frames is the sharpest.
            let lastHeld = after.lastIndex { $0.time <= rewind.time - frame * 1.5 } ?? up
            let held = rewind.time - rewind.shown > frame * 2.5
            let still = after[held ? max(up, lastHeld) : up]

            // The same moment, the first time around.
            var match: (looks: [Look], last: Int)?
            // Whether the first new picture is already past the saved one, so that it has to stay.
            var alreadyPast = false
            if let save = n > 0 ? pieces[n - 1].to : nil {
                let before = try looker.looks(from: leaving(save).0, to: leaving(save).1)
                guard !before.isEmpty else { throw CutterError.failed("The recording has a gap at a save.") }
                let steps = Finder.jumps(before)
                func runStart(_ i: Int) -> Int {
                    var i = i
                    while i > 0, steps[i] <= Finder.stillness(steps, i) || held && sharpens(i) { i -= 1 }
                    return i
                }
                /// A held picture gets sharper over a few frames, which isn't movement: it comes no closer to the saved one.
                func sharpens(_ i: Int) -> Bool {
                    before[i - 1].time > save.time - frame * 3
                        && before[i - 1].difference(still) - before[i].difference(still) <= Finder.stillness(steps, i)
                }
                let close = before.indices.filter { abs(before[$0].time - save.time) <= 0.25 }
                // While standing still every frame fits, and then the clock decides.
                func misfit(_ i: Int) -> Double { before[i].difference(still) + 0.012 * abs(before[i].time - save.time) / frame }
                let nearest = max(0, before.partitioningIndex { $0.time > save.time - frame / 2 } - 1)
                var last = close.min { misfit($0) < misfit($1) } ?? nearest
                if held {
                    last = runStart(last)
                } else if let pause = Finder.pause(before, steps, around: save.time, frame: frame) {
                    // Saving holds the picture for a few frames, and that shows wherever something moves. Without holding
                    // the key, the new picture may already be past the saved one, so it can't tell as well.
                    last = pause
                    let gap = before[pause].difference(after[up])
                    alreadyPast = gap > Finder.stillness(steps, pause) && (up + 1 >= after.count || gap > before[pause].difference(after[up + 1]) * 0.4)
                } else if before[last].difference(after[up]) > max(0.5, Finder.movement(steps, last, 8, 8) * 0.6) {
                    // Nothing looks like it, so it comes down to the clock.
                    last = runStart(nearest)
                    alreadyPast = true
                } else {
                    last = runStart(last)
                    // Closer to what comes later in the new take than to its first picture: that's a step too far.
                    let later = (up + 1..<max(up + 1, min(up + 4, after.count))).map { before[last].difference(after[$0]) }.min() ?? .infinity
                    if last > 0, later < before[last].difference(after[up]) * 0.6, Finder.moving(steps, last) {
                        last = runStart(last - 1)
                        alreadyPast = true
                    }
                }
                if let resumed = save.resumed, before[last].time > resumed - frame / 2 {
                    // The game was already going on again there, so that's a picture of the old take.
                    last = runStart(max(0, before.partitioningIndex { $0.time > resumed - frame / 2 } - 1))
                }
                let sharp = last > 0 && Finder.moving(steps, last)
                let shown = before[last].time
                if save.time - shown <= frame * (sharp ? 4 : 1.5) {
                    // One frame of the pause is enough, as the rest would look like a stutter.
                    keeps[keeps.count - 1].to = shown + frame
                } else {
                    // It was really standing still for a while before the save, and that belongs in the video.
                    last = max(last, before.partitioningIndex { $0.time > save.time - frame / 2 } - 1)
                    keeps[keeps.count - 1].to = max(before[last].time + frame, save.time - frame / 2)
                }
                match = (before, last)
            }

            // The first frame that moves again.
            let start = min(after.count - 1, after.partitioningIndex { $0.time > rewind.time })
            let stillness = Finder.stillness(jumps, start, back: 0, ahead: 12)
            var first = up
            if held {
                first = max(up, lastHeld)
                // Movement may start very gently. A small step that's followed by another small one isn't noise, but one
                // right before a big step is: the held picture getting its last bit of sharpness.
                let noise = jumps[max(up + 1, lastHeld - 12)..<max(up + 1, lastHeld)].sorted()
                let gentle = max(0.04, noise.isEmpty ? 0 : noise[noise.count / 2] * 3)
                if let starts = after.indices.first(where: {
                    abs(after[$0].time - rewind.time) <= frame * 1.6 && $0 > up && jumps[$0] > gentle
                        && (jumps[$0] > 0.25 || $0 + 1 >= after.count || jumps[$0 + 1] > gentle && jumps[$0 + 1] < jumps[$0] * 5)
                }) { first = starts }
                else { while first < after.count, after[first].difference(still) <= stillness { first += 1 } }
                let clear = first < after.count && after[first].time <= rewind.time + frame * 4 && Finder.moving(jumps, start, back: 0, ahead: 12)
                if !clear { first = min(first, after.partitioningIndex { $0.time >= rewind.time - frame / 4 }) }
            } else if !alreadyPast {
                // Without holding the key, the first new picture is either the saved one again or already the next. The
                // same moment filmed twice differs a little, but by much less than one frame of movement.
                if let match {
                    let steps = Finder.jumps(match.looks), i = match.last
                    let step = min(steps[i], i + 1 < steps.count ? steps[i + 1] : steps[i])
                    if match.looks[i].difference(after[up]) <= max(stillness, step * 0.4) { first += 1 }
                } else {
                    first += 1
                }
            }
            var keep: Keep
            if first < after.count && after[first].time <= rewind.time + frame * 4 {
                keep = Keep(from: after[first].time, to: recording.end, firstFrame: after[first].time)
            } else {
                // Nothing moved for a while after it, so the recorder had nothing to add. Its last frame is still up.
                let last = max(up, first - 1)
                // Never earlier than the new picture itself, or the thrown away take would flash up for a frame.
                keep = Keep(from: max(rewind.time, after[up].time), to: recording.end, firstFrame: after[last].time)
            }

            guard let match else {
                keeps[keeps.count - 1] = keep
                continue
            }
            let next = min(first, after.count - 1), before = match.looks
            var movement = [match.last > 0 ? before[match.last].difference(before[match.last - 1]) : 0]
            for i in next..<min(next + 3, after.count - 1) { movement.append(after[i + 1].difference(after[i])) }
            for i in max(1, match.last - 2)..<max(1, match.last) { movement.append(before[i].difference(before[i - 1])) }
            var jump = before[match.last].difference(after[next])
            // The recorder couldn't keep up and missed the first pictures of the new take. The game went on all the same,
            // so something has to fill that time. Both takes start out from the same moment, so mostly the thrown away one
            // gets closer to what comes next than a picture that just stays up.
            let since = held ? rewind.clock - frame * 0.4 : rewind.shown + frame * 0.25
            let earlier = after.indices.filter { after[$0].time > since + ($0 < up ? frame * 1.25 : 0) && after[$0].time < keep.from - frame / 2 }.map { after[$0].time }
            let late = (earlier.first ?? keep.from) - rewind.time
            if late > frame * 3, let save = pieces[n - 1].to {
                keep.soundFrom = rewind.time + frame * 2.5
                // Its own pause comes out later, like any other.
                let on = save.resumed ?? save.time, until = pace.time(pace.game(rewind.time, rewind.time + late), after: on)
                let old = try looker.looks(from: on, to: until)
                if let last = old.last(where: { $0.time < until - frame * 0.5 }), last.time > before[match.last].time + frame / 2, last.difference(after[next]) < jump {
                    keeps[keeps.count - 1].to = until
                    jump = last.difference(after[next])
                }
            }
            keep.earlier = earlier
            keep.seam = Seam(jump: jump, movement: movement.max() ?? 0)
            keeps.append(keep)
        }
        // Stopping the recording right after a rewind leaves nothing behind it.
        while keeps.count > 1, keeps.last!.to - keeps.last!.from < frame * 1.5 { keeps.removeLast() }
        return keeps
    }

    // MARK: Saves nobody went back to

    /// Copying the game takes a few frames, and the picture stands still for that long. The game's clock does too, so
    /// without those frames, nothing is left to see.
    func withoutPauses(_ keeps: [Keep], _ moments: [Moment]) throws -> [Keep] {
        let frame = recording.frameSeconds
        let pauses = moments.filter { save in
            save.kind == .save && keeps.contains { save.time > $0.from + frame * 2 && (save.resumed ?? .infinity) < $0.to - frame * 3 }
        }
        func window(_ save: Moment) -> (Double, Double) { (save.time - frame * 10, save.resumed! + frame * 10) }
        looker.prepare(pauses.map(window))
        var rest: [Keep] = []
        for keep in keeps {
            var now = keep
            for save in pauses where save.time > now.from + frame * 2 && save.resumed! < now.to - frame * 3 {
                let gone = save.resumed! - save.time
                let around = window(save)
                let looks = try looker.looks(from: around.0, to: around.1), steps = Finder.jumps(looks)
                let new = looks.indices.filter { $0 > 0 && steps[$0] > Finder.stillness(steps, $0) }
                // The two pictures that the pause is between: next to each other, but further apart than usual.
                let gaps = zip(new, new.dropFirst()).map { (last: looks[$0].time, next: looks[$1].time) }
                func shared(_ gap: (last: Double, next: Double)) -> Double { min(gap.next, save.resumed! + frame) - max(gap.last, save.time - frame) }
                var part = now
                if let pause = gaps.max(by: { shared($0) < shared($1) }), pause.next - pause.last > frame * 1.5, shared(pause) > 0,
                   pause.next - pause.last < gone + frame * 4, pause.last > now.from, pause.next < now.to {
                    part.to = pause.last + frame
                    now = Keep(from: pause.next, to: now.to, firstFrame: pause.next)
                } else {
                    // Nothing moves, so any of the frames will do.
                    let next = looks.first { $0.time >= save.resumed! - frame / 2 }?.time ?? save.resumed!
                    part.to = next - (gone > frame * 1.5 ? gone : 0)
                    now = Keep(from: next, to: now.to, firstFrame: looks.last { $0.time <= next }?.time ?? next)
                }
                rest.append(part)
            }
            rest.append(now)
        }
        for n in rest.indices.dropFirst() where rest[n].seam == nil { rest[n].seam = try seam(rest[n - 1], rest[n]) }
        return rest
    }

    // MARK: The game's clock

    /// Gives every piece its place in the new video, going by the game's clock instead of by counting frames. The two
    /// differ by a few milliseconds at every cut, and by more where the recorder missed something. That would add up,
    /// and the shaking hunger bar shows how long the game has really been running for. In slow motion that clock was slow
    /// too, so going by it is also what makes those parts as fast as they should be.
    func placed(_ keeps: [Keep], _ pieces: [Piece], _ moments: [Moment], _ menus: [Menu]) -> [Keep] {
        guard let first = keeps.first else { return keeps }
        let frame = recording.frameSeconds
        // Everything on the way through the final run that isn't in it, although the game's clock went on for it.
        var lost: [(at: Double, time: Double)] = []
        for (n, piece) in pieces.enumerated() {
            if n > 0, let rewind = piece.from, let save = pieces[n - 1].to {
                // Two steps, because what fills in for missing pictures comes from after the save.
                let on = save.resumed ?? save.time
                lost.append((on, pace.game(save.time, on)))
                lost.append((rewind.time, pace.game(on, rewind.clock)))
            }
            let from = piece.from?.time ?? -.infinity, to = piece.to?.time ?? .infinity
            for save in moments where save.kind == .save && save.time > from && save.time < to {
                if let resumed = save.resumed { lost.append((resumed, pace.game(save.time, resumed))) }
            }
            for menu in menus where menu.from >= from && menu.to <= to {
                // Older notes don't say how long it was, and then the pictures are the better clue.
                let cut = zip(keeps, keeps.dropFirst()).first { $1.from > menu.to - frame * 4 && $0.to < menu.to + frame * 4 }
                let seen = cut.map { $1.from - $0.to } ?? 0
                lost.append((menu.to, menu.still ?? (seen > 0 && abs(seen - menu.to + menu.from) < 1 ? seen : menu.to - menu.from)))
            }
        }
        func gone(_ keep: Keep) -> Double { lost.reduce(0) { $1.at <= keep.from + frame * 3 ? $0 + $1.time : $0 } }
        var placed = keeps, end = 0
        for (n, keep) in keeps.enumerated() {
            func place(_ time: Double) -> Double { pace.game(first.from, time) - gone(keep) + gone(first) }
            func slot(_ time: Double) -> Int { Int((place(time) / frame).rounded()) }
            // With time left to fill, a picture that seemed to be one too many isn't.
            if n > 0, let time = keep.earlier.first(where: { slot($0) >= end }) {
                placed[n].from = time
                placed[n].firstFrame = time
                if keep.soundFrom != keep.from { placed[n].soundFrom = keep.soundFrom }
            }
            placed[n].place = place(placed[n].from)
            end = slot(placed[n].from) + Int((pace.game(placed[n].from, keep.to) / frame).rounded())
        }
        return placed.flatMap(atOneSpeed)
    }

    /// Splits a piece wherever the game got slower or faster.
    private func atOneSpeed(_ keep: Keep) -> [Keep] {
        let frame = recording.frameSeconds
        var parts: [Keep] = [], now = keep
        now.speed = pace.speed(at: now.from)
        for change in pace.changes where change.at > now.from && change.at < now.to {
            // The first frame that comes after it.
            let at = now.from + ((change.at - now.from) / frame - 0.02).rounded(.up) * frame
            if at >= now.to - frame / 2 { break }
            if change.speed == now.speed { continue }
            var next = Keep(from: at, to: now.to, firstFrame: min(at, recording.onScreen(at + frame * 0.3)))
            next.place = now.place + pace.game(now.from, at)
            next.speed = change.speed
            // The sound isn't tied to whole frames.
            next.soundFrom = change.at
            now.to = at
            if at > now.from { parts.append(now) } else { (next.seam, next.soundFrom) = (now.seam, now.soundFrom) }
            now = next
        }
        return parts + [now]
    }

    // MARK: The saves menu

    /// Takes the saves menu out of what's kept. The world stands still while it's open, so the picture right after it
    /// carries on from the one right before it.
    func withoutMenus(_ keeps: [Keep], _ menus: [Menu], progress: (Double) -> Void) throws -> [Keep] {
        let least = recording.frameSeconds * 1.5
        // Closed and opened again right away: whatever was there in between is too short to be worth two cuts.
        var apart: [Menu] = []
        for menu in menus {
            if let last = apart.last, menu.from < last.to + least * 2 { apart[apart.count - 1].to = max(last.to, menu.to) } else { apart.append(menu) }
        }
        let menus = apart
        var rest: [Keep] = []
        for (n, keep) in keeps.enumerated() {
            var now = keep, closed = true
            // With the menu still open at the end, even a single picture of it is too much.
            for (m, menu) in menus.enumerated() where menu.from < now.to - (menu.to > now.to ? least / 5 : least) && menu.to > now.from + least {
                let before = menu.from > now.from + least, after = menu.to < now.to - least
                let next = m + 1 < menus.count ? menus[m + 1].from : .infinity
                let edges = try edges(of: menu, before: before, after: after, from: now.from, to: min(now.to, next))
                if before {
                    var part = now
                    part.to = min(max(edges.to, part.from), part.to)
                    rest.append(part)
                }
                closed = after
                guard after else { break }
                now.from = min(max(edges.from, now.from), now.to)
                now.firstFrame = edges.firstFrame
                now.seam = nil
            }
            if closed { rest.append(now) }
            progress(Double(n + 1) / Double(keeps.count))
        }
        rest.removeAll { $0.to - $0.from < least }
        if !rest.isEmpty { rest[0].seam = nil }
        for n in rest.indices.dropFirst() where rest[n].seam == nil || !keeps.contains(where: { $0.to == rest[n - 1].to }) {
            rest[n].seam = try seam(rest[n - 1], rest[n])
        }
        return rest
    }

    /// The last picture before the menu came up, and the first one after it was gone. `before` and `after` say which of
    /// the two there are, and nothing outside of `from` and `to` counts.
    private func edges(of menu: Menu, before: Bool, after: Bool, from: Double, to: Double) throws -> (to: Double, from: Double, firstFrame: Double) {
        let frame = recording.frameSeconds
        // The first time, the menu takes a moment to load, and until it's there the old picture stays up.
        let reach = min(0.6, max(frame * 2, (min(menu.to, recording.end) - max(menu.from, from)) * 0.75))
        let opening = before ? try looker.looks(from: max(from, menu.from - 0.35), to: min(menu.from + reach, recording.end)) : []
        let closing = after ? try looker.looks(from: max(from, menu.to - min(0.35, reach)), to: min(to, menu.to + 0.6)) : []
        let steps = [Finder.jumps(opening), Finder.jumps(closing)]
        // `up` is the first picture with the menu, `down` the first one without it.
        let up = opening.indices.filter { $0 > 0 && opening[$0].time > menu.from - frame * 3.5 }
        let down = closing.indices.filter { $0 > 0 && closing[$0].time > menu.to - frame * 3.5 && closing[$0].time < menu.to + 0.4 }
        // The menu itself stands still, which tells it from a scene so fast that every frame is a big jump. And with
        // nothing else to go by, the clock decides.
        func opens(_ i: Int, before end: Double = .infinity) -> Double {
            let still = opening.indices.filter { $0 > i && opening[$0].time < min(opening[i].time + frame * 3.5, end - frame / 2) }
            return steps[0][i] - still.reduce(0) { $0 + steps[0][$1] } - 0.01 * abs(opening[i].time - menu.from) / frame
        }
        func closes(_ i: Int, after start: Double) -> Double {
            let still = closing.indices.filter { $0 < i && closing[$0].time > max(closing[i].time - frame * 3.5, start + frame / 2) }
            return steps[1][i] - still.reduce(0) { $0 + steps[1][$1] } - 0.01 * abs(closing[i].time - menu.to) / frame
        }
        var best: (score: Double, up: Int?, down: Int?) = (0.5, nil, nil)
        if before && after {
            // Both are big jumps, and what's on either side of the menu is the same moment.
            for i in up {
                for j in down where opening[i].time < closing[j].time - frame / 2 {
                    let score = opens(i, before: closing[j].time) + closes(j, after: opening[i].time) - 1.2 * opening[i - 1].difference(closing[j])
                    if score > best.score { best = (score, i, j) }
                }
            }
        } else if before, let biggest = up.map({ opens($0) }).max(), biggest > best.score {
            // The run ends here, so losing a frame is fine, but the menu must never show.
            best.up = up.first { opens($0) > biggest * 0.3 || opening[$0].time > menu.from + frame / 2 && steps[0][$0] > biggest * 0.3 }
        } else if after, let first = down.first {
            // Nothing in a fast scene looks like the menu did, so it's whatever comes after the last picture that does.
            let open = closing[first - 1], away = closing[first...].map { $0.difference(open) }.sorted()
            if away[away.count / 2] > best.score { best.down = down.last { closing[$0].difference(open) > away[away.count / 2] / 2 && closing[$0 - 1].difference(open) <= away[away.count / 2] / 2 } }
            // Scrolling right before closing it looks like that too, but it still isn't gone then.
            if let i = best.down, closing[i].time < menu.to - frame,
               let later = down.last(where: { $0 > i && closing[$0].time < menu.to + frame * 2.5 && steps[1][$0] > away[away.count / 2] / 2 && steps[1][$0 - 1] < steps[1][$0] * 0.2 }) { best.down = later }
        }

        // If it can't be told, the clock has to do. Better a frame too few than a glimpse of the menu.
        var end = menu.from - frame / 4, start = menu.to + frame, firstFrame = start
        if let i = best.up {
            var last = i - 1
            // The old picture staying up while the menu loads would look like a stutter.
            let usual = Finder.movement(steps[0], max(0, opening.partitioningIndex { $0.time > menu.from - frame / 2 } - 1), 8, 0)
            while last > 0, opening[last].time > menu.from - frame / 2, steps[0][last] <= Finder.stillness(movement: usual) { last -= 1 }
            // If nothing moved for a while before that, the recorder may not have added a frame since.
            end = min(opening[last + 1].time, max(opening[last].time + frame, opening[last].time < menu.from - frame * 2.5 ? menu.from : 0))
        }
        if let j = best.down {
            start = closing[j].time
            firstFrame = start
        } else if after {
            firstFrame = closing.last { $0.time <= start }?.time ?? start
        }
        return (end, start, firstFrame)
    }

    /// How a cut between two pieces looks.
    private func seam(_ one: Keep, _ two: Keep) throws -> Seam {
        let frame = recording.frameSeconds
        let before = try looker.looks(from: max(one.from, one.to - frame * 3.5), to: one.to - frame * 0.4)
        let after = try looker.looks(from: two.firstFrame + frame * 0.1, to: min(two.to, two.from + frame * 3.5))
        guard let last = before.last, let first = after.first else { return Seam(jump: 0, movement: 0) }
        return Seam(jump: last.difference(first), movement: (Finder.jumps(before) + Finder.jumps(after)).max() ?? 0)
    }

    /// Where the picture stood still for a save, if it can be told: the first frame of a short pause in a moving scene.
    private static func pause(_ looks: [Look], _ steps: [Double], around time: Double, frame: Double) -> Int? {
        var best: (length: Double, at: Int)?
        for i in looks.indices where i > 0 && looks[i].time > time - frame * 2.3 && looks[i].time < time + frame * 0.8 {
            guard moving(steps, i), steps[i] > stillness(steps, i) else { continue }
            guard let end = looks.indices.first(where: { $0 > i && steps[$0] > stillness(steps, $0) }) else { continue }
            let length = looks[end].time - looks[i].time
            if length > frame * 1.6, length < frame * 7, length > best?.length ?? 0 { best = (length, i) }
        }
        return best?.at
    }

    /// How much the picture usually changes from one frame to the next around here.
    private static func movement(_ steps: [Double], _ i: Int, _ back: Int, _ ahead: Int) -> Double {
        let from = min(max(0, i - back), steps.count)
        let around = steps[from..<max(from, min(steps.count, i + ahead + 1))].sorted()
        return around.isEmpty ? 0 : around[around.count * 3 / 4]
    }

    /// Two frames closer than this show the same picture, and the rest is compression noise. There's more noise where
    /// there's more movement, and in a slow scene a real step is tiny.
    private static func stillness(_ steps: [Double], _ i: Int, back: Int = 8, ahead: Int = 8) -> Double {
        if ahead == 0 { return stillness(movement: movement(steps, i - 1, back - 1, 0)) }
        // Somebody who's barely moving may be about to run, so the calmer side counts.
        return stillness(movement: back == 0 ? movement(steps, i, 0, ahead) : min(movement(steps, i - 1, back - 1, 0), movement(steps, i + 1, 0, ahead - 1)))
    }

    private static func stillness(movement: Double) -> Double {
        min(max(0.5, movement * 0.1), max(0.04, movement * 0.3))
    }

    /// Whether enough moves here to tell a pause from the scene itself.
    private static func moving(_ steps: [Double], _ i: Int, back: Int = 8, ahead: Int = 8) -> Bool {
        movement(steps, i, back, ahead) > 0.15
    }
}

extension RandomAccessCollection where Index == Int {
    /// The first element for which `isAfter` holds, in a collection sorted so that all of those come last.
    func partitioningIndex(_ isAfter: (Element) -> Bool) -> Int {
        var low = startIndex, high = endIndex
        while low < high {
            let middle = (low + high) / 2
            if isAfter(self[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
