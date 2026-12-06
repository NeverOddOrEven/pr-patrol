import Foundation

/// Markdown an agent wrote, made fit to show in the app.
public enum SafeMarkdown {
    /// Inline styling, with links only to https addresses. The text can repeat what a PR told
    /// the agent, and a click on it mustn't open a file or start another app.
    public static func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible
        )
        guard var result = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        let unsafe = result.runs.filter { $0.link != nil && $0.link?.scheme?.lowercased() != "https" }.map(\.range)
        for range in unsafe { result[range].link = nil }
        return result
    }
}
