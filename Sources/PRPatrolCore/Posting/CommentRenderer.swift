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

    /// Agent text can't be allowed to carry a marker PR Patrol would later believe.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "<!--", with: "&lt;!--").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func headline(_ finding: ReviewFinding) -> String {
        let title = clean(finding.finding).split(whereSeparator: \.isNewline).joined(separator: " ")
        return "**\(emoji(finding.severity)) \(finding.severity.rawValue.capitalized) — \(title)**"
    }

    private static func fenced(_ code: String, info: String) -> String {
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

    static func note(_ later: StackNote) -> String {
        let evidence = clean(later.evidence).split(whereSeparator: \.isNewline).joined(separator: " ")
        var lines = ["> ↗ **Fixed later in the stack, in #\(later.number).**" + (evidence.isEmpty ? "" : " \(evidence)")]
        var matters = "This matters only if this pull request merges without #\(later.number)."
        if !later.without.isEmpty {
            matters += " \(list(later.without)) \(later.without.count == 1 ? "is" : "are") stacked on this too, without the fix."
        }
        lines.append("> \(matters)")
        return lines.joined(separator: "\n")
    }

    private static func sections(_ finding: ReviewFinding) -> [String] {
        [("Problem", finding.problem), ("Consequence", finding.consequence), ("Recommendation", finding.recommendation)]
            .filter { !$0.1.isEmpty }
            .map { "**\($0.0):** \(clean($0.1))" }
    }

    /// - Parameter applicable: Whether GitHub could apply the suggestion to the commented lines.
    public static func inline(
        _ finding: ReviewFinding, applicable: Bool, footer: String?, marker: Marker, later: StackNote? = nil
    ) -> String {
        var parts = [headline(finding)] + (later.map { [note($0)] } ?? []) + sections(finding)
        if let suggestion = finding.suggestion {
            let block = fenced(suggestion.replacingOccurrences(of: "<!-- prpatrol", with: "<!-- (prpatrol)"), info: applicable ? "suggestion" : "")
            parts.append(applicable ? block : "**Suggested change:**\n\n\(block)")
        }
        let tail = [footer, marker.text].compactMap { $0 }.joined(separator: "\n")
        return capped(parts.joined(separator: "\n\n"), tail: tail)
    }

    /// A finding listed in the review body.
    public static func listed(_ finding: ReviewFinding, line: Int, marker: Marker, later: StackNote? = nil) -> String {
        var parts = [headline(finding), "`\(finding.path.replacingOccurrences(of: "`", with: "'")):\(line)`"]
        if let later { parts.append(note(later)) }
        parts += sections(finding)
        if let suggestion = finding.suggestion {
            parts.append("**Suggested change:**\n\n" + fenced(suggestion.replacingOccurrences(of: "<!-- prpatrol", with: "<!-- (prpatrol)"), info: ""))
        }
        // No one finding may be too long to ever fit in a body.
        return capped(parts.joined(separator: "\n\n"), tail: marker.text, limit: bodyLimit / 3)
    }

    public static func fixedReply(sha: String, evidence: String, footer: String?, marker: Marker) -> String {
        capped(
            "✅ Fixed in \(shortSHA(sha)): \(clean(evidence))",
            tail: [footer, marker.text].compactMap { $0 }.joined(separator: "\n")
        )
    }

    /// For a PR Patrol thread a pull request stacked above deals with. The thread stays open.
    public static func laterReply(number: Int, evidence: String, footer: String?, marker: Marker) -> String {
        let evidence = clean(evidence)
        return capped(
            "↗ Addressed in #\(number), which is stacked on this\(evidence.isEmpty ? "." : ": \(evidence)")\n\n"
                + "Left open: the fix isn't on this branch, and matters only if this pull request merges without #\(number).",
            tail: [footer, marker.text].compactMap { $0 }.joined(separator: "\n")
        )
    }

    /// A claim of the description or a commit that the code doesn't bear out, listed in the review body.
    public static func mismatch(_ claim: BriefClaim, marker: Marker) -> String {
        let status = claim.status == .partial ? "Partly found in the code" : "Not found in the code"
        var parts = ["**\(status):** \(oneLine(claim.claim))"]
        let evidence = clean(claim.evidence)
        parts.append("*Claimed in \(source(claim.source)).*" + (evidence.isEmpty ? "" : " \(evidence)"))
        return capped(parts.joined(separator: "\n\n"), tail: marker.text, limit: bodyLimit / 3)
    }

    /// A question for the author, listed in the review body.
    public static func question(_ question: BriefQuestion, marker: Marker) -> String {
        capped(clean(question.question), tail: marker.text, limit: bodyLimit / 3)
    }

    /// A conversation comment proposing a split into a stack (SPEC §8.5).
    public static func splitProposal(_ split: BriefSplit, footer: String?, marker: Marker) -> String {
        let parts = split.parts.enumerated().map { index, part in
            let summary = oneLine(part.summary)
            return "\(index + 1). **\(oneLine(part.title))**" + (summary.isEmpty ? "" : ": \(summary)")
        }
        let head = capped(
            ["### Suggested split into a stack", clean(split.reason), parts.joined(separator: "\n")].joined(separator: "\n\n"),
            tail: "", limit: bodyLimit / 3
        )
        // Capped here, so the whole-body cap below never has to cut through the fence.
        let prompt = capped(split.prompt.replacingOccurrences(of: "<!-- prpatrol", with: "<!-- (prpatrol)"), tail: "", limit: bodyLimit / 2)
        let block = "<details>\n<summary>For your agent</summary>\n\n\(fenced(prompt, info: "text"))\n\n</details>"
        return capped("\(head)\n\n\(block)", tail: [footer, marker.text].compactMap { $0 }.joined(separator: "\n"))
    }

    private static func oneLine(_ text: String) -> String {
        clean(text).split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// "the description", or "commit `abc1234`". The agent wrote it, so anything else is quoted as plain text.
    static func source(_ source: String) -> String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = trimmed.split(separator: " ")
        if words.count == 1, words[0].lowercased() == "description" { return "the description" }
        if words.count == 2, trimmed.lowercased().hasPrefix("commit "), words[1].wholeMatch(of: /[0-9a-fA-F]{4,64}/) != nil {
            return "commit `\(words[1].prefix(12))`"
        }
        let text = oneLine(source).replacingOccurrences(of: "`", with: "'")
        return "\"\(text.count > 80 ? String(text.prefix(80)) + "…" : text)\""
    }

    private static func capped(_ text: String, tail: String, limit: Int = bodyLimit) -> String {
        let room = limit - tail.utf8.count - 100
        var text = text
        if text.utf8.count > room {
            while text.utf8.count > room, !text.isEmpty { text = String(text.prefix(text.count * 9 / 10)) }
            text += "\n\n*(shortened to fit GitHub's limit)*"
        }
        return tail.isEmpty ? text : "\(text)\n\n\(tail)"
    }

    /// The summary, the findings that couldn't be inline under their headings, and the footer.
    /// Entries that don't fit are named in a count rather than dropped without a word.
    /// - Parameter folded: Titles of sections to show collapsed.
    public static func body(
        summary: String, sections: [(title: String, entries: [String])], footer: String?, marker: Marker,
        folded: Set<String> = []
    ) -> String {
        // The findings need room too.
        let summary = capped(clean(summary), tail: "", limit: bodyLimit / 2)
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
        return capped(text, tail: tail)
    }
}
