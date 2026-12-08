/// The prompt's header and footer as a harness body may still repeat them, from before PR Patrol supplied them (SPEC §7.1).
public enum SuppliedText {
    public struct Repeats: Equatable, Sendable {
        public var header: Bool
        public var footer: Bool

        public var any: Bool { header || footer }
    }

    /// The footer's wordings a body may end with. The second is how harnesses written by hand from it tend to end.
    static let footers = [
        PromptRenderer.footer,
        "In a session without me, or once I'm satisfied, write the findings file as described below.",
    ]

    public static func repeats(in body: String) -> Repeats {
        let bounds = bounds(in: body)
        return Repeats(header: bounds.headerEnd != nil, footer: bounds.footerStart != nil)
    }

    /// The body without a repeated header at its start or footer at its end.
    public static func removing(from body: String) -> String {
        let bounds = bounds(in: body)
        var kept = Substring(body)
        if let end = bounds.headerEnd {
            kept = kept[end...].drop { $0.isWhitespace }
        }
        if let start = bounds.footerStart {
            kept = kept[..<start]
            while kept.last?.isWhitespace == true { kept = kept.dropLast() }
            // A footer that was a list item or a quote of its own leaves only its marker on the last line.
            let lineStart = kept.lastIndex(where: \.isNewline).map(kept.index(after:)) ?? kept.startIndex
            if isListOrQuoteMarker(kept[lineStart...].drop(while: \.isWhitespace)) {
                kept = kept[..<lineStart]
                while kept.last?.isWhitespace == true { kept = kept.dropLast() }
            }
            if !kept.isEmpty { kept += "\n" }
        }
        return String(kept)
    }

    private static func isListOrQuoteMarker(_ text: Substring) -> Bool {
        if ["-", "*", "+", ">"].contains(text) { return true }
        guard let last = text.last, last == "." || last == ")" else { return false }
        let number = text.dropLast()
        return !number.isEmpty && number.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func bounds(in body: String) -> (headerEnd: String.Index?, footerStart: String.Index?) {
        let found = words(body)
        func matches(_ target: [String], at offset: Int) -> Bool {
            offset >= 0 && offset + target.count <= found.count
                && zip(found[offset...], target).allSatisfy { $0.word == $1 }
        }
        let header = words(PromptRenderer.header).map(\.word)
        let headerEnd = matches(header, at: 0) ? found[header.count - 1].range.upperBound : nil
        let footerStart = footers.lazy.compactMap { footer -> String.Index? in
            let target = words(footer).map(\.word)
            let offset = found.count - target.count
            // A footer may not reach back into the header.
            guard offset >= (headerEnd == nil ? 0 : header.count), matches(target, at: offset) else { return nil }
            return found[offset].range.lowerBound
        }.first
        return (headerEnd, footerStart)
    }

    /// Whitespace-separated words with where each is, so a match ignores how lines were wrapped or indented.
    private static func words(_ text: String) -> [(word: String, range: Range<String.Index>)] {
        var result: [(word: String, range: Range<String.Index>)] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard !text[index].isWhitespace else {
                index = text.index(after: index)
                continue
            }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace { index = text.index(after: index) }
            result.append((text[start..<index].replacingOccurrences(of: "\u{2019}", with: "'"), start..<index))
        }
        return result
    }
}
