import Foundation

/// The same job without a window, for testing: `RetakeCutter --cut recording.mov [--notes folder] [--output file] [--transcript]`.
enum CommandLineMode {
    static func run(_ arguments: [String]) -> Never {
        func value(_ name: String) -> String? {
            arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        var cutter = Cutter()
        if let notes = value("--notes") { cutter.folders = [URL(fileURLWithPath: notes)] }
        if let output = value("--output") { cutter.output = URL(fileURLWithPath: output) }
        cutter.planOnly = arguments.contains("--plan")
        let file = URL(fileURLWithPath: value("--cut") ?? "")
        Task {
            do {
                let began = Date()
                let result = try await cutter.run(file) { _, _ in }
                let keeps = result.keeps.map { ["from": $0.from, "to": $0.to, "speed": $0.speed, "place": $0.place] }
                let cuts: [[String: Any]] = result.cuts.map { ["time": $0.time, "clean": $0.clean, "jump": $0.seam.jump, "movement": $0.seam.movement] }
                var summary: [String: Any] = ["file": result.file.path, "length": result.length, "recorded": result.recorded, "keeps": keeps,
                                              "cuts": cuts, "startsLate": result.startsLate, "start": result.start, "took": Date().timeIntervalSince(began)]
                if arguments.contains("--transcript") { summary["transcript"] = try Transcript.save(result).path }
                print(String(decoding: try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys]), as: UTF8.self))
                exit(0)
            } catch {
                print("error: \(error.localizedDescription)")
                exit(1)
            }
        }
        dispatchMain()
    }
}
