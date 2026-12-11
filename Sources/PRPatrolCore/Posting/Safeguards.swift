import Foundation

/// What making agent text safe to send changed (SPEC §8.1).
public struct SafeguardReport: Equatable, Sendable {
    /// @-mentions given a zero-width space, so they read as written and notify nobody.
    public var mentions = 0
    /// Links that weren't https, turned into their text.
    public var links = 0
    /// Images, turned into their alt text.
    public var images = 0

    public init(mentions: Int = 0, links: Int = 0, images: Int = 0) {
        self.mentions = mentions
        self.links = links
        self.images = images
    }

    public var isEmpty: Bool { self == SafeguardReport() }

    public static func + (left: SafeguardReport, right: SafeguardReport) -> SafeguardReport {
        SafeguardReport(mentions: left.mentions + right.mentions, links: left.links + right.links, images: left.images + right.images)
    }

    public static func += (left: inout SafeguardReport, right: SafeguardReport) { left = left + right }

    /// "2 mentions neutralised, 1 non-https link removed", or nil when nothing was changed.
    public var summary: String? {
        var parts: [String] = []
        if mentions > 0 { parts.append("\(mentions) \(mentions == 1 ? "mention" : "mentions") neutralised") }
        if links > 0 { parts.append("\(links) non-https \(links == 1 ? "link" : "links") removed") }
        if images > 0 { parts.append("\(images) \(images == 1 ? "image" : "images") replaced by alt text") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

public struct SafeText: Equatable, Sendable {
    public var text: String
    public var report: SafeguardReport
}

/// Sums what the safeguards changed across the pieces of one rendering. One per rendering, used on one thread.
public final class SafeguardTally {
    public private(set) var report = SafeguardReport()

    public init() {}

    func add(_ report: SafeguardReport) { self.report += report }
}

extension CommentRenderer {
    /// What a piece of agent text is for.
    public enum AgentTextKind: Sendable {
        /// Markdown that GitHub renders.
        case prose
        /// A block meant to be pasted into or read by an agent, shown in a fence. Code is left as written, but a mention
        /// in it would notify whoever it names when the block is rendered by anything else, so those are neutralised.
        case agentBlock
    }

    /// The one entry point for every piece of **agent** text that is posted: a finding's prose, the summary, reply
    /// evidence, a brief's mismatches and questions, a split proposal's text and its prompt. Not for PR Patrol's own
    /// fragments, which are its to write, and never for the assembled body. It also does what `clean` always did, so a
    /// caller needn't remember two calls: text that would pass for PR Patrol's hidden marker is escaped.
    ///
    /// - An @-mention of a person or team gets a zero-width space after the `@`. Addresses (`a@b.com`) are left alone.
    /// - Only https links stay. Others, in Markdown or HTML, become their text. Images become their alt text.
    /// - Code (fenced blocks and code spans) is left as written, except as `agentBlock` says.
    ///
    /// Pure. The report carries the counts, so a caller with several pieces can sum them or pass a `tally`.
    public static func safe(_ text: String, as kind: AgentTextKind = .prose, tally: SafeguardTally? = nil) -> SafeText {
        var report = SafeguardReport()
        let result: String
        switch kind {
        case .prose:
            result = Safeguards.prose(clean(text), &report)
        case .agentBlock:
            result = Safeguards.mentions(text.replacingOccurrences(of: "<!-- prpatrol", with: "<!-- (prpatrol)"), &report)
        }
        tally?.add(report)
        return SafeText(text: result, report: report)
    }
}

enum Safeguards {
    /// Text that stands in for a stretch that later passes must leave alone, then comes back unchanged.
    private struct Masks {
        private var values: [String] = []

        mutating func mask(_ text: String) -> String {
            values.append(text)
            return "\u{E000}\(values.count - 1)\u{E001}"
        }

        /// Latest first: a later mask may hold the token of an earlier one.
        func restore(_ text: String) -> String {
            var text = text
            for index in values.indices.reversed() {
                text = text.replacingOccurrences(of: "\u{E000}\(index)\u{E001}", with: values[index])
            }
            return text
        }
    }

    static func prose(_ text: String, _ report: inout SafeguardReport) -> String {
        let lines = text.components(separatedBy: "\n")
        let code = fencedLines(lines)
        var result: [String] = []
        var paragraph: [String] = []
        for (index, line) in lines.enumerated() {
            if code.contains(index) || line.allSatisfy(\.isWhitespace) {
                if !paragraph.isEmpty { result.append(Self.paragraph(paragraph, &report)) }
                paragraph = []
                result.append(line)
            } else if let destination = referenceDefinition(line), !isHTTPS(destination) {
                // Left out, and the lines around it stay one paragraph. An https one is an ordinary line of its
                // paragraph: kept apart it would split an image written around it.
                report.links += 1
            } else {
                paragraph.append(line)
            }
        }
        if !paragraph.isEmpty { result.append(Self.paragraph(paragraph, &report)) }
        return result.joined(separator: "\n")
    }

    /// Every mention outside what a caller has masked: an `@` that isn't the end of an address, followed by a login.
    static func mentions(_ text: String, _ report: inout SafeguardReport) -> String {
        let characters = Array(text)
        var result = ""
        for (index, character) in characters.enumerated() {
            result.append(character)
            guard character == "@", index + 1 < characters.count, characters[index + 1].isASCII,
                  characters[index + 1].isLetter || characters[index + 1].isNumber else { continue }
            if index > 0, characters[index - 1].isLetter || characters[index - 1].isNumber || characters[index - 1] == "_" { continue }
            result += "\u{200B}"
            report.mentions += 1
        }
        return result
    }

    // MARK: Fences

    private static func fence(_ line: String) -> (character: Character, length: Int, rest: Substring)? {
        let trimmed = line.drop { $0 == " " }
        guard line.count - trimmed.count <= 3, let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let run = trimmed.prefix { $0 == first }
        guard run.count >= 3 else { return nil }
        return (first, run.count, trimmed.dropFirst(run.count))
    }

    /// Lines of fenced blocks, fences included. A fence that is never closed holds nothing: what follows is treated as
    /// prose, which can only neutralise more.
    private static func fencedLines(_ lines: [String]) -> Set<Int> {
        var inside: Set<Int> = []
        var open: (index: Int, character: Character, length: Int)?
        for (index, line) in lines.enumerated() {
            guard let found = fence(line) else { continue }
            if let current = open {
                if found.character == current.character, found.length >= current.length, found.rest.allSatisfy({ $0 == " " }) {
                    inside.formUnion(current.index...index)
                    open = nil
                }
            } else if found.character == "~" || !found.rest.contains("`") {
                open = (index, found.character, found.length)
            }
        }
        return inside
    }

    // MARK: One paragraph of prose

    /// Lines with no blank line or fenced block between them, made safe as one text: GitHub reads a link, an image or a
    /// tag that is spread over them as one.
    private static func paragraph(_ lines: [String], _ report: inout SafeguardReport) -> String {
        var masks = Masks()
        // Code spans are still found a line at a time. One taken to run over several lines would hide them from the
        // passes below wherever GitHub breaks those lines apart, at a heading or a list item.
        var text = lines.map { maskCodeSpans(Array($0), &masks) }.joined(separator: "\n")
        text = links(Array(text), &masks, &report)
        text = bareLinks(text, &masks, &report)
        text = mentions(text, &report)
        return masks.restore(text)
    }

    private static func isHTTPS(_ destination: String) -> Bool {
        destination.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("https://")
    }

    /// The destination of a line that is a whole link reference definition. A line with more after the destination than
    /// a title is a paragraph to GitHub, and so is a footnote (`[^1]: …`).
    private static func referenceDefinition(_ line: String) -> String? {
        line.firstMatch(of: /^ {0,3}\[(?!\^)[^\]]+\]:[ \t]*<?([^\s>]+)>?[ \t]*(?:"[^"]*"|'[^']*'|\([^)]*\))?[ \t]*$/)
            .map { String($0.output.1) }
    }

    private static func maskCodeSpans(_ characters: [Character], _ masks: inout Masks) -> String {
        var result = ""
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count {
                result.append(character)
                result.append(characters[index + 1])
                index += 2
            } else if character == "`" {
                let length = run(characters, at: index)
                var search = index + length
                var end: Int?
                while search < characters.count {
                    if characters[search] == "`" {
                        let closing = run(characters, at: search)
                        if closing == length {
                            end = search
                            break
                        }
                        search += closing
                    } else {
                        search += 1
                    }
                }
                if let end {
                    result += masks.mask(String(characters[index..<(end + length)]))
                    index = end + length
                } else {
                    result += String(repeating: "`", count: length)
                    index += length
                }
            } else {
                result.append(character)
                index += 1
            }
        }
        return result
    }

    private static func run(_ characters: [Character], at start: Int) -> Int {
        var length = 0
        while start + length < characters.count, characters[start + length] == characters[start] { length += 1 }
        return length
    }

    /// The index of the character that closes the one at `open`, counting nested pairs.
    private static func closing(_ characters: [Character], from open: Int, _ opener: Character, _ closer: Character) -> Int? {
        var depth = 0
        var index = open
        while index < characters.count {
            if characters[index] == "\\" {
                index += 2
                continue
            }
            if characters[index] == opener {
                depth += 1
            } else if characters[index] == closer {
                depth -= 1
                if depth == 0 { return index }
            }
            index += 1
        }
        return nil
    }

    /// Markdown links, images, autolinks and the HTML tags that fetch or link.
    private static func links(_ characters: [Character], _ masks: inout Masks, _ report: inout SafeguardReport) -> String {
        var result = ""
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count {
                result.append(character)
                result.append(characters[index + 1])
                index += 2
            } else if character == "!", index + 1 < characters.count, characters[index + 1] == "[",
                      let close = closing(characters, from: index + 1, "[", "]") {
                // An image, inline or by reference: its alt text stays, whatever it pointed to. The alt text is made safe
                // as well, since it may hold an image of its own.
                report.images += 1
                result += links(Array(characters[(index + 2)..<close]), &masks, &report)
                index = close + 1
                if index < characters.count, characters[index] == "(", let end = closing(characters, from: index, "(", ")") {
                    index = end + 1
                } else if index < characters.count, characters[index] == "[", let end = closing(characters, from: index, "[", "]") {
                    index = end + 1
                }
            } else if character == "[", let close = closing(characters, from: index, "[", "]"),
                      close + 1 < characters.count, characters[close + 1] == "(",
                      let end = closing(characters, from: close + 1, "(", ")") {
                // What the label holds is made safe as well: `[![badge](…)](…)` is how an image is usually linked.
                let label = links(Array(characters[(index + 1)..<close]), &masks, &report)
                let content = String(characters[(close + 2)..<end])
                if !isHTTPS(destination(content)) {
                    report.links += 1
                    result += label
                    index = end + 1
                } else if content.contains(where: \.isNewline) {
                    // Not kept from the passes below: GitHub may end the link's line at a heading or a list item and
                    // read the lines after it as text. The link still works where it is one.
                    result += "[\(label)]("
                    index = close + 2
                } else {
                    result += "[\(label)](" + masks.mask(content) + ")"
                    index = end + 1
                }
            } else if character == "<", let end = characters[index...].firstIndex(of: ">"),
                      let replacement = tag(String(characters[index...end]), &masks, &report) {
                result += replacement
                index = end + 1
            } else {
                result.append(character)
                index += 1
            }
        }
        return result
    }

    /// The destination a link's parentheses hold: before any title.
    private static func destination(_ content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("<"), let end = trimmed.firstIndex(of: ">") { return String(trimmed[trimmed.index(after: trimmed.startIndex)..<end]) }
        return trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
    }

    /// What replaces an autolink or HTML tag, or nil to leave it as it is.
    private static func tag(_ tag: String, _ masks: inout Masks, _ report: inout SafeguardReport) -> String? {
        let inner = String(tag.dropFirst().dropLast())
        if inner.firstMatch(of: /^[A-Za-z][A-Za-z0-9+.\-]*:[^\s<>]*$/) != nil {
            if isHTTPS(inner) { return masks.mask(tag) }
            report.links += 1
            return masks.mask("`" + inner.replacingOccurrences(of: "`", with: "'") + "`")
        }
        guard let name = inner.firstMatch(of: /^([A-Za-z][A-Za-z0-9]*)(?:\s|\/|$)/)?.output.1.lowercased() else { return nil }
        switch name {
        case "img":
            report.images += 1
            return attribute("alt", in: inner).map { links(Array($0), &masks, &report) } ?? ""
        case "a":
            guard let href = attribute("href", in: inner) else { return nil }
            // One spread over lines is left to the passes below, as a link's destination is.
            if isHTTPS(href) { return tag.contains(where: \.isNewline) ? nil : masks.mask(tag) }
            report.links += 1
            return ""
        default:
            return nil
        }
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "(?i)\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag))
        else { return nil }
        for group in 1...3 {
            if let range = Range(match.range(at: group), in: tag) { return String(tag[range]) }
        }
        return nil
    }

    /// Links GitHub makes of plain text: a scheme and `//`, `www.`, and `mailto:`. Those that aren't https are quoted as
    /// code, which reads the same and isn't a link; https ones are left alone, and kept from the passes after this.
    private static func bareLinks(_ text: String, _ masks: inout Masks, _ report: inout SafeguardReport) -> String {
        let pattern = "(?<![A-Za-z0-9])((?:[A-Za-z][A-Za-z0-9+.\\-]*://|www\\.|mailto:|xmpp:)[^\\s<>\\x{E000}\\x{E001}]+)"
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        var result = text
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() {
            guard let range = Range(match.range(at: 1), in: result) else { continue }
            var link = String(result[range])
            var trailing = ""
            while let last = link.last, ".,;:!?'\")]".contains(last) {
                trailing.insert(last, at: trailing.startIndex)
                link.removeLast()
            }
            guard !link.isEmpty else { continue }
            if isHTTPS(link) {
                result.replaceSubrange(range, with: masks.mask(link) + trailing)
            } else {
                report.links += 1
                result.replaceSubrange(range, with: masks.mask("`" + link.replacingOccurrences(of: "`", with: "'") + "`") + trailing)
            }
        }
        return result
    }
}
