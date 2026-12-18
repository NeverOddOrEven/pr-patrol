import Foundation

/// What the safeguards let through, as `review` in the configuration says (SPEC §8.1).
public struct SafeguardPolicy: Equatable, Sendable {
    /// Whether an @-mention in the agent's prose is left to notify whoever it names.
    public var mentions: Bool
    /// Domains an image may load from, each with its subdomains. An image from anywhere else becomes its alt text.
    public var imageDomains: [String]

    public init(mentions: Bool = true, imageDomains: [String] = []) {
        self.mentions = mentions
        self.imageDomains = imageDomains
    }

    func allowsImage(from host: String) -> Bool {
        let host = host.lowercased()
        return imageDomains.contains { entry in
            let domain = entry.lowercased()
            return !domain.isEmpty && (host == domain || host.hasSuffix("." + domain))
        }
    }
}

extension ReviewConfig {
    public var safeguards: SafeguardPolicy { SafeguardPolicy(mentions: allowMentions, imageDomains: imageDomains) }
}

/// What making agent text safe to send changed, and what it would load all the same (SPEC §8.1).
public struct SafeguardReport: Equatable, Sendable {
    /// @-mentions given a zero-width space, so they read as written and notify nobody.
    public var mentions = 0
    /// Links that weren't https, turned into their text.
    public var links = 0
    /// Images, turned into their alt text.
    public var images = 0
    /// Of those images, the hosts of the ones turned away only because `review.imageDomains` doesn't cover them.
    public var blockedImageHosts: [String] = []
    /// What GitHub may still load from outside `review.imageDomains`, as `RenderCheck` reads the finished text. Not
    /// something that was changed: it is what a post on its own is held for.
    public var wouldLoad: [String] = []

    public init(mentions: Int = 0, links: Int = 0, images: Int = 0, blockedImageHosts: [String] = [], wouldLoad: [String] = []) {
        self.mentions = mentions
        self.links = links
        self.images = images
        self.blockedImageHosts = blockedImageHosts
        self.wouldLoad = wouldLoad
    }

    public var isEmpty: Bool { self == SafeguardReport() }

    mutating func blocked(_ host: String) {
        let host = host.lowercased()
        if !blockedImageHosts.contains(host) { blockedImageHosts.append(host) }
    }

    public static func + (left: SafeguardReport, right: SafeguardReport) -> SafeguardReport {
        var sum = SafeguardReport(
            mentions: left.mentions + right.mentions, links: left.links + right.links, images: left.images + right.images,
            blockedImageHosts: left.blockedImageHosts, wouldLoad: left.wouldLoad
        )
        right.blockedImageHosts.forEach { sum.blocked($0) }
        sum.wouldLoad += right.wouldLoad.filter { !left.wouldLoad.contains($0) }
        return sum
    }

    public static func += (left: inout SafeguardReport, right: SafeguardReport) { left = left + right }

