import Foundation

/// How a finding that a pull request stacked above deals with is described.
public struct StackNote: Equatable, Sendable {
    public var number: Int
    public var evidence: String
    /// Pull requests stacked on this one, in other branches of the stack, that don't have the fix.
    public var without: [Int]

    public init(number: Int, evidence: String, without: [Int] = []) {
        self.number = number
        self.evidence = evidence
        self.without = without
    }
}

/// The text PR Patrol posts (SPEC §8.1–8.3).
public enum CommentRenderer {
    /// GitHub refuses longer bodies.
    static let bodyLimit = 65_000

    public static func emoji(_ severity: Severity) -> String {
        switch severity {
        case .critical: "🔴"
        case .high: "🟠"
        case .medium: "🟡"
        case .low: "🔵"
        case .nit: "⚪"
        }
    }

    public static func footer(agent: AgentKind, model: String?) -> String {
        let names = [agent.rawValue, model ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        return "<sub>AI-assisted review · PR Patrol · \(names.replacingOccurrences(of: "<", with: "&lt;"))</sub>"
    }

    /// Trimmed, keeping the indentation that begins a code block.
    static func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Indented this far, the first line begins a code block.
        let indentation = String(text.prefix { $0.isWhitespace }.reversed().prefix { $0 == " " || $0 == "\t" }.reversed())
        return !trimmed.isEmpty && (indentation.contains("\t") || indentation.count >= 4) ? indentation + trimmed : trimmed
    }

    private static func headline(_ finding: ReviewFinding, _ policy: SafeguardPolicy, _ tally: SafeguardTally?) -> String {
        let title = oneLine(finding.finding, policy, tally)
        return "**\(emoji(finding.severity)) \(finding.severity.rawValue.capitalized) — \(title)**"
    }

