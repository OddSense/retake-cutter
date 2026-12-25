import Foundation

/// The new video in words: which part of the recording every clip is, and what was sped up. The version for all systems
/// writes exactly the same.
enum Transcript {
    /// Next to the video, and never over a file that's already there.
    static func save(_ result: Cutter.Result) throws -> URL {
        let folder = result.file.deletingLastPathComponent(), name = result.file.deletingPathExtension().lastPathComponent
        var file = folder.appendingPathComponent("\(name) Transcript.txt"), n = 2
        while FileManager.default.fileExists(atPath: file.path) {
            file = folder.appendingPathComponent("\(name) Transcript \(n).txt")
            n += 1
        }
        try text(result).write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private struct Stretch {
        /// In the new video, and in the recording.
        var at: Double, until: Double, from: Double, to: Double
        var speed = 1.0
        var cut = ""
    }

    static func text(_ result: Cutter.Result) -> String {
        var clips: [(whole: Stretch, fast: [Stretch])] = [], cuts = 0
        for (n, part) in result.parts.enumerated() {
            let keep = part.keep, until = n + 1 < result.parts.count ? result.parts[n + 1].at : result.length
            var now = Stretch(at: part.at, until: until, from: keep.from, to: keep.to)
            // Where only the speed changes, the clip goes on.
            if clips.isEmpty || keep.seam != nil {
                if let seam = keep.seam {
                    cuts += 1
                    now.cut = "Cut \(cuts): \(seam.looksClean ? "Clean" : "Worth a look")"
                }
                clips.append((now, []))
            } else {
                clips[clips.count - 1].whole.until = until
                clips[clips.count - 1].whole.to = keep.to
            }
            guard keep.speed != 1 else { continue }
            now.speed = keep.speed
            now.cut = ""
            clips[clips.count - 1].fast.append(now)
        }

        var rows = [["", "Video", "Recording", ""]]
        func add(_ name: String, _ s: Stretch) {
            rows.append([name, "\(clock(s.at)) to \(clock(s.until))", "\(clock(s.from)) to \(clock(s.to))", s.cut])
        }
        for (n, clip) in clips.enumerated() {
            add("Clip \(n + 1)", clip.whole)
            for fast in clip.fast { add("  Sped up \(times(fast.speed))", fast) }
        }
        let fast = clips.reduce(0) { $0 + $1.fast.count }
        var lines = ["Retake Cutter Transcript", "",
                     "Video      \(result.file.lastPathComponent)",
                     "Recording  \(result.recording.lastPathComponent)",
                     "Length     \(clock(result.length)) kept from \(clock(result.recorded))",
                     "Clips      \(clips.count)",
                     "Sped Up    \(fast == 0 ? "None" : fast == 1 ? "1 section" : "\(fast) sections")", ""]
        if result.startsLate { lines += ["Starts partway in, at a save from before the recording", ""] }
        let widths = (0..<3).map { column in rows.map { $0[column].count }.max()! + 3 }
        for row in rows {
            var line = zip(row, widths).map { $0.padding(toLength: $1, withPad: " ", startingAt: 0) }.joined() + row[3]
            while line.last == " " { line.removeLast() }
            lines.append(line)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// How many times faster it plays than it was recorded, like 2x or 6.67x.
    private static func times(_ speed: Double) -> String {
        let n = hundredths(1 / speed), rest = n % 100
        return "\(n / 100)" + (rest == 0 ? "" : rest % 10 == 0 ? ".\(rest / 10)" : String(format: ".%02d", rest)) + "x"
    }

    private static func clock(_ time: Double) -> String {
        let n = hundredths(max(time, 0)), s = n / 100
        return (s >= 3600 ? String(format: "%d:%02d", s / 3600, s / 60 % 60) : "\(s / 60)") + String(format: ":%02d.%02d", s % 60, n % 100)
    }

    /// A bit more than half counts as half, or the tiniest rounding error would make the two versions differ.
    private static func hundredths(_ value: Double) -> Int { Int((value * 100 + 0.500001).rounded(.down)) }
}
