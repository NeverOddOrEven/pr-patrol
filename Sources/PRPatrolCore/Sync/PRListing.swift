import Foundation

public enum PRSort: String, CaseIterable, Identifiable, Sendable {
    case updated = "Recently updated"
    case created = "Newest"
    case repository = "Repository"
    case size = "Largest change"
    /// Worst open finding first (SPEC §11).
    case risk = "Risk"

    public var id: String { rawValue }
}

extension PROverview {
    /// The worst severity among findings that still need something: those waiting or held for a click, and those PR
    /// Patrol posted whose threads are open. Nil when none is known.
    public var riskSeverity: Severity? {
        [pendingRun?.worstSeverity, openSeverity].compactMap { $0 }.min { Severity.allCases.firstIndex(of: $0)! < Severity.allCases.firstIndex(of: $1)! }
    }
}

public enum PRListing {
    /// Whether every word of the query is somewhere in the pull request's title, repository, author, number or labels.
    public static func matches(_ overview: PROverview, query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return true }
        let pr = overview.pr
        let haystack = ([pr.title, pr.repo, pr.author, "#\(pr.number)", String(pr.number)] + pr.labels).joined(separator: "\n")
        return words.allSatisfy { haystack.localizedCaseInsensitiveContains($0) }
    }

    /// Pinned pull requests first, then the chosen order. Ties keep the order they came in. The pull requests of a
    /// stack that are listed stay together, from the bottom up, where the first of them would have come.
    public static func order(_ overviews: [PROverview], by sort: PRSort, keeping stacks: [PRStack] = []) -> [PROverview] {
        func size(_ overview: PROverview) -> Int {
            overview.pr.diffSummary.map { $0.additions + $0.deletions } ?? -1
        }
        let sorted = overviews.enumerated().sorted { left, right in
            let (a, b) = (left.element, right.element)
            if a.preferences.pinned != b.preferences.pinned { return a.preferences.pinned }
            switch sort {
            case .updated:
                if a.pr.updatedAt != b.pr.updatedAt { return a.pr.updatedAt > b.pr.updatedAt }
            case .created:
                if a.pr.createdAt != b.pr.createdAt { return a.pr.createdAt > b.pr.createdAt }
            case .repository:
                let order = a.pr.repo.localizedCaseInsensitiveCompare(b.pr.repo)
                if order != .orderedSame { return order == .orderedAscending }
                if a.pr.number != b.pr.number { return a.pr.number < b.pr.number }
            case .size:
                if size(a) != size(b) { return size(a) > size(b) }
            case .risk:
                // Worst severity first, then the larger change, then the one that has waited longest. A pull request
                // with no findings known comes after every one with findings.
                func rank(_ overview: PROverview) -> Int { overview.riskSeverity.flatMap { Severity.allCases.firstIndex(of: $0) } ?? Severity.allCases.count }
                if rank(a) != rank(b) { return rank(a) < rank(b) }
                if size(a) != size(b) { return size(a) > size(b) }
                if a.pr.createdAt != b.pr.createdAt { return a.pr.createdAt < b.pr.createdAt }
            }
            return left.offset < right.offset
        }.map(\.element)
        guard !stacks.isEmpty else { return sorted }

        let listed = Dictionary(sorted.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var stackOf: [String: Int] = [:]
        for (index, stack) in stacks.enumerated() {
            for member in stack.members { stackOf[member.key] = index }
        }
        var placed: Set<Int> = []
        var result: [PROverview] = []
        for overview in sorted {
            guard let index = stackOf[overview.id] else {
                result.append(overview)
                continue
            }
            if placed.insert(index).inserted {
                result += stacks[index].members.compactMap { listed[$0.key] }
            }
        }
        return result
    }
}

extension DiffSummary {
    /// "+120 −8 · 5 files", for a list row.
    public var sizeLine: String {
        "+\(additions) −\(deletions) · \(files) file\(files == 1 ? "" : "s")"
    }
}
