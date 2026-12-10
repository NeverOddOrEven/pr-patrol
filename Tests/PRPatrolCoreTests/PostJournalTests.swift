import Foundation
import Testing
@testable import PRPatrolCore

/// A post cut short by a quit or crash, as the next start finds it. A test can't kill its own process, so each one
/// leaves what a kill would: the journal row, and the review on GitHub or not.
@Suite(.serialized) struct PostJournalTests {
    private struct World {
        let run: RunWorld
        let posting: PostingService

        init() async throws {
            run = try await RunWorld()
            posting = PostingService(
                paths: run.remote.paths, state: run.state, config: run.config,
                clients: MockClients(mock: run.github), mirrors: run.remote.mirrors
            )
        }

        /// A run whose findings wait, as they do in triage mode.
        func waiting() async throws -> String {
            let id = try await run.coordinator.start(RunRequest(
                prKey: run.key(), overrides: SettingsOverride(mode: .headless, postMode: .triage), attended: false
            )).runID
            _ = try await run.wait(id)
            try await run.idle()
            return id
        }

        /// What a kill between GitHub taking the review and the app noting it leaves.
        func killedAfterGitHubTookIt(_ runID: String) async throws {
            let preview = try await posting.preview(runID: runID)
            let review = try #require(preview.plan.review)
            let pr = try #require(try await run.state.pr(run.key()))
            _ = try await run.github.createReview(review, on: pr.ref)
            try await run.state.beginPost(PostJournalRecord(
                runId: runID, prKey: pr.key, startedAt: Date(), sendsReview: true, repliesPlanned: 0
            ))
        }

        func push(_ text: String) async throws {
            try await run.remote.run("checkout", "--quiet", "pr-1")
            try await run.remote.write(["a.txt": text])
            let head = try await run.remote.commit("more")
            try await run.remote.publish(1)
            try await run.remote.run("checkout", "--quiet", "main")
            try await run.state.modifyPR(run.key()) { $0.headSha = head }
        }

        /// What the next start has: the same state and a service that remembers nothing.
        func restarted() -> PostingService {
            PostingService(
                paths: run.remote.paths, state: run.state, config: run.config,
                clients: MockClients(mock: run.github), mirrors: run.remote.mirrors
            )
        }
    }

    @Test func aReviewThatReachedGitHubIsRecordedAndNotSentAgain() async throws {
        let world = try await World()
        let runID = try await world.waiting()
        try await world.killedAfterGitHubTookIt(runID)
        #expect(try await world.run.state.run(runID)?.status == .findingsReady)

        let found = await world.restarted().recoverInterruptedPosts()
        #expect(found.map(\.runID) == [runID])
        #expect(found.first?.note.contains("had reached GitHub") == true, "\(found)")
        #expect(found.first?.note.contains("Post sends what is left") == false)
        let run = try #require(try await world.run.state.run(runID))
        #expect(run.status == .posted)
        #expect(run.postNote == found.first?.note)
        let records = try await world.run.state.findings(runID: runID)
        #expect(records.map(\.status) == [.posted])
        #expect(records.first?.threadId == "T1001-0")
        #expect(try await world.run.state.threads(prKey: world.run.key()).map(\.origin) == [.prpatrol])
        #expect(try await world.run.state.interruptedPosts().isEmpty)

        // A click afterwards finds nothing left, and GitHub still has the one review.
        let again = try await world.restarted().post(runID: runID)
        #expect(again.reviewID == nil)
        #expect(await world.run.github.reviews.count == 1)
    }

    @Test func aPreviewThatRecordsTheReviewFirstLeavesItKnownToHaveLanded() async throws {
        let world = try await World()
        let runID = try await world.waiting()
        try await world.killedAfterGitHubTookIt(runID)

        // The Findings tab is opened before the start's recovery gets to the journal.
        let restarted = world.restarted()
        _ = try await restarted.preview(runID: runID)
        #expect(try await world.run.state.run(runID)?.status == .posted)
        #expect(try await world.run.state.postJournal(runID: runID)?.stage == .reviewSent)

        let found = await restarted.recoverInterruptedPosts()
        #expect(found.first?.note.contains("had reached GitHub") == true, "\(found)")
        #expect(try await world.run.state.interruptedPosts().isEmpty)
    }

