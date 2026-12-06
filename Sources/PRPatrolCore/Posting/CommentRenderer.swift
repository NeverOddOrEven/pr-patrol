import Foundation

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

    private static func sections(_ finding: ReviewFinding) -> [String] {
        [("Problem", finding.problem), ("Consequence", finding.consequence), ("Recommendation", finding.recommendation)]
            .filter { !$0.1.isEmpty }
            .map { "**\($0.0):** \(clean($0.1))" }
    }

    /// - Parameter applicable: Whether GitHub could apply the suggestion to the commented lines.
    public static func inline(_ finding: ReviewFinding, applicable: Bool, footer: String?, marker: Marker) -> String {
        var parts = [headline(finding)] + sections(finding)
        if let suggestion = finding.suggestion {
            let block = fenced(suggestion.replacingOccurrences(of: "<!-- prpatrol", with: "<!-- (prpatrol)"), info: applicable ? "suggestion" : "")
            parts.append(applicable ? block : "**Suggested change:**\n\n\(block)")
        }
        let tail = [footer, marker.text].compactMap { $0 }.joined(separator: "\n")
        return capped(parts.joined(separator: "\n\n"), tail: tail)
    }

    /// A finding listed in the review body.
    public static func listed(_ finding: ReviewFinding, line: Int, marker: Marker) -> String {
        var parts = [headline(finding), "`\(finding.path.replacingOccurrences(of: "`", with: "'")):\(line)`"]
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
    public static func body(summary: String, sections: [(title: String, entries: [String])], footer: String?, marker: Marker) -> String {
        // The findings need room too.
        let summary = capped(clean(summary), tail: "", limit: bodyLimit / 2)
        var text = summary.isEmpty ? "PR Patrol review." : summary
        let tail = [footer, marker.text].compactMap { $0 }.joined(separator: "\n")
        var omitted = 0
        let room = bodyLimit - tail.utf8.count - 200
        for section in sections where !section.entries.isEmpty {
            var heading = "\n\n### \(section.title)"
            for entry in section.entries {
                let addition = "\(heading)\n\n\(entry)"
                if text.utf8.count + addition.utf8.count > room {
                    omitted += 1
                } else {
                    text += addition
                    heading = ""
                }
            }
        }
        if omitted > 0 {
            text += "\n\n**\(omitted) more findings didn't fit here.** They are listed in PR Patrol."
        }
        return capped(text, tail: tail)
    }
}
