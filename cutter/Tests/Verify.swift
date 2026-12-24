import AVFoundation

/// Verify source folder: checks the cutter's video (out.mov) against the right answer, in three parts.
/// Cuts: did every cut land on the right frame, and if not, could anybody see the difference?
/// Frames: does the video hold exactly the recording's frames between those cuts, evenly spaced?
/// Sound: is the sound under each frame the game's own sound for that frame?
@main struct Verify {
    static func main() async throws {
        let a = CommandLine.arguments
        let folder = URL(fileURLWithPath: a[2])
        func json(_ name: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name))) as! [String: Any] }
        let answer = try json("expected.json"), report = try json("result.json")
        let games = answer["expected"] as! [Int], at = answer["at"] as! [Int], from = answer["from"] as! Double, seconds = answer["seconds"] as! Double, fps = answer["fps"] as! Int
        let f = Double(fps)
        let source = try await Recording.open(URL(fileURLWithPath: a[1])), recording = try await Recording.open(folder.appendingPathComponent("recording.mov"))
        let result = try await Recording.open(folder.appendingPathComponent("out.mov"))

        async let filmedLooks = Task.detached { try Looker(recording: recording).looks(from: 0, to: recording.end) }.value
        async let madeLooks = Task.detached { try Looker(recording: result).looks(from: 0, to: result.end) }.value
        let filmed = try await filmedLooks, made = try await madeLooks
        /// What was on screen in this frame of the recording. Recorders skip frames while nothing moves.
        func film(_ n: Int) -> Look { filmed[max(0, filmed.partitioningIndex { $0.time * f > Double(n) + 0.4 } - 1)] }

        // Cuts.
        var truth: [(Int, Int)] = [], start = at[0]
        for (x, y) in zip(at, at.dropFirst()) where y != x + 1 { truth.append((start, x + 1)); start = y }
        truth.append((start, at.last! + 1))
        let mine = (report["keeps"] as! [[String: Double]]).map { (Int(($0["from"]! * f).rounded()), Int(($0["to"]! * f).rounded())) }
        var off = 0, seen = 0.0, seenAt = 0
        if truth.count == mine.count {
            for (t, m) in zip(truth, mine) {
                for (x, y) in [(t.0, m.0), (t.1 - 1, m.1 - 1)] where x != y {
                    off += 1
                    let d = film(x).difference(film(y))
                    // A frame too many of a held picture is a stutter, even though it looks the same.
                    let stutter = abs(x - y) > 1 && d < 0.5 && (min(x, y)..<max(x, y)).contains { film($0 + 2).difference(film($0 + 1)) > 1 } ? 9.0 : d
                    if stutter > seen { seen = stutter; seenAt = x }
                }
            }
        }

        // Frames.
        var wrong = 0, uneven = 0, n = 0, worst = 0.0
        // Copied frames stay up for as long as in the recording, but always for a whole number of frames.
        for look in made where abs(look.time * f - (look.time * f).rounded()) > 0.03 { uneven += 1 }
        func shown(_ n: Int) -> Look { made[max(0, made.partitioningIndex { $0.time * f > Double(n) + 0.4 } - 1)] }
        let length = Int((result.end * f).rounded())
        for piece in mine {
            for i in piece.0..<piece.1 where n < length {
                let look = shown(n), here = look.difference(film(i))
                worst = max(worst, here)
                // The recorder's own times wobble, so a frame may come up one early or late when two are close together.
                if here > 0.8, [film(i - 1), film(i + 1)].contains(where: { look.difference($0) < here - 0.05 }) { wrong += 1 }
                n += 1
            }
        }

        // Sound, against the source. Only where the game was simply running, as the test's own pauses are cut dead.
        var game: [Int: Int] = [:]
        for (g, x) in zip(games, at) { game[x] = g }
        let sound = readSound(result.asset, result.audio[0], 0, result.end), original = readSound(source.asset, source.audio[0], from, seconds)
        let per = 48000 / fps * 2
        var quiet = 0.0, noise = 0.0, farthest = 0, k = 0
        for piece in mine {
            for x in piece.0..<piece.1 {
                defer { k += 1 }
                guard k % 9 == 0, let g = game[x], (x - 2...x + 2).allSatisfy({ game[$0] == g + ($0 - x) * 60 / fps }), (k + 1) * per < sound.count else { continue }
                var best = Double.infinity, level = 0.0, lagged = 0
                // A recorder's frames aren't quite on the beat, so a few milliseconds to either side are fine.
                for lag in stride(from: -240, through: 240, by: 2) {
                    var e = 0.0, s = 0.0
                    for i in 0..<per {
                        let o = g * 1600 + i + lag * 2
                        guard o >= 0 && o < original.count else { continue }
                        let p = Double(sound[k * per + i]), q = Double(original[o])
                        e += (p - q) * (p - q); s += q * q
                    }
                    if e < best { best = e; level = s; lagged = lag }
                }
                noise += best; quiet += level
                if level > 0.05 { farthest = max(farthest, abs(lagged)) }
            }
        }

        let cuts = truth.count != mine.count ? "WRONG RUN (\(mine.count) pieces, not \(truth.count))"
            : off == 0 ? "PERFECT" : seen < 0.5 ? "invisible (\(off) off, seen \(String(format: "%.2f", seen)))" : "VISIBLE (\(off) off, seen \(String(format: "%.2f", seen)) at \(seenAt))"
        let frames = wrong == 0 && uneven == 0 && length == n ? "all \(n) right" : "WRONG \(wrong) uneven \(uneven) count \(length)/\(n)"
        let flagged = (report["cuts"] as! [[String: Any]]).filter { !($0["clean"] as! Bool) }.count
        print("cuts \(truth.count - 1): \(cuts) | flagged \(flagged) | frames \(frames) (worst \(String(format: "%.2f", worst))) | sound off \(String(format: "%.1f%%", 100 * (noise / max(quiet, 1e-9)).squareRoot())), \(String(format: "%.1f", Double(farthest) / 48)) ms | took \(String(format: "%.1f", report["took"] as! Double)) s")
    }
}
