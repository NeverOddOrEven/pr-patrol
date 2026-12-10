import Foundation

/// One thing for the author's agent to fix: a finding this review posts, or an open thread from an earlier one.
public struct FixBriefItem: Equatable, Sendable {
    public var location: String
    public var severity: Severity
    public var finding: String
    public var recommendation: String
    public var suggestion: String?
    public var check: String?
    /// For an earlier thread, where it is on GitHub.
    public var link: String?

    public init(
        location: String, severity: Severity, finding: String, recommendation: String = "", suggestion: String? = nil,
        check: String? = nil, link: String? = nil
    ) {
        self.location = location
        self.severity = severity
        self.finding = finding
        self.recommendation = recommendation
        self.suggestion = suggestion
        self.check = check
        self.link = link
    }
}

/// What the fix brief is made from besides the review's own findings. A `PostingInput` that has none writes no brief:
/// the user's own pull requests, where the author is the user, and re-checks and follow-ups, which reply and resolve.
public struct FixBriefInput: Equatable, Sendable {
    public struct Earlier: Equatable, Sendable {
        public var threadID: String
        public var item: FixBriefItem

        public init(threadID: String, item: FixBriefItem) {
            self.threadID = threadID
            self.item = item
        }
    }

    /// `owner/repo#12`.
    public var pullRequest: String
    public var branch: String
    /// PR Patrol's open threads from earlier reviews, as the run saw them.
    public var earlier: [Earlier]

    public init(pullRequest: String, branch: String, earlier: [Earlier] = []) {
        self.pullRequest = pullRequest
        self.branch = branch
        self.earlier = earlier
    }
}

extension FixBriefItem {
    /// An open thread of PR Patrol's, read from the comment it began with. That is the finding as GitHub shows it: its
    /// headline, then Problem, Consequence and Recommendation, a footer and a marker.
    static func earlier(_ thread: ThreadContext, link: String?, severity: Severity?) -> FixBriefItem? {
        guard let first = thread.comments.first else { return nil }
        let lines = first.body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let headline = lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        // "**🟠 High — The title**"
        let bare = headline.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
        var title = bare
        var named: Severity?
        if let dash = bare.range(of: " — ") {
            title = String(bare[dash.upperBound...])
            named = bare[..<dash.lowerBound].split(separator: " ").last.flatMap { Severity(rawValue: $0.lowercased()) }
        }
        var recommendation = ""
        if let start = lines.firstIndex(where: { $0.hasPrefix("**Recommendation:**") }) {
            var taken = [String(lines[start].dropFirst("**Recommendation:**".count))]
            for line in lines[(start + 1)...] {
                if line.trimmingCharacters(in: .whitespaces).isEmpty || line.hasPrefix("<") || line.hasPrefix("**") { break }
                taken.append(line)
            }
            recommendation = taken.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        }
        let place = thread.line.map { "\(thread.path):\($0)" } ?? thread.path
        return FixBriefItem(
            location: place, severity: severity ?? named ?? .medium, finding: title, recommendation: recommendation, link: link
        )
    }
}

extension CommentRenderer {
    /// One item's room in the block: what a single entry may take, so that no one finding fills it.
    private static let fieldLimits = (finding: 400, recommendation: 1_200, suggestion: 2_000, check: 500)

    private static func clip(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    private static func indented(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).joined(separator: "\n   ")
    }

    /// "For your agent": the findings and open threads the author has to deal with, in one block they can hand to their
    /// agent. Added after `body` has packed everything else, into the room left, cut from the lowest severity first, and
    /// left out when not even a few items fit (SPEC §8.1). Its text is the agent's, so it is made safe as an agent block,
    /// @mentions included.
    ///
    /// - Parameters:
    ///   - items: Most severe first.
    ///   - room: What the body has left, in bytes.
    static func fixBrief(
        _ items: [FixBriefItem], pullRequest: String, branch: String, room: Int, tally: SafeguardTally? = nil
    ) -> String? {
        guard !items.isEmpty else { return nil }
        let limit = min(room, bodyLimit / 3)
        // At least a few, or the block says too little to be worth the room.
        let least = min(items.count, 3)
        var count = items.count
        while count >= least {
            // Counted without the tally, so that only the block that is kept is counted.
            if render(items, count: count, pullRequest: pullRequest, branch: branch, tally: nil).utf8.count <= limit {
                return render(items, count: count, pullRequest: pullRequest, branch: branch, tally: tally)
            }
            count -= 1
        }
        return nil
    }

    private static func render(
        _ items: [FixBriefItem], count: Int, pullRequest: String, branch: String, tally: SafeguardTally?
    ) -> String {
        func text(_ value: String, _ limit: Int) -> String {
            clip(safe(value, as: .agentBlock, tally: tally).text, limit)
        }
        func line(_ value: String, _ limit: Int) -> String {
            text(value, limit).split(whereSeparator: \.isNewline).joined(separator: " ")
        }
        var lines = [
            "Fix each item below in \(line(pullRequest, 200)) on the branch \(line(branch, 200)), and confirm each fix with its check.",
            "",
        ]
        for (index, item) in items.prefix(count).enumerated() {
            var entry = "\(index + 1). \(line(item.location, 300)) (\(item.severity.rawValue)) \(line(item.finding, fieldLimits.finding))"
            if let link = item.link { entry += "\n   Thread: \(line(link, 300))" }
            if !item.recommendation.isEmpty { entry += "\n   Recommendation: \(indented(text(item.recommendation, fieldLimits.recommendation)))" }
            if let suggestion = item.suggestion, !suggestion.isEmpty {
                entry += "\n   Suggested change:\n   \(indented(text(suggestion, fieldLimits.suggestion)))"
            }
            if let check = item.check, !check.isEmpty { entry += "\n   Check: \(indented(text(check, fieldLimits.check)))" }
            lines.append(entry)
        }
        let left = items.count - count
        if left > 0 {
            lines.append("")
            lines.append("\(left) more lower-severity \(left == 1 ? "item was" : "items were") left out here. \(left == 1 ? "It is" : "They are") in the review.")
        }
        lines.append("")
        lines.append("When a fix is committed, reply on each thread with the commit that fixes it.")
        return "<details>\n<summary>For your agent</summary>\n\n\(fenced(lines.joined(separator: "\n"), info: "text"))\n\n</details>"
    }
}
