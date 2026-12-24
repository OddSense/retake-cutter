import AVFoundation

/// Verify source folder: checks the cutter's video (out.mov) against the right answer, in three parts.
/// Cuts: did every cut land on the right frame, and if not, could anybody see the difference?
/// Clock: does every frame of the video show what the game showed at that time by its own clock, from start to end? A
/// jolt cracker finds any cut that makes it drift.
/// Sound: is the sound under each frame the game's own sound for that time?
@main struct Verify {
    static func main() async throws {
        let a = CommandLine.arguments
        let folder = URL(fileURLWithPath: a[2])
        func json(_ name: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name))) as! [String: Any] }
        let answer = try json("expected.json"), report = try json("result.json")
        let clock = answer["clock"] as! [Double], played = answer["sound"] as! [Double], holes = answer["holes"] as! [Double]
        let games = answer["expected"] as! [Int], at = answer["at"] as! [Int], from = answer["from"] as! Double, seconds = answer["seconds"] as! Double, fps = answer["fps"] as! Int
        let f = Double(fps)
        let source = try await Recording.open(URL(fileURLWithPath: a[1])), recording = try await Recording.open(folder.appendingPathComponent("recording.mov"))
        let result = try await Recording.open(folder.appendingPathComponent("out.mov"))

        async let filmedLooks = Task.detached { try Looker(recording: recording).looks(from: 0, to: recording.end) }.value
        async let madeLooks = Task.detached { try Looker(recording: result).looks(from: 0, to: result.end) }.value
        let filmed = try await filmedLooks, made = try await madeLooks
        /// What was on screen in this frame of the recording. Recorders skip frames while nothing moves.
        func picture(_ n: Int) -> Look { filmed[max(0, filmed.partitioningIndex { $0.time * f > Double(n) + 0.4 } - 1)] }

        // Cuts.
        var truth: [(Int, Int)] = [], start = at[0]
        for (x, y) in zip(at, at.dropFirst()) where y != x + 1 { truth.append((start, x + 1)); start = y }
        truth.append((start, at.last! + 1))
        var mine = (report["keeps"] as! [[String: Double]]).map { (Int(($0["from"]! * f).rounded()), Int(($0["to"]! * f).rounded())) }
        // Split where the game's speed changes, which isn't a cut.
        for i in mine.indices.dropFirst().reversed() where mine[i].0 == mine[i - 1].1 { mine[i - 1].1 = mine[i].1; mine.remove(at: i) }
        // Only there to fill in for what the recorder missed, out of the thrown away take.
        if !holes.isEmpty { mine.removeAll { piece in !truth.contains { piece.0 < $0.1 && piece.1 > $0.0 } } }
        var off = 0, seen = 0.0, seenAt = 0
        if truth.count == mine.count {
            for (k, (t, m)) in zip(truth, mine).enumerated() {
                // What the recorder missed gets filled in with the thrown away take, and that's no mistake.
                let end = clock[at.firstIndex(of: t.1 - 1)!], fill = holes.filter { $0 > end && k + 1 < truth.count && $0 < clock[at.firstIndex(of: truth[k + 1].0)!] }.count
                for (x, y) in [(t.0, m.0), (t.1 - 1, m.1 - 1)] where x != y && !(x == t.1 - 1 && fill > 0 && y > x && y <= x + fill + 1) {
                    off += 1
                    let d = picture(x).difference(picture(y))
                    // A frame too many of a held picture is a stutter, even though it looks the same.
                    let stutter = abs(x - y) > 1 && d < 0.5 && (min(x, y)..<max(x, y)).contains { picture($0 + 2).difference(picture($0 + 1)) > 1 } ? 9.0 : d
                    if stutter > seen { seen = stutter; seenAt = x }
                }
            }
        }

        // With slow motion, many frames in a row can be the right one. What counts is that both ends of every piece are
        // where the game's clock says.
        let film = answer["film"] as? [Double] ?? []
        var drifted = 0.0
        if !film.isEmpty, truth.count == mine.count {
            let keeps = report["keeps"] as! [[String: Double]]
            for keep in keeps {
                let from = keep["from"]! * f, to = keep["to"]! * f, first = Int(from.rounded()), last = max(first, Int((to - 0.02).rounded(.up)) - 1)
                for n in [first, last] {
                    let place = keep["place"]! * f + (Double(n) - from) * keep["speed"]!
                    if !truth.contains(where: { n >= $0.0 - 1 && n < $0.1 + 25 }) || n >= film.count { drifted = 99; continue }
                    drifted = max(drifted, abs(film[n] - clock[0] - place))
                }
            }
            (off, seen, seenAt) = drifted <= 1.05 ? (0, 0, 0) : (1, 99, 0)
        }

        // Clock.
        var wrong = 0, uneven = 0, checked = 0, worst = 0.0, worstAt = 0, drift = 0
        // Copied frames stay up for as long as in the recording, but always for a whole number of frames.
        for look in made where abs(look.time * f - (look.time * f).rounded()) > 0.03 { uneven += 1 }
        func shown(_ n: Int) -> Look { made[max(0, made.partitioningIndex { $0.time * f > Double(n) + 0.4 } - 1)] }
        let length = Int((result.end * f).rounded()), all = Int((clock.last! - clock[0] + (film.isEmpty ? 1 : min(1, clock.last! - clock[clock.count - 2]))).rounded())
        for n in 0..<min(length, all) {
            let now = clock[0] + Double(n)
            if holes.contains(where: { abs($0 - now) < 2 }) { continue }
            let look = shown(n), near = max(0, clock.partitioningIndex { $0 >= now - 12 })
            var right = Double.infinity, best = Double.infinity, off = 0
            for k in near..<clock.count {
                if clock[k] > now + 12 { break }
                let d = look.difference(picture(at[k]))
                // One early or late is what rounding to whole frames does. It just may never add up.
                if abs(clock[k] - now) < 1.6 { right = min(right, d) }
                if d < best { best = d; off = Int((clock[k] - now).rounded()) }
            }
            checked += 1
            if right > worst { (worst, worstAt) = (right, n) }
            if right > 0.8 && best < right - 0.05 { wrong += 1; if abs(off) > abs(drift) { drift = off } }
        }

        // Sound, against the source. Only where the game was simply running, as the test's own pauses are cut dead.
        let sound = readSound(result.asset, result.audio[0], 0, result.end), original = readSound(source.asset, source.audio[0], from, seconds)
        let per = 48000 / fps * 2
        var quiet = 0.0, noise = 0.0, slowQuiet = 0.0, slowNoise = 0.0, farthest = 0
        // The first hundredth of a second after a cut is a blend of both takes.
        let blends = zip(at, at.dropFirst()).enumerated().filter { $1.1 != $1.0 + 1 }.map { clock[$0.offset + 1] }
        for n in stride(from: 0, to: min(length, all), by: 9) where (n + 1) * per < sound.count && !blends.contains(where: { abs($0 - clock[0] - Double(n)) < 2 }) {
            let now = clock[0] + Double(n), k = clock.partitioningIndex { $0 >= now - 0.5 }
            guard k > 2, k + 3 < clock.count, (k - 2...k + 3).allSatisfy({ abs(clock[$0] - now) < 4.5 && at[$0] == at[$0 - 1] + 1 && abs(played[$0] - played[$0 - 1] - (clock[$0] - clock[$0 - 1]) * Double(60 / fps)) < 0.01 }) else { continue }
            // The faster sound has to go in slow motion, the more has to come out right again.
            let slow = clock[k] - clock[k - 1] < 0.99
            let place = Int(((played[k] + (now - clock[k]) * Double(60 / fps)) * 800).rounded())
            var best = Double.infinity, level = 0.0, lagged = 0
            // Anything within a few milliseconds sounds the same. In slow motion it's as far off as the app's idea of when
            // the recording started, which can't be known any better than the frames allow.
            for lag in stride(from: slow ? -480 : -240, through: slow ? 480 : 240, by: 2) {
                var e = 0.0, s = 0.0
                for i in 0..<per {
                    let o = (place + lag) * 2 + i
                    guard o >= 0 && o < original.count else { continue }
                    let p = Double(sound[n * per + i]), q = Double(original[o])
                    e += (p - q) * (p - q); s += q * q
                }
                if e < best { best = e; level = s; lagged = lag }
            }
            noise += best; quiet += level
            if slow { slowNoise += best; slowQuiet += level }
            if level > 0.05 { farthest = max(farthest, abs(lagged)) }
        }

        let cuts = truth.count != mine.count ? "WRONG RUN (\(mine.count) pieces, not \(truth.count))"
            : off == 0 ? "PERFECT" : seen < 0.5 ? "invisible (\(off) off, seen \(String(format: "%.2f", seen)))" : "VISIBLE (\(off) off, seen \(String(format: "%.2f", seen)) at \(seenAt))"
        let frames = wrong == 0 && uneven == 0 && abs(length - all) <= 1 ? "all \(checked) on time" : "WRONG \(wrong), up to \(drift) off, uneven \(uneven), count \(length)/\(all)"
        let flagged = (report["cuts"] as! [[String: Any]]).filter { !($0["clean"] as! Bool) }.count
        let begun = (answer["start"] as? Double).flatMap { right in (report["start"] as? Double).map { String(format: "start %+.1f ms, ends %.2f off | ", ($0 - right) * 1000, drifted) } } ?? ""
        print("cuts \(truth.count - 1): \(cuts) | \(film.isEmpty ? "" : begun) flagged \(flagged) | clock: \(frames) (worst \(String(format: "%.2f", worst)) at \(worstAt)) | sound off \(String(format: "%.1f%%", 100 * (noise / max(quiet, 1e-9)).squareRoot())), \(String(format: "%.1f", Double(farthest) / 48)) ms\(slowQuiet > 0 ? String(format: ", slow %.1f%%", 100 * (slowNoise / slowQuiet).squareRoot()) : "") | took \(String(format: "%.1f", report["took"] as! Double)) s")
    }
}
