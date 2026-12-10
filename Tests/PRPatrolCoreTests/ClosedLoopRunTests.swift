import Foundation
import Testing
@testable import PRPatrolCore

private func contents(_ url: URL) -> String {
    (try? String(contentsOf: url, encoding: .utf8)) ?? ""
}

/// What a run is handed when someone has replied to one of PR Patrol's threads, and what it was handed before.
@Suite(.serialized) struct ClosedLoopRunTests {
    private func seedReply(_ world: RunWorld) async throws {
        let marker = Marker(runID: "r0", findingID: "F1", fingerprint: "fp").text
        await world.github.set(detail: PullRequestDetail(number: 1, threads: [
            ReviewThread(id: "T1", comments: [
                ThreadComment(id: "c1", author: "me", body: "Finding.\n\n" + marker),
                ThreadComment(id: "c2", author: "ana", body: "Done in abc123."),
            ]),
        ]))
        try await world.state.save(ThreadRecord(threadId: "T1", prKey: world.key(), origin: .prpatrol, isResolved: false))
    }

    private func review(_ world: RunWorld) async throws -> RunRecord {
        let run = try await world.wait(try await world.headless())
        try await world.idle()
        return run
    }

    private func prompt(_ world: RunWorld, _ run: RunRecord) -> String {
        contents(world.directory(run.id).appending(path: "prompt.md"))
    }

    private func threads(_ world: RunWorld, _ run: RunRecord) throws -> [ThreadContext] {
        try JSONDecoder().decode(
            [ThreadContext].self, from: Data(contentsOf: world.directory(run.id).appending(path: "context/threads.json"))
        )
    }

    @Test func aRunIsHandedTheReplyAndRecordsWhichCommentItWasAskedAbout() async throws {
        let world = try await RunWorld()
        try await seedReply(world)
        let run = try await review(world)
        #expect(run.repliesAsked == ["T1": "c2"])
        let thread = try #require(try threads(world, run).first)
        #expect(thread.awaitingAnswer && thread.rounds == 0 && !thread.talkToAuthor)
        #expect(prompt(world, run).contains("## Replies to answer"))
        #expect(prompt(world, run).contains("(version 8)"))
        // What was written to the run's record is what the database has.
        #expect(try await world.state.run(run.id)?.repliesAsked == ["T1": "c2"])
    }

    @Test func aReplyARunWasAskedAboutIsNotAskedAboutAgain() async throws {
        let world = try await RunWorld()
        try await seedReply(world)
        _ = try await review(world)
        let second = try await review(world)
        #expect(second.repliesAsked == nil)
        #expect(try threads(world, second).first?.awaitingAnswer == false)
        #expect(!prompt(world, second).contains("## Replies to answer"))
    }

    @Test func aRunCutShortByAQuitDidNotAsk() async throws {
        let world = try await RunWorld()
        try await seedReply(world)
        var cut = RunRecord(
            id: "cut", prKey: world.key(), harnessId: "h", agent: .claude, mode: .headless, effort: "high", context: "default",
            postMode: .comment, status: .interrupted, startedAt: Date().addingTimeInterval(-60), headSha: "abc"
        )
        cut.repliesAsked = ["T1": "c2"]
        try await world.state.save(cut)
        let run = try await review(world)
        #expect(run.repliesAsked == ["T1": "c2"])
        #expect(prompt(world, run).contains("## Replies to answer"))
    }

    @Test func aFailedRunDidAsk() async throws {
        let world = try await RunWorld()
        try await seedReply(world)
        var failed = RunRecord(
            id: "failed", prKey: world.key(), harnessId: "h", agent: .claude, mode: .headless, effort: "high", context: "default",
            postMode: .comment, status: .failed, startedAt: Date().addingTimeInterval(-60), headSha: "abc"
        )
        failed.repliesAsked = ["T1": "c2"]
        try await world.state.save(failed)
        let run = try await review(world)
        #expect(run.repliesAsked == nil)
        #expect(!prompt(world, run).contains("## Replies to answer"))
    }

    @Test func theRoundLimitIsTheRepositorysOwnBeforeTheGlobalOne() async throws {
        let world = try await RunWorld()
        let marker = Marker(runID: "r0", findingID: "F1", fingerprint: "fp").text
        await world.github.set(detail: PullRequestDetail(number: 1, threads: [
            ReviewThread(id: "T1", comments: [
                ThreadComment(id: "c1", author: "me", body: "Finding.\n\n" + marker),
                ThreadComment(id: "c2", author: "ana", body: "No."),
                ThreadComment(id: "c3", author: "me", body: "It is."),
                ThreadComment(id: "c4", author: "ana", body: "It is not."),
            ]),
        ]))
        try await world.state.save(ThreadRecord(threadId: "T1", prKey: world.key(), origin: .prpatrol, isResolved: false))
        try await world.config.update { $0.review.talkToAuthorAfter = 1 }
        let stopped = try await review(world)
        #expect(stopped.repliesAsked == nil)
        let held = try #require(try threads(world, stopped).first)
        #expect(held.rounds == 1 && held.talkToAuthor && !held.awaitingAnswer)

        try await world.config.update { $0.review.talkToAuthorAfter = 1; $0.repositories[0].talkToAuthorAfter = 2 }
        let run = try await review(world)
        #expect(run.repliesAsked == ["T1": "c4"])
        #expect(try threads(world, run).first?.awaitingAnswer == true)
    }

    @Test func nobodyIsAnsweredOnTheUsersOwnPullRequest() async throws {
        let world = try await RunWorld()
        try await seedReply(world)
        try await world.state.modifyPR(world.key()) { $0.isMine = true }
        let run = try await review(world)
        #expect(run.repliesAsked == nil)
        #expect(try threads(world, run).first?.awaitingAnswer == false)
        #expect(!prompt(world, run).contains("## Replies to answer"))
    }

    @Test func aPushSinceTheLastReviewComesWithWhatChanged() async throws {
        let world = try await RunWorld()
        let first = try await review(world)
        #expect(contents(world.directory(first.id).appending(path: "context/since-review.json")).isEmpty)
        #expect(!prompt(world, first).contains("## Since your last review"))

        try await world.remote.run("checkout", "--quiet", "pr-1")
        try await world.remote.write(["a.txt": "changed again\n"])
        let pushed = try await world.remote.commit("more")
        try await world.remote.publish(1)
        try await world.remote.run("checkout", "--quiet", "main")
        try await world.state.modifyPR(world.key()) {
            $0.lastReviewedSha = first.headSha
            $0.headSha = pushed
        }

        let second = try await review(world)
        let patch = contents(world.directory(second.id).appending(path: "context/since-review.patch"))
        #expect(patch.contains("+changed again") && patch.contains("-changed 1"))
        #expect(contents(world.directory(second.id).appending(path: "context/since-review.json")).contains(first.headSha))
        #expect(prompt(world, second).contains("## Since your last review"))
    }
}