    /// "2 mentions neutralised, 1 image replaced by alt text (img.example.com isn't in review.imageDomains)", or nil when
    /// nothing was changed.
    public var changes: String? {
        var parts: [String] = []
        if mentions > 0 { parts.append("\(mentions) \(mentions == 1 ? "mention" : "mentions") neutralised") }
        if links > 0 { parts.append("\(links) non-https \(links == 1 ? "link" : "links") removed") }
        if images > 0 {
            var part = "\(images) \(images == 1 ? "image" : "images") replaced by alt text"
            if !blockedImageHosts.isEmpty {
                part += " (\(Self.list(blockedImageHosts)) \(blockedImageHosts.count == 1 ? "isn't" : "aren't") in review.imageDomains)"
            }
            parts.append(part)
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// "may load from outside review.imageDomains (evil.example.com)", or nil when nothing would.
    public var warning: String? {
        wouldLoad.isEmpty ? nil : "may load from outside review.imageDomains (\(Self.list(wouldLoad)))"
    }

    /// The changes and the warning together, or nil when there is neither.
    public var summary: String? {
        let parts = [changes, warning].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "a.test, b.test and c.test", cut short. The agent wrote the names, and this is read in a row of the app.
    static func list(_ all: [String]) -> String {
        var names = all.prefix(3).map { $0.count > 60 ? String($0.prefix(60)) + "…" : $0 }
        if all.count > names.count { names.append("\(all.count - names.count) more") }
        return names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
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
        /// Markdown that GitHub renders, from the start of a line.
        case prose
        /// The same, going on from a line PR Patrol has begun, so its first line can open no block.
        case continuation
        /// A block meant to be pasted into or read by an agent, shown in a fence. Code is left as written, but a mention
        /// in it would notify whoever it names when the block is rendered by anything else, so those are neutralised,
        /// whatever the policy says of mentions: in a fence GitHub notifies nobody anyway.
        case agentBlock
    }

    /// The one entry point for every piece of **agent** text that is posted: a finding's prose, the summary, reply
    /// evidence, a brief's mismatches and questions, a split proposal's text and its prompt. Not for PR Patrol's own
    /// fragments, which are its to write, and never for the assembled body. It also trims, and breaks up the start of
    /// text that would pass for PR Patrol's hidden marker, in code too, so a caller needn't remember two calls.
    ///
    /// - Where the policy doesn't allow mentions, an @-mention of a person or team gets a zero-width space after the
    ///   `@`. Addresses (`a@b.com`) are left alone.
    /// - Only https links stay. Others, in Markdown or HTML, become their text.
    /// - An image stays only where the policy allows its domain. Others become their alt text.
    /// - Outside code, `<!--` is escaped, so it can't open a comment that hides what follows.
    /// - Code, as GitHub's parser reads it, is otherwise left as written, except as `agentBlock` says. A code block left
    ///   open is closed.
    ///
    /// Pure. The report carries the counts, so a caller with several pieces can sum them or pass a `tally`.
    public static func safe(
        _ text: String, as kind: AgentTextKind = .prose, policy: SafeguardPolicy = SafeguardPolicy(), tally: SafeguardTally? = nil
    ) -> SafeText {
        var report = SafeguardReport()
        let result: String
        switch kind {
        case .prose, .continuation:
            result = Safeguards.settled(clean(text), continuing: kind == .continuation, policy, &report)
        case .agentBlock:
            result = Safeguards.mentions(text, &report)
        }
        tally?.add(report)
        // Last, over the whole result: nothing above may leave the start of a marker PR Patrol would later believe.
        return SafeText(text: result.replacingOccurrences(of: "<!-- prpatrol", with: "<!-- (prpatrol)"), report: report)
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

        /// Earliest first, each from those before it: a later mask may hold the token of an earlier one. One read of
        /// each text, since a search of the whole text for every mask takes minutes where there are thousands.
        func restore(_ text: String) -> String {
            var restored: [String] = []
            func filled(_ text: String) -> String {
                guard text.unicodeScalars.contains("\u{E000}") else { return text }
                return text.replacing(Self.token) { match in
                    Int(match.output.1).flatMap { $0 < restored.count ? restored[$0] : nil } ?? String(match.output.0)
                }
            }
            for value in values { restored.append(filled(value)) }
            return filled(text)
        }

        private static var token: Regex<(Substring, Substring)> { /\x{E000}([0-9]+)\x{E001}/.matchingSemantics(.unicodeScalar) }
    }

    /// The text made safe, with `<!--` as written in its code where that opens no comment. It can: at the start of a line
    /// that a code span runs over, GitHub reads the comment before the span.
    static func settled(_ text: String, continuing: Bool, _ policy: SafeguardPolicy, _ report: inout SafeguardReport) -> String {
        // The characters the passes stand text in with are taken out of what the agent wrote: one written there would
        // be put back as the text of a mask, which is safe only where it was read.
        let text = String(String.UnicodeScalarView(text.unicodeScalars.filter { !(0xE000...0xE005).contains($0.value) }))
        var found = report
        let made = settled(text, continuing: continuing, commentsInSpans: true, policy, &found)
        guard GitHubMarkdown.opensComment(in: made, continuing: continuing) else {
            report = found
            return made
        }
        // Code blocks keep theirs either way: nothing in one changes how the text is read.
        return settled(text, continuing: continuing, commentsInSpans: false, policy, &report)
    }

    /// `prose` over its own result until that stops changing: taking something out, or quoting a link, can change which
    /// backticks pair, and so what is code.
    private static func settled(
        _ text: String, continuing: Bool, commentsInSpans: Bool, _ policy: SafeguardPolicy, _ report: inout SafeguardReport
    ) -> String {
        var text = text
        for _ in 0..<4 {
            let made = prose(text, continuing: continuing, commentsInSpans: commentsInSpans, policy, &report)
            if made == text { break }
            text = made
        }
        return text
    }

    private static func prose(
        _ text: String, continuing: Bool, commentsInSpans: Bool, _ policy: SafeguardPolicy, _ report: inout SafeguardReport
    ) -> String {
        // The parser ends a line at a lone carriage return too. Each `<!--` is stood in for until it is known whether it
        // is in code. Literally: the default search passes over one that a combining mark follows, which still opens a
        // comment on GitHub.
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "<!--", with: commentStart, options: .literal).components(separatedBy: "\n")
        let code = GitHubMarkdown.code(in: lines, continuing: continuing)
        var masks = Masks()
        var result: [String] = []
        var paragraph: [String] = []
        for (index, line) in lines.enumerated() {
            // Only spaces and tabs make a line blank to the parser: any other white space goes on with the paragraph.
            if code.blockLines.contains(index) || line.allSatisfy({ $0 == " " || $0 == "\t" }) {
                if !paragraph.isEmpty { result.append(Self.paragraph(paragraph, policy, &masks, &report)) }
                paragraph = []
                result.append(asWritten(line))
            } else if code.spans[index] == nil, let destination = referenceDefinition(line), !isHTTPS(destination) {
                // Left out, and the lines around it stay one paragraph. An https one is an ordinary line of its
                // paragraph: kept apart it would split an image written around it.
                report.links += 1
            } else {
                paragraph.append(GitHubMarkdown.replacing(code.spans[index] ?? [], in: line) {
                    masks.mask(commentsInSpans ? asWritten($0) : $0)
                })
            }
        }
        if !paragraph.isEmpty { result.append(Self.paragraph(paragraph, policy, &masks, &report)) }
        let made = masks.restore(result.joined(separator: "\n"))
            .replacingOccurrences(of: commentStart, with: "&lt;!--", options: .literal)
        return GitHubMarkdown.openFence(in: made, continuing: continuing).map { "\(made)\n\($0)" } ?? made
    }

    private static let commentStart = "\u{E004}"

    private static func asWritten(_ code: String) -> String {
        code.replacingOccurrences(of: commentStart, with: "<!--", options: .literal)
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

    // MARK: One paragraph of prose

    /// Lines with no blank line or code block between them, made safe as one text: GitHub reads a link, an image or a
    /// tag that is spread over them as one.
    private static func paragraph(
        _ lines: [String], _ policy: SafeguardPolicy, _ masks: inout Masks, _ report: inout SafeguardReport
    ) -> String {
        var text = links(scalars(lines.joined(separator: "\n")), policy, &masks, &report)
        text = bareLinks(text, &masks, &report)
        if !policy.mentions { text = mentions(text, &report) }
        return text
    }

    /// One character for each unicode scalar, as the parser reads text: a `[` with a combining mark after it is still a
    /// bracket to GitHub.
    private static func scalars(_ text: String) -> [Character] { text.unicodeScalars.map { Character($0) } }

    private static func isHTTPS(_ destination: String) -> Bool {
        destination.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("https://")
    }

    /// The destination of a line that is a whole link reference definition. A line with more after the destination than
    /// a title is a paragraph to GitHub, and so is a footnote (`[^1]: …`).
    private static func referenceDefinition(_ line: String) -> String? {
        line.firstMatch(of: /^ {0,3}\[(?!\^)[^\]]+\]:[ \t]*<?([^\s>]+)>?[ \t]*(?:"[^"]*"|'[^']*'|\([^)]*\))?[ \t]*$/)
            .map { String($0.output.1) }
    }

    /// For each `opener` in `characters`, the index of the character that closes it, counting nested pairs. Read once
    /// for the whole text: looked for from each opener in turn, thousands left unclosed take minutes.
    private static func closings(_ characters: [Character], _ opener: Character, _ closer: Character) -> [Int: Int] {
        var found: [Int: Int] = [:]
        var open: [Int] = []
        var index = 0
        while index < characters.count {
            if characters[index] == "\\" {
                index += 2
                continue
            }
            if characters[index] == opener {
                open.append(index)
            } else if characters[index] == closer, let last = open.popLast() {
                found[last] = index
            }
            index += 1
        }
        return found
    }

    private static let nesting = 32

    /// Markdown links, images, autolinks and the HTML tags that fetch or link.
    private static func links(
        _ characters: [Character], depth: Int = 0, _ policy: SafeguardPolicy, _ masks: inout Masks, _ report: inout SafeguardReport
    ) -> String {
        // Nothing that reads well nests this far, and each level is a call: thousands deep, they overrun the stack.
        // What is inside is left as text that can open no link, image or tag. Each character is looked at by itself: a
        // search of the text passes over a `[` that a combining mark follows, which is still a bracket to GitHub.
        guard depth < nesting else {
            return characters.map { $0 == "[" ? "&#91;" : $0 == "<" ? "&lt;" : String($0) }.joined()
        }
        var result = ""
        let stray = runLengths(characters)
        // A `!` that what was taken out has left right before a `[` would make an image of the link that follows.
        // Escaped, it reads the same and the link stays a link.
        func add(_ piece: String) {
            if piece.unicodeScalars.first == "[", result.unicodeScalars.last == "!" {
                let escapes = result.unicodeScalars.dropLast().reversed().prefix { $0 == "\\" }.count
                if escapes.isMultiple(of: 2) {
                    result.unicodeScalars.insert("\\", at: result.unicodeScalars.index(before: result.unicodeScalars.endIndex))
                }
            }
            result += piece
        }
        let squares = closings(characters, "[", "]")
        let rounds = closings(characters, "(", ")")
        // Each of these reads on from where the last one stopped, so a text of `<` with no `>` is still read once.
        var nextClose = 0
        func close(from index: Int) -> Int? {
            nextClose = max(nextClose, index)
            while nextClose < characters.count, characters[nextClose] != ">" { nextClose += 1 }
            return nextClose < characters.count ? nextClose : nil
        }
        var lastHref: (end: Int, at: Int?)?
        func hasHref(from index: Int, to end: Int) -> Bool {
            if lastHref?.end != end {
                let at = (index..<max(index, end - 3)).last { String(characters[$0..<($0 + 4)]).lowercased() == "href" }
                lastHref = (end, at)
            }
            return lastHref?.at.map { $0 > index } ?? false
        }
        /// Whether `tag` could have anything to say of what runs from the `<` at `index` to the `>` at `end`, told
        /// without reading more of it than up to the next `<`.
        func mayBeTag(_ index: Int, _ end: Int) -> Bool {
            func isAlphanumeric(_ character: Character) -> Bool { character.isASCII && (character.isLetter || character.isNumber) }
            var at = index + 1
            guard at < end, characters[at].isASCII, characters[at].isLetter else { return false }
            while at < end, isAlphanumeric(characters[at]) { at += 1 }
            if at - index <= 7 {
                switch String(characters[(index + 1)..<at]).lowercased() {
                case "img", "image", "source", "video": return true
                case "a": if hasHref(from: index, to: end) { return true }
                default: break
                }
            }
            // An autolink: a scheme, a colon, and no white space or `<` up to the `>`.
            while at < end, isAlphanumeric(characters[at]) || "+.-".contains(characters[at]) { at += 1 }
            guard at < end, characters[at] == ":" else { return false }
            while at < end, !characters[at].isWhitespace, characters[at] != "<" { at += 1 }
            return at >= end - 1
        }
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count, characters[index + 1] == "<" {
                // Not skipped as an escaped character: in an HTML block, or after a bare link that takes the backslash
                // for its own, the `<` still opens a tag.
                result.append(character)
                index += 1
            } else if character == "\\", index + 1 < characters.count {
                result.append(character)
                result.append(characters[index + 1])
                index += 2
            } else if character == "!", index + 1 < characters.count, characters[index + 1] == "[",
                      let close = squares[index + 1] {
                // An image, inline or by reference. The alt text is made safe as well, since it may hold an image of
                // its own.
                let alt = closed(links(Array(characters[(index + 2)..<close]), depth: depth + 1, policy, &masks, &report))
                var address: String?
                index = close + 1
                if index < characters.count, characters[index] == "(", let end = rounds[index] {
                    address = destination(String(characters[(index + 1)..<end]))
                    index = end + 1
                } else if index < characters.count, characters[index] == "[", let end = squares[index] {
                    index = end + 1
                }
                if let address, allowed(address, policy, &report) {
                    // Written again from the parts that were read, on one line and without its title, so GitHub reads
                    // the image that was checked and nothing else.
                    result += "![" + alt.split(whereSeparator: \.isNewline).joined(separator: " ") + "](" + masks.mask(address) + ")"
                } else {
                    report.images += 1
                    add(alt)
                }
            } else if character == "[", let close = squares[index],
                      close + 1 < characters.count, characters[close + 1] == "(",
                      let end = rounds[close + 1] {
                // What the label holds is made safe as well: `[![badge](…)](…)` is how an image is usually linked.
                let label = closed(links(Array(characters[(index + 1)..<close]), depth: depth + 1, policy, &masks, &report))
                let content = String(characters[(close + 2)..<end])
                if !isHTTPS(destination(content)) {
                    report.links += 1
                    add(label)
                    index = end + 1
                } else if content.contains(where: \.isNewline) {
                    // Not kept from the passes below: GitHub may end the link's line at a heading or a list item and
                    // read the lines after it as text. The link still works where it is one.
                    add("[\(label)](")
                    index = close + 2
                } else {
                    add("[\(label)](" + masks.mask(content) + ")")
                    index = end + 1
                }
            } else if character == "<", let end = close(from: index), mayBeTag(index, end),
                      let replacement = tag(
                          String(characters[index...end]), between: result.unicodeScalars.last.map { Character($0) },
                          end + 1 < characters.count ? characters[end + 1] : nil,
                          stray: stray, depth: depth, policy, &masks, &report
                      ) {
                add(replacement)
                index = end + 1
            } else if character == "[", index > 0, characters[index - 1] == "!" {
                // `![` as it was written, which the cases above didn't take for an image.
                result.append(character)
                index += 1
            } else {
                add(String(character))
                index += 1
            }
        }
        return result
    }

    /// A label or alt text with each `<` that no `>` follows in it escaped. GitHub reads a tag before it reads brackets,
    /// so such a `<` could open one that ends beyond the bracket, in what this never saw as a tag.
    private static func closed(_ text: String) -> String {
        guard let open = text.lastIndex(of: "<") else { return text }
        let from = text.lastIndex(of: ">").map { text.index(after: $0) } ?? text.startIndex
        guard open >= from else { return text }
        return text[..<from] + text[from...].replacingOccurrences(of: "<", with: "&lt;")
    }

    /// The host of an image address that can be read only one way: https, a plain host name, then nothing or a path. An
    /// address GitHub might take another host from (a login before an `@`, a port, a backslash, an entity) has none.
    static func imageHost(_ address: String) -> String? {
        address.wholeMatch(of: /(?i)https:\/\/([a-z0-9](?:[a-z0-9.\-]*[a-z0-9])?)(?:\/[^\s<>"'`\\()\[\]\u{E000}\u{E001}]*)?/)
            .map { String($0.output.1) }
    }

    /// Whether an image at `address` stays. One turned away for its domain alone is named in the report.
    private static func allowed(_ address: String, _ policy: SafeguardPolicy, _ report: inout SafeguardReport) -> Bool {
        guard let host = imageHost(address) else { return false }
        if policy.allowsImage(from: host) { return true }
        report.blocked(host)
        return false
    }

    /// The destination a link's parentheses hold: before any title.
    private static func destination(_ content: String) -> String {
        let trimmed = content.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("<"), let end = trimmed.firstIndex(of: ">") { return String(trimmed[trimmed.index(after: trimmed.startIndex)..<end]) }
        return trimmed.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
    }

    /// What replaces an autolink or HTML tag, or nil to leave it as it is.
    private static func tag(
        _ tag: String, between before: Character?, _ after: Character?, stray: Set<Int>, depth: Int, _ policy: SafeguardPolicy,
        _ masks: inout Masks, _ report: inout SafeguardReport
    ) -> String? {
        let inner = String(tag.dropFirst().dropLast())
        if inner.firstMatch(of: /^[A-Za-z][A-Za-z0-9+.\-]*:[^\s<>]*$/) != nil {
            if isHTTPS(inner) { return masks.mask(tag) }
            report.links += 1
            return quoted(inner, between: before, after, stray: stray, &masks)
        }
        guard let name = inner.firstMatch(of: /^([A-Za-z][A-Za-z0-9]*)(?:\s|\/|$)/)?.output.1.lowercased() else { return nil }
        switch name {
        // An HTML parser reads `<image>` as `<img>`.
        case "img", "image":
            let alt = attribute("alt", in: inner) ?? ""
            if let source = attribute("src", in: inner), allowed(source, policy, &report) {
                // Written again from what was read, so GitHub can't take another address from the tag than the one
                // checked.
                let quoted = alt.split(whereSeparator: \.isNewline).joined(separator: " ")
                    .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                let size = ["width", "height"].compactMap { name in
                    attribute(name, in: inner).flatMap { $0.wholeMatch(of: /[0-9]{1,4}%?/) == nil ? nil : " \(name)=\"\($0)\"" }
                }.joined()
                return masks.mask("<img src=\"\(source)\" alt=\"\(quoted)\"\(size)>")
            }
            report.images += 1
            return closed(links(scalars(alt), depth: depth + 1, policy, &masks, &report))
        case "source", "video":
            // What a `<picture>` or a player loads beside its image. GitHub keeps both tags.
            report.images += 1
            return ""
        case "a":
            let hrefs = attributes("href", in: inner)
            guard !hrefs.isEmpty else { return nil }
            // Every one, since which of them GitHub takes isn't read here: `data-href` and text inside another
            // attribute's quotes look the same. One spread over lines is left to the passes below, as a link's
            // destination is.
            if hrefs.allSatisfy(isHTTPS) {
                guard tag.contains(where: \.isNewline) else { return masks.mask(tag) }
                // Left alone, it is read again from each `<a` inside it, so a long one is taken out instead: thousands
                // of lines of them take minutes.
                if tag.unicodeScalars.count <= 1000 { return nil }
            }
            report.links += 1
            return ""
        default:
            return nil
        }
    }

    private static func attribute(_ name: String, in tag: String) -> String? { attributes(name, in: tag).first }

    private static func attributes(_ name: String, in tag: String) -> [String] {
        let pattern = "(?i)\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: tag, range: NSRange(tag.startIndex..., in: tag)).compactMap { match in
            (1...3).lazy.compactMap { Range(match.range(at: $0), in: tag) }.first.map { String(tag[$0]) }
        }
    }

    /// The lengths of the runs of backticks in `characters`. With code masked, these are the ones that open none.
    private static func runLengths(_ characters: [Character]) -> Set<Int> {
        Set(characters.split { $0 != "`" }.map(\.count))
    }

    /// A link as code, which reads the same and isn't one. Its backticks are kept apart from a backtick or code beside
    /// it, which they would run into, and are as many as no stray run has, which would pair with them.
    private static func quoted(
        _ link: String, between before: Character?, _ after: Character?, stray: Set<Int>, _ masks: inout Masks
    ) -> String {
        var length = 1
        while stray.contains(length) { length += 1 }
        let fence = String(repeating: "`", count: length)
        let code = masks.mask(fence + link.replacingOccurrences(of: "`", with: "'") + fence)
        return (before == "`" || before == "\u{E001}" ? " " : "") + code + (after == "`" || after == "\u{E000}" ? " " : "")
    }

    /// Links GitHub makes of plain text: a scheme and `//`, `www.`, and `mailto:`. Those that aren't https are quoted as
    /// code, which reads the same and isn't a link; https ones are left alone, and kept from the passes after this.
    private static func bareLinks(_ text: String, _ masks: inout Masks, _ report: inout SafeguardReport) -> String {
        // A link ends at a `]` here: after `[`, GitHub makes no link of an address until the bracket closes, and then makes
        // one of what follows it, so `[https://a.test]http://b.test` taken as one https address would leave the second live.
        let pattern = "(?<![A-Za-z0-9])((?:[A-Za-z][A-Za-z0-9+.\\-]*://|www\\.|mailto:|xmpp:)[^\\s<>\\]\\x{E000}\\x{E001}]+)"
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        var result = text
        let stray = runLengths(Array(text))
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
                let before = range.lowerBound > result.startIndex ? result[result.index(before: range.lowerBound)] : nil
                let after = trailing.first ?? (range.upperBound < result.endIndex ? result[range.upperBound] : nil)
                result.replaceSubrange(range, with: quoted(link, between: before, after, stray: stray, &masks) + trailing)
            }
        }
        return result
    }
}
