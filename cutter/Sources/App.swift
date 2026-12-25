import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable
final class Job {
    enum State {
        case idle
        case working(String, Double)
        case done(Cutter.Result)
        case failed(String)
    }

    private(set) var state = State.idle

    var busy: Bool { if case .working = state { true } else { false } }

    func start(_ file: URL) {
        guard !busy else { return }
        state = .working("Finding the rewinds", 0)
        // A long recording takes minutes, and the Mac shouldn't doze off or slow the app down during that.
        let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Making a video")
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try await Cutter().run(file) { step, part in
                        Task { @MainActor in self.show(step, part) }
                    }
                }.value
                state = .done(result)
            } catch {
                state = .failed(error.localizedDescription)
            }
            ProcessInfo.processInfo.endActivity(awake)
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    private func show(_ step: Cutter.Step, _ part: Double) {
        guard busy else { return }
        state = switch step {
        case .searching: .working("Finding the rewinds", part * 0.15)
        case .matching: .working("Matching the cuts", 0.15 + part * 0.1)
        case .writing: .working("Making the video", 0.25 + part * 0.75)
        }
    }
}

struct CutterView: View {
    let job: Job
    @State private var over = false

    var body: some View {
        VStack(spacing: 16) {
            switch job.state {
            case .idle:
                Text("Drop a recording here").font(.title2.weight(.semibold))
                Button("Choose…", action: choose)
            case .working(let step, let part):
                Text(step).font(.title2.weight(.semibold))
                ProgressView(value: part).frame(width: 260)
            case .done(let result):
                DoneView(result: result)
                Button("Choose Another…", action: choose).buttonStyle(.link)
            case .failed(let why):
                Text(why).font(.title3).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button("Choose Another…", action: choose)
            }
        }
        .padding(28)
        .frame(width: 440, height: 380)
        .background {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(over ? Color.accentColor : .secondary.opacity(0.35), style: StrokeStyle(lineWidth: 2, dash: outlined ? [7, 6] : []))
                .opacity(outlined || over ? 1 : 0)
                .padding(16)
        }
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { files, _ in
            guard let file = files.first, !job.busy else { return false }
            job.start(file)
            return true
        } isTargeted: { over = $0 && !job.busy }
    }

    private var outlined: Bool { if case .idle = job.state { true } else { false } }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        if panel.runModal() == .OK, let file = panel.url { job.start(file) }
    }
}

struct DoneView: View {
    let result: Cutter.Result
    @State private var transcript: URL?

    var body: some View {
        VStack(spacing: 4) {
            Text("Clean run ready").font(.title2.weight(.semibold))
            Text("\(clock(result.length)) kept from \(clock(result.recorded))").foregroundStyle(.secondary)
        }
        if result.startsLate {
            Text("Starts partway in, at a save from before the recording").font(.callout).foregroundStyle(.orange)
        }
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(result.cuts.enumerated()), id: \.offset) { n, cut in
                        HStack {
                            Text(verbatim: "Cut \(n + 1)\(cut.clean ? "" : "*")").foregroundStyle(cut.clean ? AnyShapeStyle(.primary) : AnyShapeStyle(.orange))
                            Spacer()
                            Text(clock(cut.time)).monospacedDigit()
                        }
                        .padding(.vertical, 6)
                        if n + 1 < result.cuts.count { Divider() }
                    }
                }
                .padding(.horizontal, 12)
            }
            .frame(maxHeight: 150)
            .fixedSize(horizontal: false, vertical: result.cuts.count <= 5)
            // Below the list and not in it, so it's there without scrolling.
            if result.cuts.contains(where: { !$0.clean }) {
                Text(verbatim: "*May be imperfect").font(.callout).foregroundStyle(.orange).padding(.horizontal, 12)
            }
        }
        HStack {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result.file]) }
            Button(transcript == nil ? "Save Transcript" : "Open Transcript", action: openTranscript)
            Button("Play") { NSWorkspace.shared.open(result.file) }.keyboardShortcut(.defaultAction)
        }
    }

    private func openTranscript() {
        if let transcript, FileManager.default.fileExists(atPath: transcript.path) {
            NSWorkspace.shared.open(transcript)
            return
        }
        do { transcript = try Transcript.save(result) } catch { NSAlert(error: error).runModal() }
    }

    private func clock(_ time: Double) -> String {
        let s = Int(time)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
    let job = Job()

    /// A recording dropped on the app's icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        if let file = urls.first { job.start(file) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard job.busy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Stop making the video?"
        alert.addButton(withTitle: "Keep Going")
        alert.addButton(withTitle: "Stop")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

struct CutterApp: App {
    @NSApplicationDelegateAdaptor private var delegate: Delegate

    var body: some Scene {
        Window("Retake Cutter", id: "cutter") { CutterView(job: delegate.job) }
            .windowResizability(.contentSize)
            .commands { CommandGroup(replacing: .newItem) {} }
    }
}