    static func fenced(_ code: String, info: String) -> String {
        var longest = 0
        var current = 0
        for character in code {
            current = character == "`" ? current + 1 : 0
            longest = max(longest, current)
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return "\(fence)\(info)\n\(code.hasSuffix("\n") ? String(code.dropLast()) : code)\n\(fence)"
    }

    public static func list(_ numbers: [Int]) -> String {
        let names = numbers.map { "#\($0)" }
        guard let last = names.last else { return "" }
        return names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
    }

    static func note(_ later: StackNote, policy: SafeguardPolicy = SafeguardPolicy(), tally: SafeguardTally? = nil) -> String {
        let evidence = oneLine(later.evidence, policy, tally)
        var lines = ["> ↗ **Fixed later in the stack, in #\(later.number).**" + (evidence.isEmpty ? "" : " \(evidence)")]
        var matters = "This matters only if this pull request merges without #\(later.number)."
        if !later.without.isEmpty {
            matters += " \(list(later.without)) \(later.without.count == 1 ? "is" : "are") stacked on this too, without the fix."
        }
        lines.append("> \(matters)")
        return lines.joined(separator: "\n")
    }

    private static func sections(_ finding: ReviewFinding, _ policy: SafeguardPolicy, _ tally: SafeguardTally?) -> [String] {
        [("Problem", finding.problem), ("Consequence", finding.consequence), ("Recommendation", finding.recommendation)]
            .filter { !$0.1.isEmpty }
            .map { "**\($0.0):**" + following($0.1, policy, tally) }
    }

    /// `text` made safe, as what follows a label: after a space, or on lines of its own where it begins with what a
    /// label on the same line would break, as a code block. Empty where nothing is left.
    private static func following(_ text: String, _ policy: SafeguardPolicy, _ tally: SafeguardTally?) -> String {
        let ownLine = GitHubMarkdown.beginsBlock(clean(text))
        let made = safe(text, as: ownLine ? .prose : .continuation, policy: policy, tally: tally).text
        return made.isEmpty ? "" : (ownLine ? "\n\n" : " ") + made
    }

    /// - Parameter applicable: Whether GitHub could apply the suggestion to the commented lines.
    public static func inline(
        _ finding: ReviewFinding, applicable: Bool, footer: String?, marker: Marker, later: StackNote? = nil,
        policy: SafeguardPolicy = SafeguardPolicy(), tally: SafeguardTally? = nil
    ) -> String {
        var parts = [headline(finding, policy, tally)] + (later.map { [note($0, policy: policy, tally: tally)] } ?? [])
            + sections(finding, policy, tally)
        if let suggestion = finding.suggestion {
            let block = fenced(suggestion.replacingOccurrences(of: "<!-- prpatrol", with: "<!-- (prpatrol)"), info: applicable ? "suggestion" : "")
            parts.append(applicable ? block : "**Suggested change:**\n\n\(block)")
        }
        let tail = [footer, marker.text].compactMap { $0 }.joined(separator: "\n")
        return checked(capped(parts.joined(separator: "\n\n"), tail: tail), policy, tally)
    }

    /// A path as the inside of a code span. Nothing checks a path's characters, and git allows line breaks in a file
    /// name: one would end the span and leave the rest as live Markdown.
    static func code(_ path: String) -> String {
        let scalars = path.unicodeScalars.map { scalar -> Character in
            if scalar == "`" { return "'" }
            let breaks = scalar.properties.generalCategory == .control || scalar == "\u{2028}" || scalar == "\u{2029}"
            return breaks ? " " : Character(scalar)
        }
        return String(scalars).replacingOccurrences(of: "<!-- prpatrol", with: "<!-- (prpatrol)")
    }

    /// A finding listed in the review body.
    public static func listed(
        _ finding: ReviewFinding, line: Int, marker: Marker, later: StackNote? = nil,
        policy: SafeguardPolicy = SafeguardPolicy(), tally: SafeguardTally? = nil
    ) -> String {
        var parts = [headline(finding, policy, tally), "`\(code(finding.path)):\(line)`"]
        if let later { parts.append(note(later, policy: policy, tally: tally)) }
        parts += sections(finding, policy, tally)
        if let suggestion = finding.suggestion {
            parts.append("**Suggested change:**\n\n" + fenced(suggestion.replacingOccurrences(of: "<!-- prpatrol", with: "<!-- (prpatrol)"), info: ""))
        }
        // No one finding may be too long to ever fit in a body.
        return capped(parts.joined(separator: "\n\n"), tail: marker.text, limit: bodyLimit / 3)
    }

    public static func fixedReply(
        sha: String, evidence: String, footer: String?, marker: Marker, policy: SafeguardPolicy = SafeguardPolicy(), tally: SafeguardTally? = nil
    ) -> String {
        let body = capped(
            "✅ Fixed in \(shortSHA(sha)):" + following(evidence, policy, tally),
            tail: [footer, marker.text].compactMap { $0 }.joined(separator: "\n")
        )
        return checked(body, policy, tally)
    }

    /// What PR Patrol says to someone who replied to its thread when the code doesn't settle it for them, or when the
    /// finding was wrong. `reply` is the agent's text, or the user's rewrite of it.
    public static func answerReply(
        _ reply: String, footer: String?, marker: Marker, policy: SafeguardPolicy = SafeguardPolicy(), tally: SafeguardTally? = nil
    ) -> String {
        let body = capped(safe(reply, policy: policy, tally: tally).text, tail: [footer, marker.text].compactMap { $0 }.joined(separator: "\n"))
        return checked(body, policy, tally)
    }

    /// For a PR Patrol thread a pull request stacked above deals with. The thread stays open.
    public static func laterReply(
        number: Int, evidence: String, footer: String?, marker: Marker, policy: SafeguardPolicy = SafeguardPolicy(), tally: SafeguardTally? = nil
    ) -> String {
        let evidence = following(evidence, policy, tally)
        let body = capped(
            "↗ Addressed in #\(number), which is stacked on this\(evidence.isEmpty ? "." : ":\(evidence)")\n\n"
                + "Left open: the fix isn't on this branch, and matters only if this pull request merges without #\(number).",
            tail: [footer, marker.text].compactMap { $0 }.joined(separator: "\n")
        )
        return checked(body, policy, tally)
    }

    /// A claim of the description or a commit that the code doesn't bear out, listed in the review body.
    public static func mismatch(
        _ claim: BriefClaim, marker: Marker, policy: SafeguardPolicy = SafeguardPolicy(), tally: SafeguardTally? = nil
    ) -> String {
        let status = claim.status == .partial ? "Partly found in the code" : "Not found in the code"
        var parts = ["**\(status):** \(oneLine(claim.claim, policy, tally))"]
        parts.append("*Claimed in \(source(claim.source, policy, tally)).*" + following(claim.evidence, policy, tally))
        return capped(parts.joined(separator: "\n\n"), tail: marker.text, limit: bodyLimit / 3)
    }

    /// A question for the author, listed in the review body.
    public static func question(
        _ question: BriefQuestion, marker: Marker, policy: SafeguardPolicy = SafeguardPolicy(), tally: SafeguardTally? = nil
    ) -> String {
        capped(safe(question.question, policy: policy, tally: tally).text, tail: marker.text, limit: bodyLimit / 3)
    }

    /// A conversation comment proposing a split into a stack (SPEC §8.5).
    public static func splitProposal(
        _ split: BriefSplit, footer: String?, marker: Marker, policy: SafeguardPolicy = SafeguardPolicy(), tally: SafeguardTally? = nil
    ) -> String {
        let parts = split.parts.enumerated().map { index, part in
            let summary = oneLine(part.summary, policy, tally)
            return "\(index + 1). **\(oneLine(part.title, policy, tally))**" + (summary.isEmpty ? "" : ": \(summary)")
        }
        let head = capped(
            ["### Suggested split into a stack", safe(split.reason, policy: policy, tally: tally).text, parts.joined(separator: "\n")].joined(separator: "\n\n"),
            tail: "", limit: bodyLimit / 3
        )
        // Capped here, so the whole-body cap below never has to cut through the fence. The prompt is for the author's
        // agent, so what is inside the fence is made safe too.
        let prompt = capped(safe(split.prompt, as: .agentBlock, tally: tally).text, tail: "", limit: bodyLimit / 2)
        let block = "<details>\n<summary>For your agent</summary>\n\n\(fenced(prompt, info: "text"))\n\n</details>"
        return checked(capped("\(head)\n\n\(block)", tail: [footer, marker.text].compactMap { $0 }.joined(separator: "\n")), policy, tally)
    }

    private static func oneLine(_ text: String, _ policy: SafeguardPolicy, _ tally: SafeguardTally?) -> String {
        // Joined first, so that the safeguards read the line GitHub will: an image split over two lines is one here.
        safe(text.split(whereSeparator: \.isNewline).joined(separator: " "), as: .continuation, policy: policy, tally: tally).text
    }

    /// "the description", or "commit `abc1234`". The agent wrote it, so anything else is quoted as plain text.
    static func source(
        _ source: String, _ policy: SafeguardPolicy = SafeguardPolicy(), _ tally: SafeguardTally? = nil
    ) -> String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(separator: " ")
        if words.count == 1, words[0].lowercased() == "description" { return "the description" }
        if words.count == 2, trimmed.lowercased().hasPrefix("commit "), words[1].wholeMatch(of: /[0-9a-fA-F]{4,64}/) != nil {
            return "commit `\(words[1].prefix(12))`"
        }
        // Rid of its backticks and shortened before it is made safe: either done afterwards would turn what was left as
        // code into prose.
        let plain = trimmed.replacingOccurrences(of: "`", with: "'").split(whereSeparator: \.isNewline).joined(separator: " ")
        let text = oneLine(plain.count > 80 ? String(plain.prefix(80)) : plain, policy, tally)
        return "\"\(text)\(plain.count > 80 ? "…" : "")\""
    }

