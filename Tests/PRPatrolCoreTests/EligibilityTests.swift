import Testing
@testable import PRPatrolCore

private let repository = RepositoryConfig(name: "org/repo")

private func pr(
    author: String = "someone", draft: Bool = false, labels: [String] = ["ready for review"]
) -> PullRequestSummary {
    PullRequestSummary(number: 1, title: "t", author: author, isDraft: draft, labels: labels)
}

private func evaluate(
    _ pr: PullRequestSummary, _ repository: RepositoryConfig = repository, own: OwnPRConfig = OwnPRConfig()
) -> Eligibility {
    Eligibility.evaluate(pr, repository: repository, ownPRs: own, viewer: "Me")
}

@Suite struct EligibilityTests {
    @Test func theLabelIsTheGateForOthers() {
        #expect(evaluate(pr()).isEligible)
        #expect(evaluate(pr(labels: ["Ready For Review"])).isEligible)
        #expect(evaluate(pr(labels: [])).exclusion == "missing the required label")
    }

    @Test func labelMatching() {
        var configured = repository
        configured.requiredLabels = ["a", "b"]
        #expect(!evaluate(pr(labels: ["a"]), configured).isEligible)
        configured.labelMatch = .any
        #expect(evaluate(pr(labels: ["a"]), configured).isEligible)
        #expect(!evaluate(pr(labels: ["c"]), configured).isEligible)
        configured.requiredLabels = []
        #expect(evaluate(pr(labels: []), configured).isEligible)
    }

    @Test func draftsExclusionsAndSkippedAuthors() {
        var configured = repository
        configured.excludedLabels = ["wip"]
        configured.skipAuthors = ["Dependabot"]
        #expect(evaluate(pr(draft: true), configured).exclusion == "draft")
        #expect(evaluate(pr(labels: ["ready for review", "WIP"]), configured).exclusion == "labelled wip")
        #expect(evaluate(pr(author: "dependabot"), configured).exclusion == "author is skipped")
        configured.skipDrafts = false
        #expect(evaluate(pr(draft: true), configured).isEligible)
    }

    @Test func myPRsNeedNoLabelAndIncludeDrafts() {
        var configured = repository
        configured.skipAuthors = ["me"]
        let result = evaluate(pr(author: "me", draft: true, labels: []), configured)
        #expect(result.isMine)
        #expect(result.isEligible)
    }

    @Test func myPRGatesCanBeTurnedOn() {
        var own = OwnPRConfig()
        own.requireLabel = true
        #expect(!evaluate(pr(author: "me", labels: []), own: own).isEligible)
        own.requireLabel = false
        own.includeDrafts = false
        #expect(evaluate(pr(author: "me", draft: true), own: own).exclusion == "draft")
        own.enabled = false
        #expect(!evaluate(pr(author: "me"), own: own).isEligible)
    }
}
