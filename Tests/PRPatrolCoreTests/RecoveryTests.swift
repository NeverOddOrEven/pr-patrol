import Foundation
import Testing
@testable import PRPatrolCore

private func run(status: RunStatus, head: String) -> RunRecord {
    RunRecord(
        id: "r", prKey: "github.com/o/r#1", harnessId: "h", harnessSha: "s", agent: .claude, mode: .interactive,
        effort: "high", context: "default", postMode: .comment, status: status, startedAt: Date(), headSha: head
    )
}

private func pr(head: String, state: PullRequestState = .open) -> PRRecord {
    var record = PRRecord(
        ref: PRRef(repo: RepoRef(host: "github.com", owner: "o", name: "r"), number: 1),
        summary: PullRequestSummary(number: 1, title: "t", author: "a", headOid: head, baseRefName: "main", baseOid: "b"),
        eligibility: Eligibility(isMine: false, exclusion: nil)
    )
    record.state = state
    return record
}

@Suite struct HeadDriftTests {
    @Test func aPushDuringAnActiveRunIsDrift() {
        #expect(HeadDrift.of(run: run(status: .running, head: "aaa"), pr: pr(head: "bbb")) == HeadDrift(reviewing: "aaa", current: "bbb"))
    }

    @Test func nothingIsReportedWhenTheHeadIsTheSameTheRunIsOverOrThePullRequestIsClosed() {
        #expect(HeadDrift.of(run: run(status: .running, head: "aaa"), pr: pr(head: "aaa")) == nil)
        #expect(HeadDrift.of(run: run(status: .findingsReady, head: "aaa"), pr: pr(head: "bbb")) == nil)
        #expect(HeadDrift.of(run: run(status: .running, head: "aaa"), pr: pr(head: "bbb", state: .closed)) == nil)
        #expect(HeadDrift.of(run: run(status: .running, head: ""), pr: pr(head: "bbb")) == nil)
    }
}

@Suite struct FixRequestTests {
    @Test func theMessageIsOneLineOfPlainTextWithTheProblemInIt() {
        let text = FixRequest.message(problem: "line one\nline two\u{1B}[31m\r\n\"summary\" is missing")
        #expect(!text.contains("\n"))
        #expect(!text.contains("\r"))
        #expect(!text.contains("\u{1B}"))
        #expect(text.contains("line one line two [31m \"summary\" is missing"))
        #expect(text.contains(".prpatrol/findings.json"))
    }

    @Test func aBadBriefNamesItsOwnFileAndFormat() {
        let text = FixRequest.message(problem: "overview is empty.", file: .brief)
        #expect(text.contains(".prpatrol/brief.json: overview is empty."))
        #expect(text.contains("Change Brief format"))
    }

    @Test func aLongProblemIsCut() {
        let text = FixRequest.message(problem: String(repeating: "x", count: 5_000))
        #expect(text.count < FixRequest.limit + 300)
        #expect(text.contains("…"))
    }
}

@Suite struct LogTailTests {
    @Test func readsTheEndRedactedAndWithoutControlCharacters() throws {
        let temporary = try TemporaryDirectory()
        let token = "ghp_" + String(repeating: "a", count: 36)
        let body = (0..<400).map { "old line \($0)" }.joined(separator: "\n") + "\nfailed with \(token)\u{1B}[0m\nlast line"
        try temporary.write(body, to: "stderr.log")
        let tail = try #require(LogTail.read(temporary.path("stderr.log"), bytes: 200, redactor: Redactor()))
        #expect(tail.hasSuffix("last line"))
        #expect(!tail.contains(token))
        #expect(tail.contains(Redactor.placeholder))
        #expect(!tail.contains("\u{1B}"))
        #expect(!tail.contains("old line 0\n"))
        #expect(tail.utf8.count <= 220)
    }

    @Test func aMissingOrEmptyFileHasNoTail() throws {
        let temporary = try TemporaryDirectory()
        #expect(LogTail.read(temporary.path("nope.log"), redactor: Redactor()) == nil)
        try temporary.write("", to: "empty.log")
        #expect(LogTail.read(temporary.path("empty.log"), redactor: Redactor()) == nil)
    }
}

