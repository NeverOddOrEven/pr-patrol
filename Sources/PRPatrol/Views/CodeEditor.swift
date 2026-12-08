import SwiftUI

/// Reaches the text view behind a `CodeEditor` for actions SwiftUI has no binding for.
final class CodeEditorProxy {
    fileprivate weak var textView: NSTextView?

    func find(replace: Bool) {
        let item = NSMenuItem()
        item.tag = (replace ? NSTextFinder.Action.showReplaceInterface : .showFindInterface).rawValue
        textView?.window?.makeFirstResponder(textView)
        textView?.performTextFinderAction(item)
    }

    /// Replaces the whole text as one edit of the user's, so undo brings the old text back. False when it couldn't.
    func replaceText(with text: String) -> Bool {
        guard let textView, textView.isEditable else { return false }
        let whole = NSRange(location: 0, length: (textView.string as NSString).length)
        guard textView.shouldChangeText(in: whole, replacementString: text) else { return false }
        textView.replaceCharacters(in: whole, with: text)
        textView.didChangeText()
        return true
    }
}

/// A monospaced plain-text editor with the system find bar and undo.
/// Read-only, it is greyed: muted text on a secondary background, still selectable for copying.
struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    var proxy: CodeEditorProxy?
    var isEditable = true
    /// Takes the height its text needs at the offered width, instead of whatever space it is given.
    var sizedToText = false

    private static let font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    private static let inset = NSSize(width: 4, height: 6)

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.font = Self.font
        view.isRichText = false
        view.isEditable = isEditable
        view.isSelectable = true
        if !isEditable {
            view.textColor = .secondaryLabelColor
            view.backgroundColor = .windowBackgroundColor
            scroll.backgroundColor = .windowBackgroundColor
        }
        scroll.hasVerticalScroller = !sizedToText
        view.allowsUndo = isEditable
        // Read-only text sits beside the text being edited, and Edit > Find would otherwise search whichever has the focus.
        view.usesFindBar = isEditable
        view.usesFindPanel = isEditable
        view.isIncrementalSearchingEnabled = isEditable
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.textContainerInset = Self.inset
        view.string = text
        view.delegate = context.coordinator
        proxy?.textView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let view = scroll.documentView as? NSTextView else { return }
        proxy?.textView = view
        if view.string != text {
            view.string = text
            view.undoManager?.removeAllActions()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard sizedToText, let view = nsView.documentView as? NSTextView else { return nil }
        // SwiftUI asks for a minimum size with no width; measured there, every character would wrap onto its own line.
        let width = max(proposal.width ?? 0, 320)
        let storage = NSTextStorage(string: text, attributes: [.font: Self.font])
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: max(width - 2 * Self.inset.width, 1), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = view.textContainer?.lineFragmentPadding ?? 5
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        return CGSize(width: proposal.width ?? width, height: ceil(layout.usedRect(for: container).height) + 2 * Self.inset.height + 2)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
        }
    }
}
