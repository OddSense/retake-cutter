import AVFoundation

/// Cuts folder [-v]: only checks where the cuts landed. Fast enough to run on many recordings.
@main struct Cuts {
    static func main() async throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1]), loud = CommandLine.arguments.count > 2
        func json(_ name: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name))) as! [String: Any] }
        guard let answer = try? json("expected.json"), let report = try? json("result.json") else { print(folder.lastPathComponent, "FAILED", (try? String(contentsOf: folder.appendingPathComponent("result.json"), encoding: .utf8)) ?? ""); return }
        let clock = answer["clock"] as! [Double], holes = answer["holes"] as! [Double]
        let at = answer["at"] as! [Int], f = Double(answer["fps"] as! Int)
        let recording = try await Recording.open(folder.appendingPathComponent("recording.mov"))
        var truth: [(Int, Int)] = [], start = at[0]
        for (x, y) in zip(at, at.dropFirst()) where y != x + 1 { truth.append((start, x + 1)); start = y }
        truth.append((start, at.last! + 1))
        var mine = (report["keeps"] as! [[String: Double]]).map { (Int(($0["from"]! * f).rounded()), Int(($0["to"]! * f).rounded())) }
        // Split where the game's speed changes, which isn't a cut.
        for i in mine.indices.dropFirst().reversed() where mine[i].0 == mine[i - 1].1 { mine[i - 1].1 = mine[i].1; mine.remove(at: i) }
        // Only there to fill in for what the recorder missed, out of the thrown away take.
        if !holes.isEmpty { mine.removeAll { piece in !truth.contains { piece.0 < $0.1 && piece.1 > $0.0 } } }
        let flagged = (report["cuts"] as! [[String: Any]]).filter { !($0["clean"] as! Bool) }.count
        guard truth.count == mine.count else { print(folder.lastPathComponent, "WRONG RUN", mine.count, "pieces, not", truth.count); return }
        // In slow motion many frames in a row can be the right one, and Verify checks those by the game's clock.
        if !(answer["film"] as? [Double] ?? []).isEmpty { print(folder.lastPathComponent, truth.count - 1, "cuts, with slow motion"); return }
        var lines: [String] = [], off = 0, bad = 0
        for (k, (t, m)) in zip(truth, mine).enumerated() {
            // Leaving a moment out of one take and keeping it from the other comes out the same.
            func swapped(_ e: Int, _ s: Int) throws -> Bool {
                guard e >= 0, s < truth.count, mine[e].1 - truth[e].1 == mine[s].0 - truth[s].0, mine[e].1 != truth[e].1 else { return false }
                let one = try Looker(recording: recording).looks(from: (Double(mine[e].1) - 1.1) / f, to: (Double(mine[e].1) - 0.3) / f)
                let two = try Looker(recording: recording).looks(from: (Double(mine[s].0) - 1.1) / f, to: (Double(mine[s].0) - 0.3) / f)
                guard let a = one.last, let b = two.last else { return false }
                return a.difference(b) < 1
            }
            // What the recorder missed gets filled in with the thrown away take, and that's no mistake.
            let end = clock[at.firstIndex(of: t.1 - 1)!], fill = holes.filter { $0 > end && k + 1 < truth.count && $0 < clock[at.firstIndex(of: truth[k + 1].0)!] }.count
            let filled = fill > 0 && m.1 > t.1 && m.1 <= t.1 + fill + 1
            let same = [try swapped(k - 1, k), try swapped(k, k + 1)]
            for (x, y, side) in [(t.0, m.0, "start"), (t.1 - 1, m.1 - 1, "end")] where x != y && !same[side == "start" ? 0 : 1] && !(side == "end" && filled) {
                let looks = try Looker(recording: recording).looks(from: (Double(min(x, y)) - 9.5) / f, to: (Double(max(x, y)) + 9.5) / f)
                func film(_ n: Int) -> Look { looks[max(0, looks.partitioningIndex { $0.time * f > Double(n) + 0.4 } - 1)] }
                off += 1
                let gap = film(x).difference(film(y))
                let around = (min(x, y) - 6...max(x, y) + 6).map { film($0).difference(film($0 - 1)) }.sorted()
                let usual = around[around.count * 3 / 4]
                // Skipped: something is missing. Stutter: a held picture stays up for too long in a moving scene.
                let extra = side == "end" ? y - x : x - y
                let stutter = gap < max(0.5, usual * 0.1) && extra > 0 && usual > 1
                // The footage itself repeats a frame now and then. Leaving out a repeat of the saved picture is no loss.
                var repeats = false
                if side == "start", y == x + 1, k > 0 {
                    let saved = try Looker(recording: recording).looks(from: (Double(truth[k - 1].1) - 1.1) / f, to: (Double(truth[k - 1].1) - 0.3) / f)
                    repeats = saved.last.map { $0.difference(film(x)) < max(0.5, usual * 0.15) } ?? false
                }
                let visible = !repeats && gap >= 0.5 && gap > usual * 0.3 || !repeats && stutter
                if visible { bad += 1 }
                lines.append("   piece \(k) \(side): \(x) but cut at \(y), \(extra > 0 ? "\(extra) too many" : "\(-extra) missing"), seen \(String(format: "%.2f", gap)), movement \(String(format: "%.2f", usual))\(visible ? "  <-- VISIBLE" : "")")
                if loud { for l in looks.indices.dropFirst() { lines.append(String(format: "        %7.2f step %.3f", looks[l].time * f, looks[l].difference(looks[l - 1]))) } }
            }
        }
        print(folder.lastPathComponent, truth.count - 1, "cuts:", bad > 0 ? "\(bad) VISIBLE" : off > 0 ? "ok, \(off) invisible" : "perfect", flagged > 0 ? "flagged \(flagged)" : "")
        if off > 0 { print(lines.joined(separator: "\n")) }
    }
}
