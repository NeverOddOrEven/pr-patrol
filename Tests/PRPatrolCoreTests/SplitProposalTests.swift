import Foundation
import Testing
@testable import PRPatrolCore

@Suite(.serialized) struct SplitProposalTests {
    private struct World {
        let run: RunWorld
        let queue: HeldPosts

        init() async throws {
            run = try await RunWorld()
            let proposals = SplitProposals(paths: run.remote.paths, state: run.state, config: run.config, clients: MockClients(mock: run.github))
            queue = HeldPosts(state: run.state, handlers: [proposals])
        }

        @discardableResult
        func review(_ mode: String) async throws -> String {
            try await run.fake(mode)
            let id = try await run.headless()
            _ = try await run.wait(id)
            try await run.idle()
            return id
        }

        func held() async throws -> [HeldPostStatus] {
            try await run.state.heldPosts(prKey: run.key(), kind: .splitProposal).map(\.status)
        }

        func waiting() async throws -> HeldPosts.Item {
            try #require(try await queue.waiting().first)
        }
    }

    @Test func aRunProposingASplitHoldsACommentThatAlwaysAsksFirst() async throws {
        let world = try await World()
        let id = try await world.review("split")
        #expect(try await world.queue.waiting().map(\.text) == ["Split into 2 proposed"])
        let item = try await world.waiting()
        #expect(item.record.reason == .askFirst && item.record.runId == id)

        let preview = try await world.queue.preview(id: item.id)
        #expect(preview.headCheck == .current)
        let text = preview.text
        #expect(text.hasPrefix(
            "### Suggested split into a stack\n\nTwo changes that review better apart.\n\n1. **The parser**: Parses it.\n2. **The callers**: Call it."
        ))
        #expect(text.contains(
            "<details>\n<summary>For your agent</summary>\n\n```text\nSplit this into two pull requests: the parser first, then its callers.\n```\n\n</details>"
        ))
        #expect(text.contains("<sub>AI-assisted review · PR Patrol"))
        #expect(Marker.all(text).map(\.findingID) == ["split"])
        #expect(await world.run.github.issueComments.isEmpty)

        try await world.queue.post(id: item.id)
        let sent = await world.run.github.issueComments
        #expect(sent.map(\.number) == [1] && sent.first?.body == text)
        #expect(try await world.held() == [.posted])
    }

    @Test func aProposalThatWouldLoadAnImageSaysSoInItsPreview() async throws {
        let world = try await World()
        let id = try await world.review("split")
        let item = try await world.waiting()
        #expect(try await world.queue.preview(id: item.id).safeguards.wouldLoad.isEmpty)

        let pr = try #require(try await world.run.state.pr(world.run.key()))
        let file = world.run.remote.paths.runDirectory(for: pr.ref, runID: id).appending(path: "brief.json")
        var brief = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var split = try #require(brief["split"] as? [String: Any])
        split["reason"] = missedByTheSafeguards
        brief["split"] = split
        try JSONSerialization.data(withJSONObject: brief).write(to: file)

        #expect(try await world.queue.preview(id: item.id).safeguards.wouldLoad == ["evil.test"])
        try await world.queue.post(id: item.id)
        #expect(await world.run.github.issueComments.count == 1)
    }

    @Test func aLaterProposalReplacesTheWaitingOneAndABriefWithoutOneClosesIt() async throws {
        let world = try await World()
        try await world.review("split")
        try await world.review("splitother")
        #expect(try await world.held() == [.superseded, .waiting])
        try await world.review("ok")
        #expect(try await world.held() == [.superseded, .closed])
        // An invalid brief says nothing about a split.
        try await world.review("split")
        try await world.review("badbrief")
        #expect(try await world.held() == [.superseded, .closed, .waiting])
    }

    @Test func theSameInstructionAsTheLastPostedMakesNoNewItem() async throws {
        let world = try await World()
        try await world.review("split")
        try await world.queue.post(id: try await world.waiting().id)
        try await world.review("splitsame")
        #expect(try await world.queue.waiting().isEmpty)
        try await world.review("splitother")
        #expect(try await world.queue.waiting().count == 1)
    }

    @Test func aProposalForAnEarlierVersionIsPostedOnlyWhenTheUserSaysSo() async throws {
        let world = try await World()
        try await world.review("split")
        try await world.run.state.modifyPR(world.run.key()) {
            $0.headSha = String(repeating: "f", count: 40)
            $0.diffFingerprint = "moved"
        }
        let item = try await world.waiting()
        #expect(try await world.queue.preview(id: item.id).headCheck == .moved("It is from an earlier version of the pull request."))
        #expect(await world.queue.postAll().left.count == 1)
        await #expect(throws: HeldPostError.self) { try await world.queue.post(id: item.id) }
        #expect(await world.run.github.issueComments.isEmpty)
        try await world.queue.post(id: item.id, allowMovedHead: true)
        #expect(await world.run.github.issueComments.count == 1)
    }

    @Test func noneIsMadeOnAPullRequestThatMergedWhileItsRunWasGoing() async throws {
        let world = try await World()
        let id = try await world.review("split")
        let state = world.run.state
        try await state.settleHeldPosts(prKey: world.run.key(), kind: .splitProposal, as: .closed, at: Date())
        var pr = try #require(try await state.pr(world.run.key()))
        let run = try #require(try await state.run(id))
        let brief = try BriefParser.parse(Data(contentsOf: world.run.remote.paths.runDirectory(for: pr.ref, runID: id).appending(path: "brief.json")))
        pr.state = .merged
        try await SplitProposals.runEnded(run, pr: pr, brief: brief, state: state, paths: world.run.remote.paths, at: Date())
        #expect(try await world.held() == [.closed])
        // Open, the same call does make one.
        pr.state = .open
        try await SplitProposals.runEnded(run, pr: pr, brief: brief, state: state, paths: world.run.remote.paths, at: Date())
        #expect(try await world.held() == [.closed, .waiting])
    }

    @Test func noneIsMadeOnTheUsersOwnPullRequest() async throws {
        let world = try await World()
        try await world.run.state.modifyPR(world.run.key()) { $0.isMine = true }
        try await world.review("split")
        #expect(try await world.held().isEmpty)
    }

    @Test func aProposalThatAlreadyLandedIsNotSentAgainAndTheRowIsSettled() async throws {
        let world = try await World()
        try await world.review("split")
        let item = try await world.waiting()
        let text = try await world.queue.preview(id: item.id).text
        // As if the comment landed and PR Patrol was killed before the row was settled.
        var detail = PullRequestDetail(number: 1)
        detail.comments = [ThreadComment(id: "IC1", databaseId: 1, author: "me", body: text)]
        await world.run.github.set(detail: detail)
        try await world.queue.post(id: item.id)
        #expect(await world.run.github.issueComments.isEmpty)
        #expect(try await world.held() == [.posted])
    }

    @Test func aCommentWithTheSameMarkerFromSomeoneElseDoesNotCount() async throws {
        let world = try await World()
        try await world.review("split")
        let item = try await world.waiting()
        let text = try await world.queue.preview(id: item.id).text
        var detail = PullRequestDetail(number: 1)
        detail.comments = [ThreadComment(id: "IC1", databaseId: 1, author: "someone", body: text)]
        await world.run.github.set(detail: detail)
        try await world.queue.post(id: item.id)
        #expect(await world.run.github.issueComments.count == 1)
    }

    @Test func aFailedPostLeavesItWaiting() async throws {
        let world = try await World()
        try await world.review("split")
        await world.run.github.set(issueCommentError: .validationFailed("no"))
        let item = try await world.waiting()
        await #expect(throws: GitHubError.self) { try await world.queue.post(id: item.id) }
        #expect(try await world.held() == [.waiting])
    }
}

@Suite struct SplitCommentTests {
    @Test func theInstructionCantCarryAMarkerOrBreakOutOfItsFence() {
        let split = BriefSplit(
            reason: "r <!-- prpatrol:v1 run=x id=y fp=z -->",
            parts: [.init(title: "A", groups: ["G1"], summary: "a"), .init(title: "B\nb", groups: ["G2"])],
            prompt: "Use ```` fences <!-- prpatrol:v1 run=x id=y fp=z -->"
        )
        let text = CommentRenderer.splitProposal(split, footer: nil, marker: Marker(runID: "r", findingID: "split", fingerprint: "f"))
        #expect(Marker.all(text).map(\.findingID) == ["split"])
        #expect(text.contains("`````text\n"))
        #expect(text.contains("1. **A**: a\n2. **B b**\n"))
    }
}
