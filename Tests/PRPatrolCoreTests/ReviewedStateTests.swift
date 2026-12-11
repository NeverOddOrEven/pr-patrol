import Foundation
import Testing
@testable import PRPatrolCore

@Suite struct ReviewedStateTests {
    private let ref = PRRef(repo: RepoRef(host: "github.com", owner: "org", name: "one"), number: 1)

    private func world() async throws -> StateStore {
        let state = try StateStore()
        try await state.save(PRRecord(
            ref: ref, summary: PullRequestSummary(number: 1, title: "t", author: "other", headOid: "head"),
            eligibility: Eligibility(isMine: false, exclusion: nil)
        ))
        return state
    }

    private func run(_ id: String, at seconds: TimeInterval, status: RunStatus, head: String = "head", fingerprint: String? = "fp") -> RunRecord {
        var run = RunRecord(
            id: id, prKey: ref.key, harnessId: "h", agent: .claude, mode: .headless, status: status,
            startedAt: Date(timeIntervalSince1970: seconds), headSha: head
        )
        run.fingerprint = fingerprint
        return run
    }

    @Test func modelsRequestedAreOnlyThatAgentsAndOnlyTheOnesNamed() async throws {
        let state = try await world()
        for (id, agent, model) in [("a", AgentKind.copilot, "gpt-5"), ("b", .copilot, "gpt-5"), ("c", .copilot, nil), ("d", .claude, "opus")] {
            var record = run(id, at: 1, status: .posted)
            record.agent = agent
            record.modelRequested = model
            try await state.save(record)
        }
        #expect(try await state.modelsRequested(by: .copilot) == ["gpt-5"])
        #expect(try await state.modelsRequested(by: .grok).isEmpty)
    }

    @Test func findingsWaitUntilALaterRunIsDealtWith() {
        let waiting = run("a", at: 1, status: .findingsReady)
        let failed = run("b", at: 2, status: .failed)
        let cancelled = run("c", at: 3, status: .cancelled)
        #expect(PROverview.standing(of: [waiting, failed, cancelled]).pending?.id == "a")
        // A newer set of findings takes over, and a newer closed run ends the wait.
        #expect(PROverview.standing(of: [waiting, run("d", at: 4, status: .findingsReady)]).pending?.id == "d")
        var closed = run("e", at: 5, status: .finished)
        closed.closedAs = .nothingToPost
        let standing = PROverview.standing(of: [waiting, closed])
        #expect(standing.pending == nil)
        #expect(standing.closure == .nothingToPost)
        // Runs posted before closures were recorded still count as dealt with.
        #expect(PROverview.standing(of: [waiting, run("f", at: 6, status: .posted)]).closure == .posted)
    }

    @Test func markingAnOlderRunDoesNotMoveReviewedStateBack() async throws {
        let state = try await world()
        try await state.save(run("old", at: 1, status: .findingsReady, head: "old-head", fingerprint: "old-fp"))
        try await state.save(run("new", at: 2, status: .findingsReady, head: "new-head", fingerprint: "new-fp"))
        try await state.markReviewed(runID: "new", closedAs: .posted, status: .posted)
        try await state.markReviewed(runID: "old", closedAs: .nothingToPost, status: .finished)
        let pr = try #require(try await state.pr(ref.key))
        #expect(pr.lastReviewedSha == "new-head")
        #expect(pr.lastReviewedFingerprint == "new-fp")
        #expect(try await state.run("old")?.closedAs == .nothingToPost)
    }

    @Test func aNewerRunPostedBeforeClosuresWereKeptStillStandsInTheWay() async throws {
        let state = try await world()
        try await state.save(run("old", at: 1, status: .findingsReady, head: "old-head", fingerprint: "old-fp"))
        try await state.save(run("new", at: 2, status: .posted, head: "new-head", fingerprint: "new-fp"))
        try await state.modifyPR(ref.key) {
            $0.lastReviewedSha = "new-head"
            $0.lastReviewedFingerprint = "new-fp"
        }
        try await state.markReviewed(runID: "old", closedAs: .nothingToPost, status: .finished)
        let pr = try #require(try await state.pr(ref.key))
        #expect(pr.lastReviewedSha == "new-head")
        #expect(pr.lastReviewedFingerprint == "new-fp")
    }

    @Test func aPollKeepsWhatAPostingRecorded() async throws {
        let state = try await world()
        try await state.save(run("a", at: 1, status: .findingsReady))
        var fromPoll = try #require(try await state.pr(ref.key))
        try await state.markReviewed(runID: "a", closedAs: .posted, status: .posted)
        fromPoll.title = "renamed"
        try await state.commit(pr: fromPoll, threads: [], seen: [], events: [], at: Date())
        let pr = try #require(try await state.pr(ref.key))
        #expect(pr.title == "renamed")
        #expect(pr.lastReviewedSha == "head")
    }

    @Test func theChipSaysWhatWasDoneAboutTheFindings() async throws {
        let state = try await world()
        try await state.save(run("a", at: 1, status: .findingsReady))
        func chip() async throws -> PRChip { PRChip.of(try #require(try await state.overviews().first)) }
        #expect(try await chip() == .findingsReady)
        try await state.markReviewed(runID: "a", closedAs: .posted, status: .posted)
        #expect(try await chip() == .reviewed(sha: "head"))
        try await state.save(run("b", at: 2, status: .failed))
        #expect(try await chip() == .failed)
        // Changed content since the review shows as updated, whichever way it was reviewed.
        try await state.modifyPR(ref.key) { $0.diffFingerprint = "other" }
        try await state.save(run("c", at: 3, status: .cancelled))
        #expect(try await chip() == .updatedSinceReview)
    }
}