    @Test func aPostThatNeverReachedGitHubIsOfferedAgainAndSendsOnce() async throws {
        let world = try await World()
        let runID = try await world.waiting()
        let pr = try #require(try await world.run.state.pr(world.run.key()))
        try await world.run.state.beginPost(PostJournalRecord(
            runId: runID, prKey: pr.key, startedAt: Date(), sendsReview: true, repliesPlanned: 0
        ))

        let found = await world.restarted().recoverInterruptedPosts()
        #expect(found.first?.note.contains("before they reached GitHub, so nothing was sent") == true, "\(found)")
        #expect(found.first?.note.contains("Post sends what is left") == true)
        #expect(await world.run.github.reviews.isEmpty)
        let run = try #require(try await world.run.state.run(runID))
        #expect(run.status == .findingsReady)
        #expect(run.postNote == found.first?.note)

        let result = try await world.restarted().post(runID: runID)
        #expect(result.inline == 1)
        #expect(await world.run.github.reviews.count == 1)
        #expect(try await world.run.state.interruptedPosts().isEmpty)
    }

    @Test func recoveringTwiceSaysItOnce() async throws {
        let world = try await World()
        let runID = try await world.waiting()
        try await world.killedAfterGitHubTookIt(runID)
        let service = world.restarted()
        #expect(await service.recoverInterruptedPosts().count == 1)
        #expect(await service.recoverInterruptedPosts().isEmpty)
    }

    @Test func aPostWhosePullRequestCannotBeReadWaitsForTheNextStart() async throws {
        let world = try await World()
        let runID = try await world.waiting()
        try await world.killedAfterGitHubTookIt(runID)
        await world.run.github.set(detailError: .invalidResponse("offline"))
        #expect(await world.restarted().recoverInterruptedPosts().isEmpty)
        #expect(try await world.run.state.interruptedPosts().map(\.runId) == [runID])
        await world.run.github.set(detailError: nil)
        #expect(await world.restarted().recoverInterruptedPosts().count == 1)
    }

    @Test func aRunThatCanNoLongerBePostedFromLeavesNoJournalBehind() async throws {
        let world = try await World()
        let runID = try await world.waiting()
        let pr = try #require(try await world.run.state.pr(world.run.key()))
        try await world.run.state.beginPost(PostJournalRecord(
            runId: runID, prKey: pr.key, startedAt: Date(), sendsReview: true, repliesPlanned: 0
        ))
        try FileManager.default.removeItem(at: world.run.remote.paths.runDirectory(for: pr.ref, runID: runID))
        #expect(await world.restarted().recoverInterruptedPosts().isEmpty)
        #expect(try await world.run.state.interruptedPosts().isEmpty)
    }

    @Test func aRunDeletedMeanwhileLeavesNoJournalBehind() async throws {
        let world = try await World()
        let runID = try await world.waiting()
        let pr = try #require(try await world.run.state.pr(world.run.key()))
        try await world.run.state.beginPost(PostJournalRecord(
            runId: runID, prKey: pr.key, startedAt: Date(), sendsReview: true, repliesPlanned: 0
        ))
        try await world.run.state.deleteRun(runID)
        #expect(try await world.run.state.interruptedPosts().isEmpty)
        #expect(await world.restarted().recoverInterruptedPosts().isEmpty)
    }

