import Foundation

/// The whole job, start to finish.
struct Cutter {
    struct Cut {
        /// Where it is in the new video, in seconds.
        let time: Double
        let clean: Bool
        let seam: Seam
    }

    struct Result {
        let recording: URL, file: URL
        let length: Double, recorded: Double
        let cuts: [Cut]
        /// The run goes back to a save from before the recording, so it starts partway in.
        let startsLate: Bool
        let keeps: [Keep]
        /// What really made it into the video, and where each one starts in there, in seconds.
        let parts: [(keep: Keep, at: Double)]
        /// The shared clock's time at the recording's zero.
        let start: Double
    }

    enum Step { case searching, matching, writing }

    var folders: [URL] = Takes.folders()
    var output: URL?
    /// Only find the cuts, for testing.
    var planOnly = false

    func run(_ file: URL, progress: @escaping (Step, Double) -> Void) async throws -> Result {
        progress(.searching, 0)
        let notes = Takes.load(folders), moments = notes.moments
        guard moments.contains(where: { $0.kind == .rewind }) || !notes.turns.isEmpty else { throw CutterError.noTakes }
        let recording = try await Recording.open(file)
        let finder = Finder(recording)
        let start = try await finder.findStart(moments, notes.turns) { progress(.searching, $0) }
        finder.pace = notes.pace.moved(by: -start)

        progress(.matching, 0)
        let pieces = Takes.cleanRun(moments.map { $0.moved(by: -start) }, length: recording.end)
        let run = try finder.exact(pieces) { progress(.matching, $0 * 0.7) }
        let here = moments.map { $0.moved(by: -start) }, menus = notes.menus.map { $0.moved(by: -start) }
        let still = try finder.withoutPauses(run, here)
        let keeps = finder.placed(try finder.withoutMenus(still, menus) { progress(.matching, 0.7 + $0 * 0.3) }, pieces, here, menus)

        progress(.writing, 0)
        let joiner = Joiner(recording, keeps)
        var result = output ?? Cutter.freeName(for: file)
        if !planOnly {
            // Built out of sight on the same disk, so a video next to the recording is always a finished one.
            let files = FileManager.default
            let workshop = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: file, create: true)
            defer { try? files.removeItem(at: workshop) }
            let draft = workshop.appendingPathComponent(result.lastPathComponent)
            try await joiner.write(to: draft) { progress(.writing, $0) }
            if output == nil { result = Cutter.freeName(for: file) }
            try files.moveItem(at: draft, to: result)
        }

        let cuts = joiner.starts.compactMap { keep, time in keep.seam.map { Cut(time: time, clean: $0.looksClean, seam: $0) } }
        return Result(recording: file, file: result, length: joiner.length, recorded: recording.end - recording.start, cuts: cuts,
                      startsLate: pieces.first?.from != nil, keeps: keeps, parts: joiner.starts.map { (keep: $0, at: $1) }, start: start)
    }

    /// Next to the recording, and never over a file that's already there.
    static func freeName(for file: URL) -> URL {
        let folder = file.deletingLastPathComponent(), name = file.deletingPathExtension().lastPathComponent
        let type = file.pathExtension.lowercased() == "mov" ? "mov" : "mp4"
        var n = 1
        while true {
            let url = folder.appendingPathComponent("\(name) (clean\(n == 1 ? "" : " \(n)")).\(type)")
            if !FileManager.default.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }
}
