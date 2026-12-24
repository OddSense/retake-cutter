import Foundation

/// Plays thousands of random sessions with nothing but numbers: every second gets a number, a save copies the list so
/// far, a rewind puts it back. What's in the list at the end is the clean run, and `cleanRun` has to find the same one.
@main struct Runs {
    static func main() {
        var wrong = 0, deepest = 0
        for _ in 0..<200_000 {
            var list: [Int] = [], moments: [Moment] = [], saves: [(String, [Int])] = [], clock = 0
            for _ in 0..<Int.random(in: 1...40) {
                switch Int.random(in: 0..<5) {
                case 0, 1:
                    for _ in 0..<Int.random(in: 1...5) { list.append(clock); clock += 1 }
                case 2:
                    let name = "s\(saves.count)"
                    // Between two numbers, right after the last one.
                    moments.append(Moment(kind: .save, save: name, number: 0, time: Double(clock) - 0.4, shown: 0, pressed: 0, clock: 0))
                    saves.append((name, list))
                    list.append(clock); clock += 1
                default:
                    guard let save = Bool.random() ? saves.last : saves.randomElement() else { continue }
                    clock += Int.random(in: 1...3)
                    moments.append(Moment(kind: .rewind, save: save.0, number: 0, time: Double(clock) - 0.6, shown: 0, pressed: 0, clock: 0))
                    list = save.1
                    list.append(clock); clock += 1
                }
            }
            let pieces = Takes.cleanRun(moments, length: Double(clock))
            deepest = max(deepest, pieces.count)
            let found = (0..<clock).filter { n in pieces.contains { Double(n) > ($0.from?.time ?? -1) && Double(n) < ($0.to?.time ?? .infinity) } }
            // Pieces have to come in order too, or the video would jump around.
            let ordered = zip(pieces, pieces.dropFirst()).allSatisfy { $0.to != nil && $1.from != nil && $0.to!.time < $1.from!.time }
            if found != list.filter({ $0 < clock }) || !ordered { wrong += 1 }
        }
        print("200000 sessions, up to \(deepest - 1) cuts in one, \(wrong) wrong")
        for (name, want) in [("2026-12-22 16-15-38.mov", "2026-12-22 16:15:38"), ("Screen Recording 2026-12-22 at 4.15.38\u{202F}PM.mov", "2026-12-22 16:15:38"),
                             ("Screen Recording 2026-12-22 at 12.05.09 AM.mov", "2026-12-22 00:05:09"), ("Replay 2026-01-02_03-04-05.mp4", "2026-01-02 03:04:05"), ("clip.mov", "none")] {
            let format = DateFormatter(); format.dateFormat = "yyyy-MM-dd HH:mm:ss"
            let got = Finder.date(inName: name).map(format.string) ?? "none"
            print(got == want ? "ok" : "WRONG \(got)", name)
        }
    }
}
