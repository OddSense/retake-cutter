import AVFoundation

/// Start folder all: the search through a whole recording, for files whose dates say nothing. Leaves out every date on
/// purpose. `all` holds many recordings: with everybody's
/// notes it has to find its own, and with everybody else's it has to say no.
@main struct Start {
    static func main() async throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1]), other = URL(fileURLWithPath: CommandLine.arguments[2])
        let recording = try await Recording.open(folder.appendingPathComponent("recording.mov")), finder = Finder(recording)
        func notes(_ f: URL) -> [Moment] { Takes.load([f.appendingPathComponent("notes")]).moments }
        let looks = try Looker(recording: recording).looks(from: 0, to: recording.end, grid: Looker.coarse)
        let known = try? await finder.findStart(notes(folder), []) { _ in }
        let everybody = try FileManager.default.contentsOfDirectory(at: other, includingPropertiesForKeys: nil).filter { $0.lastPathComponent != folder.lastPathComponent }
        let others = everybody.flatMap(notes).sorted { $0.time < $1.time }
        let blind = Finder.searchEverything((others + notes(folder)).sorted { $0.time < $1.time }, looks, frame: recording.frameSeconds, length: recording.end)
        let wrong = Finder.searchEverything(others, looks, frame: recording.frameSeconds, length: recording.end)
        let off = known.flatMap { k in blind.map { ($0 - k) / recording.frameSeconds } }
        print(folder.lastPathComponent, known == nil ? "NOT FOUND BY DATE" : "found", off.map { abs($0) < 1.2 ? "same without dates" : "WITHOUT DATES \($0) FRAMES OFF" } ?? "NOT FOUND WITHOUT DATES", wrong == nil ? "refuses others" : "TAKES OTHER NOTES")
    }
}
