import AppKit
import SwiftTerm

/// A terminal that hands its process output to a transcript writer, and that the program inside
/// it can't use to read the clipboard.
final class TranscriptTerminalView: LocalProcessTerminalView {
    var onOutput: ((ArraySlice<UInt8>) -> Void)?
    /// The raw status from `waitpid`.
    var onExit: ((Int32?) -> Void)?
    private var restriction: RestrictedDelegate?

    override init(frame: CGRect) {
        super.init(frame: frame)
        restrict()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        restrict()
    }

    // SwiftTerm answers an OSC 52 query with the clipboard, and the method that does so can't be
    // overridden, so a delegate sits in front of the view.
    private func restrict() {
        let restriction = RestrictedDelegate(self)
        self.restriction = restriction
        terminalDelegate = restriction
    }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        onOutput?(slice)
        super.dataReceived(slice: slice)
    }

    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        super.processTerminated(source, exitCode: exitCode)
        onExit?(exitCode)
    }
}

private final class RestrictedDelegate: @preconcurrency TerminalViewDelegate {
    private unowned let view: TranscriptTerminalView

    init(_ view: TranscriptTerminalView) {
        self.view = view
    }

    func clipboardRead(source: TerminalView) -> Data? { nil }

    /// Terminal output can offer any string as a link.
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), ["https", "http"].contains(url.scheme?.lowercased()) else { return }
        NSWorkspace.shared.open(url)
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        view.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        view.send(source: source, data: data)
    }

    func scrolled(source: TerminalView, position: Double) {}
    func bell(source: TerminalView) { NSSound.beep() }

    func clipboardCopy(source: TerminalView, content: Data) {
        view.clipboardCopy(source: source, content: content)
    }

    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
