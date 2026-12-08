import AppKit
import PRPatrolCore
import SwiftTerm
import SwiftUI

/// One terminal tab: the view lives as long as the tab, whichever PR is on screen.
@Observable
final class TerminalSession: Identifiable {
    let runID: String
    let prKey: String
    @ObservationIgnored let view: TranscriptTerminalView
    private(set) var isRunning = true
    @ObservationIgnored private var transcript: TranscriptWriter?

    var id: String { runID }

    init(_ launch: TerminalLaunch, font: NSFont, onExit: @escaping (Int32?) -> Void) throws {
        runID = launch.runID
        prKey = launch.prKey
        view = TranscriptTerminalView(frame: CGRect(x: 0, y: 0, width: 900, height: 560))
        view.font = font
        view.changeScrollback(20_000)
        let transcript = try TranscriptWriter(launch.transcript, redactor: launch.redactor)
        self.transcript = transcript
        view.onOutput = { transcript.append(Data($0)) }
        view.onExit = { [weak self] status in self?.exited(status, report: onExit) }

        let command = launch.guardedCommand
        view.startProcess(
            executable: command.executable, args: command.arguments,
            environment: launch.environment.map { "\($0.key)=\($0.value)" }.sorted(),
            currentDirectory: launch.directory.path
        )
        guard view.process.running else {
            transcript.close()
            throw RunError("Couldn't start a terminal for the session.")
        }
        // Later children mustn't hold this terminal open.
        _ = fcntl(view.process.childfd, F_SETFD, FD_CLOEXEC)
    }

    private func exited(_ rawStatus: Int32?, report: (Int32?) -> Void) {
        guard isRunning else { return }
        isRunning = false
        let transcript = transcript
        self.transcript = nil
        // The last output can still be on its way when the exit is noticed.
        Task.detached {
            try? await Task.sleep(for: .milliseconds(500))
            transcript?.close()
        }
        report(rawStatus.map { $0 & 0x7f == 0 ? ($0 >> 8) & 0xff : 128 + ($0 & 0x7f) })
    }

    /// SIGTERM to the process group, SIGKILL if it hasn't gone after the grace period. The
    /// terminal keeps reading meanwhile: a process can't finish exiting with output unread.
    @discardableResult
    func end(grace: Duration = .seconds(10)) -> Task<Void, Never>? {
        let pid = view.process.shellPid
        guard isRunning, pid > 0 else { return nil }
        return ProcessGroup.end(pid, grace: grace)
    }

    /// Types a line into the session, then presses Return a moment later so a terminal program takes it as typed.
    func type(line: String) {
        guard isRunning else { return }
        view.process.send(data: ArraySlice(Array(line.utf8)))
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, isRunning else { return }
            view.process.send(data: ArraySlice([0x0D]))
        }
    }

    func find() {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        view.window?.makeFirstResponder(view)
        view.performTextFinderAction(item)
    }
}

@Observable
final class TerminalSessions {
    /// One per PR; an exited one stays until its tab is closed.
    private(set) var byPR: [String: TerminalSession] = [:]
    private static let sizeKey = "terminalFontSize"
    private(set) var fontSize: Double = UserDefaults.standard.object(forKey: sizeKey) as? Double ?? 12

    private var font: NSFont { .monospacedSystemFont(ofSize: fontSize, weight: .regular) }

    var running: [TerminalSession] { byPR.values.filter(\.isRunning) }

    func start(_ launch: TerminalLaunch, onExit: @escaping (Int32?) -> Void) throws {
        byPR[launch.prKey] = try TerminalSession(launch, font: font, onExit: onExit)
    }

    func close(_ prKey: String) {
        guard byPR[prKey]?.isRunning != true else { return }
        byPR[prKey] = nil
    }

    func changeFontSize(by delta: Double) {
        fontSize = min(28, max(8, fontSize + delta))
        UserDefaults.standard.set(fontSize, forKey: Self.sizeKey)
        for session in byPR.values { session.view.font = font }
    }
}

struct TerminalHost: NSViewRepresentable {
    let session: TerminalSession

    func makeNSView(context: Context) -> NSView {
        NSView()
    }

    func updateNSView(_ container: NSView, context: Context) {
        let terminal = session.view
        guard terminal.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        terminal.frame = container.bounds
        terminal.autoresizingMask = [.width, .height]
        container.addSubview(terminal)
        Task { terminal.window?.makeFirstResponder(terminal) }
    }
}
