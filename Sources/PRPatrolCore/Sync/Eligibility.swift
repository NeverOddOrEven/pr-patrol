import Foundation

public struct Eligibility: Equatable, Sendable {
    public var isMine: Bool
    /// Why the PR isn't eligible; nil when it is.
    public var exclusion: String?

    public var isEligible: Bool { exclusion == nil }

    public static func evaluate(
        _ pr: PullRequestSummary,
        repository: RepositoryConfig,
        ownPRs: OwnPRConfig,
        viewer: String
    ) -> Eligibility {
        let isMine = pr.author.caseInsensitiveCompare(viewer) == .orderedSame
        func result(_ exclusion: String?) -> Eligibility { Eligibility(isMine: isMine, exclusion: exclusion) }

        let labels = Set(pr.labels.map { $0.lowercased() })
        let required = repository.requiredLabels.map { $0.lowercased() }
        let labelled = required.isEmpty || (repository.labelMatch == .all
            ? required.allSatisfy(labels.contains)
            : required.contains(where: labels.contains))
        let excluded = repository.excludedLabels.first { labels.contains($0.lowercased()) }

        if isMine {
            guard ownPRs.enabled else { return result("your own PRs are turned off") }
            if pr.isDraft, !ownPRs.includeDrafts { return result("draft") }
            if ownPRs.requireLabel {
                if !labelled { return result("missing the required label") }
                if let excluded { return result("labelled \(excluded)") }
            }
            return result(nil)
        }
        if pr.isDraft, repository.skipDrafts { return result("draft") }
        if !labelled { return result("missing the required label") }
        if let excluded { return result("labelled \(excluded)") }
        if repository.skipAuthors.contains(where: { $0.caseInsensitiveCompare(pr.author) == .orderedSame }) {
            return result("author is skipped")
        }
        return result(nil)
    }
}