    /// A finished body, with what GitHub may still load from it put in the tally.
    private static func checked(_ body: String, _ policy: SafeguardPolicy, _ tally: SafeguardTally?) -> String {
        tally?.add(SafeguardReport(wouldLoad: RenderCheck.wouldLoad(in: body, policy: policy)))
        return body
    }

    private static func capped(_ text: String, tail: String, limit: Int = bodyLimit) -> String {
        let room = limit - tail.utf8.count - 100
        var text = text
        if text.utf8.count > room {
            text = GitHubMarkdown.start(of: text, fitting: room) + "\n\n*(shortened to fit GitHub's limit)*"
        }
        return tail.isEmpty ? text : "\(text)\n\n\(tail)"
    }

    /// The summary, the findings that couldn't be inline under their headings, and the footer.
    /// Entries that don't fit are named in a count rather than dropped without a word.
    /// - Parameters:
    ///   - folded: Titles of sections to show collapsed.
    ///   - fixBrief: Asked last, with the room left in bytes, for a block to go after the other sections; nil leaves it out.
    public static func body(
        summary: String, sections: [(title: String, entries: [String])], footer: String?, marker: Marker,
        folded: Set<String> = [], policy: SafeguardPolicy = SafeguardPolicy(), tally: SafeguardTally? = nil,
        fixBrief: ((Int) -> String?)? = nil
    ) -> String {
        // The findings need room too.
        let summary = capped(safe(summary, policy: policy, tally: tally).text, tail: "", limit: bodyLimit / 2)
        var text = summary.isEmpty ? "PR Patrol review." : summary
        let tail = [footer, marker.text].compactMap { $0 }.joined(separator: "\n")
        var omitted = 0
        let room = bodyLimit - tail.utf8.count - 200
        for section in sections where !section.entries.isEmpty {
            let fold = folded.contains(section.title)
            let closing = fold ? "\n\n</details>" : ""
            var heading = fold
                ? "\n\n<details>\n<summary><b>\(section.title)</b> (\(section.entries.count))</summary>"
                : "\n\n### \(section.title)"
            var opened = false
            for entry in section.entries {
                let addition = "\(heading)\n\n\(entry)"
                if text.utf8.count + addition.utf8.count + closing.utf8.count > room {
                    omitted += 1
                } else {
                    text += addition
                    heading = ""
                    opened = true
                }
            }
            if opened { text += closing }
        }
        if omitted > 0 {
            text += "\n\n**\(omitted) more entries didn't fit here.** They are listed in PR Patrol."
        }
        // After the count above, which it isn't one of, into what is left, so it never pushes anything else out.
        if let block = fixBrief?(room - text.utf8.count - 2) { text += "\n\n\(block)" }
        return checked(capped(text, tail: tail), policy, tally)
    }
}