    @Test func aPostThatEndsLeavesNoJournal() async throws {
        let world = try await World()
        let runID = try await world.waiting()
        _ = try await world.posting.post(runID: runID)
        #expect(try await world.run.state.postJournal(runID: runID) == nil)

        // And so does one that fails with an answer.
        let again = try await World()
        let second = try await again.waiting()
        await again.run.github.set(pendingReview: 1)
        await #expect(throws: PostingError.self) { try await again.posting.post(runID: second) }
        #expect(try await again.run.state.postJournal(runID: second) == nil)
    }

    @Test func aReviewWhoseAnswerWasLostIsRecordedByTheNextLook() async throws {
        let world = try await World()
        let runID = try await world.waiting()
        await world.run.github.loseNextAnswer()
        await #expect(throws: GitHubError.self) { try await world.posting.post(runID: runID) }
        #expect(try await world.run.state.run(runID)?.status == .findingsReady)

        let preview = try await world.posting.preview(runID: runID)
        #expect(preview.plan.findings.map(\.placement) == [.skipped(.alreadyPosted)])
        #expect(try await world.run.state.run(runID)?.status == .posted)
        #expect(try await world.run.state.findings(runID: runID).map(\.status) == [.posted])
        #expect(await world.run.github.reviews.count == 1)
    }

    @Test func repliesCutShortAreOfferedAgainAndSentOnce() async throws {
        let world = try await World()
        let first = try await world.waiting()
        _ = try await world.posting.post(runID: first)
        try await world.push("changed 1\nand more\n")
        let second = try await world.waiting()
        let pr = try #require(try await world.run.state.pr(world.run.key()))
        try await world.run.state.beginPost(PostJournalRecord(
            runId: second, prKey: pr.key, startedAt: Date(), sendsReview: false, repliesPlanned: 1
        ))

        let found = await world.restarted().recoverInterruptedPosts()
        let note = try #require(found.first?.note)
        #expect(note.contains("quit while sending replies"), "\(note)")
        #expect(note.contains("1 reply to fixed threads wasn't sent"), "\(note)")
        #expect(note.contains("Post sends what is left"), "\(note)")
        #expect(await world.run.github.replies.isEmpty)

        let result = try await world.restarted().post(runID: second)
        #expect(result.replied == 1)
        #expect(result.resolved == 1)
        #expect(await world.run.github.reviews.count == 1)
    }

    @Test func aReplyThatWasSentButNotResolvedOnlyResolvesTheNextTime() async throws {
        let world = try await World()
        let first = try await world.waiting()
        _ = try await world.posting.post(runID: first)
        try await world.push("changed 1\nand more\n")
        let second = try await world.waiting()
        // The reply went out and the app died before the thread was resolved.
        let planned = try #require(try await world.posting.preview(runID: second).plan.replies.first)
        let pr = try #require(try await world.run.state.pr(world.run.key()))
        _ = try await world.run.github.reply(toComment: planned.commentID, body: try #require(planned.body), on: pr.ref)
        let result = try await world.restarted().post(runID: second)
        #expect(result.replied == 0)
        #expect(result.resolved == 1)
        #expect(await world.run.github.replies.count == 1)
    }

    @Test func aFindingRecordedButNeverLinkedToItsThreadIsLinkedFromGitHub() async throws {
        let world = try await World()
        let runID = try await world.waiting()
        _ = try await world.posting.post(runID: runID)
        // As a kill between recording the finding and linking it to its thread leaves it.
        var record = try #require(try await world.run.state.findings(runID: runID).first)
        let thread = try #require(record.threadId)
        record.threadId = nil
        record.commentId = nil
        try await world.run.state.save([record])
        try await world.run.state.database.write { try $0.execute(sql: "DELETE FROM threads WHERE threadId = ?", arguments: [thread]) }

        _ = try await world.restarted().preview(runID: runID)
        let linked = try #require(try await world.run.state.findings(runID: runID).first)
        #expect(linked.threadId == thread)
        #expect(linked.commentId != nil)
        #expect(linked.status == .posted)
        #expect(try await world.run.state.threads(prKey: world.run.key()).map(\.threadId) == [thread])
    }
}
