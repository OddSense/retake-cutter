import Foundation

/// The new video in words: where every cut is, and what was sped up. The version for all systems writes exactly the same.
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

    /// All times are in the new video. What's sped up goes under the cut it comes after.
    static func text(_ result: Cutter.Result) -> String {
        var lines: [String] = [], cuts = 0, fast: Double?
        for (n, part) in result.parts.enumerated() {
            if part.keep.seam != nil {
                cuts += 1
                lines.append("Cut \(cuts) - \(clock(part.at))")
            }
            guard part.keep.speed != 1 else { continue }
            let from = fast ?? part.at, next = n + 1 < result.parts.count ? result.parts[n + 1] : nil
            // Only how fast it is changes there, so it's still the same section.
            fast = next.map { $0.keep.seam == nil && $0.keep.speed != 1 } == true ? from : nil
            guard fast == nil else { continue }
            lines.append((cuts == 0 ? "" : "     ") + "Sped-up - \(clock(from)) - \(clock(next?.at ?? result.length))")
        }
        return (lines.isEmpty ? ["No cuts"] : lines).joined(separator: "\n") + "\n"
    }

    /// The time a video player shows there. A picture exactly on a second can be stored as a hair less.
    private static func clock(_ time: Double) -> String {
        let s = Int(max(time, 0) + 0.002)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