@Suite struct BatchTests {
    @Test func aBatchReviewsEachInATerminalAndHoldsItsFindingsByDefault() {
        let batch = BatchReview(prKeys: ["a#1", "b#2", "a#1"], harnessID: "deep-review")
        #expect(batch.prKeys == ["a#1", "b#2"])
        #expect(batch.requests.map(\.prKey) == ["a#1", "b#2"])
        for request in batch.requests {
            #expect(request.attended)
            #expect(request.overrides.mode == nil)
            #expect(request.overrides.postMode == .triage)
            #expect(request.harnessID == "deep-review")
        }
        #expect(BatchReview(prKeys: ["a#1"], agent: .copilot, postMode: .comment).requests.first?.overrides.agent == .copilot)
    }

    @Test func aBatchRunPostsNothingOnItsOwn() async throws {
        let world = try await RunWorld(prs: [1])
        let posting = PostingService(
            paths: world.remote.paths, state: world.state, config: world.config,
            clients: MockClients(mock: world.github), mirrors: world.remote.mirrors
        )
        var request = try #require(BatchReview(prKeys: [world.key(1)]).requests.first)
        // Headless here only so that the fake agent's findings are judged when it exits.
        request.attended = false
        request.overrides.mode = .headless
        let id = try await world.coordinator.start(request).runID
        _ = try await world.wait(id)
        try await world.idle()
        let snapshot = try #require(await world.coordinator.findings(runID: id))
        guard case .held = await posting.automatic(snapshot) else {
            Issue.record("a batch run posted by itself")
            return
        }
        #expect(await world.github.reviews.isEmpty)
    }
}

@Suite struct QueueTests {
    @Test func waitingRunsAreOrderedAndCancellingOneFreesItsPlaceWithoutStartingIt() async throws {
        let world = try await RunWorld(prs: [1, 2, 3, 4])
        try await world.fake("slow")
        try await world.config.update { $0.review.maxConcurrent = 1 }
        let first = try await world.headless(1)
        _ = try await world.wait(first) { $0.status == .running }
        let second = try await world.headless(2)
        let third = try await world.headless(3)
        let fourth = try await world.headless(4)
        for _ in 0..<200 where await world.coordinator.queue().count < 3 { try await Task.sleep(for: .milliseconds(25)) }

        let order = await world.coordinator.queue()
        #expect(Set(order.map(\.runID)) == [second, third, fourth])
        #expect(order.map(\.position) == [1, 2, 3])
        let middle = try #require(order.dropFirst().first)

        await world.coordinator.cancel(runID: middle.runID)
        #expect(try await world.wait(middle.runID).status == .cancelled)
        let after = await world.coordinator.queue()
        #expect(after.map(\.position) == [1, 2])
        #expect(!after.map(\.runID).contains(middle.runID))
        // It never ran, so the agent never wrote any output.
        let ref = try #require(try await world.state.pr(world.key(1)))
        let directory = world.remote.paths.runDirectory(for: PRRef(repo: ref.ref.repo, number: Int(middle.prKey.split(separator: "#").last ?? "") ?? 0), runID: middle.runID)
        #expect(!FileManager.default.fileExists(atPath: RunArtifacts(directory).stream.path))

        await world.coordinator.cancelAll()
        try await world.idle()
        #expect(await world.coordinator.queue().isEmpty)
    }
}

@Suite struct PendingReviewWarningTests {
    @Test func reportsAPendingReviewAndIsQuietOtherwiseOrOnFailure() async throws {
        let world = try await RunWorld(prs: [1])
        let posting = PostingService(
            paths: world.remote.paths, state: world.state, config: world.config,
            clients: MockClients(mock: world.github), mirrors: world.remote.mirrors
        )
        #expect(await posting.hasPendingReview(prKey: world.key(1)) == false)
        await world.github.set(pendingReview: 9)
        #expect(await posting.hasPendingReview(prKey: world.key(1)) == true)
        #expect(await posting.hasPendingReview(prKey: "github.com/none/none#1") == false)
    }
}
