import Foundation
import Testing
@testable import PRPatrolCore

/// The gate, the confidence floor, held reviews in Ready to Post, and the ones that post on their own.
@Suite(.serialized) struct AutopilotPostingTests {
    private struct World {
        let run: RunWorld
        let clock = TestClock()
        let posting: PostingService
        let held: HeldPosts
        let retries: HeldReviewRetries

        init(gate: Bool = false, floor: Double? = nil, prs: [Int] = [1]) async throws {
            run = try await RunWorld(prs: prs)
            try await run.config.update {
                var autopilot = RepositoryAutopilot(enabled: true)
                autopilot.gate = gate
                $0.repositories[0].autopilot = autopilot
                $0.autopilot.confidenceFloor = floor
            }
            let clock = clock
            let posting = PostingService(
                paths: run.remote.paths, state: run.state, config: run.config,
                clients: MockClients(mock: run.github), mirrors: run.remote.mirrors, now: { clock.now }
            )
            self.posting = posting
            held = HeldPosts(
                state: run.state,
                handlers: [ReviewPosts(paths: run.remote.paths, state: run.state, config: run.config, posting: posting)],
                now: { clock.now }
            )
            retries = HeldReviewRetries(state: run.state, heldPosts: held, posting: posting, now: { clock.now })
        }

        func review(_ trigger: RunTrigger = .autopilot, number: Int = 1) async throws -> FindingsSnapshot {
            let id = try await run.coordinator.start(RunRequest(
                prKey: run.key(number), overrides: SettingsOverride(mode: .headless, postMode: .comment), attended: false,
                trigger: trigger
            )).runID
            _ = try await run.wait(id)
            try await run.idle()
            return try #require(await run.coordinator.findings(runID: id))
        }

        /// A thread PR Patrol opened earlier, which the next review finds fixed: it replies there and resolves it.
        func seedFixedThread() async throws {
            let marker = Marker(runID: "r0", findingID: "F1", fingerprint: "fp1").text
            let detail = PullRequestDetail(number: 1, threads: [ReviewThread(id: "T1", path: "a.txt", line: 1, comments: [
                ThreadComment(id: "c1", databaseId: 501, author: "me", body: "**high** Something is wrong\n\n" + marker),
            ])])
            await run.github.set(detail: detail)
            try await run.state.save(ThreadRecord(threadId: "T1", prKey: run.key(), origin: .prpatrol, isResolved: false))
            try await run.state.modifyPR(run.key()) { $0.detail = detail }
            try await run.state.save([FindingRecord(
                runId: "r0", findingId: "F1", prKey: run.key(), fingerprint: "fp1", path: "a.txt", requestedLine: 1,
                severity: .high, category: "correctness", quote: "changed 1", status: .posted, threadId: "T1"
            )])
        }

        /// Reviews GitHub kept. The mock also counts the requests it refused, in `reviews`.
        func landed() async -> Int { await run.github.details[1]?.reviews.count ?? 0 }

        func rows(_ status: HeldPostStatus = .waiting) async throws -> [HeldPostRecord] {
            try await run.state.heldPosts(status: status).filter { $0.kind == .review }
        }

        /// Replaces what the run found, as the agent could have: the fake agent states no confidence.
        func found(_ runID: String, _ findings: [ReviewFinding]) async throws {
            let pr = try #require(try await run.state.pr(run.key()))
            let dir = run.remote.paths.runDirectory(for: pr.ref, runID: runID)
            let first = try #require(try FindingsParser.parse(Data(contentsOf: dir.appending(path: "findings.json"))).findings.first)
            let document = FindingsDocument(summary: "Mixed.", findings: findings.map { found in
                var finding = first
                finding.id = found.id
                finding.finding = found.finding
                finding.confidence = found.confidence
                if !found.problem.isEmpty { finding.problem = found.problem }
                // "x" stands for the line the diff really has; another quote isn't in it, so it goes in the body.
                finding.quote = found.quote == "x" ? first.quote : found.quote
                return finding
            })
            try JSONEncoder().encode(document).write(to: dir.appending(path: "findings.json"))
        }
    }

    private func finding(_ id: String, confidence: Double?, quote: String = "x", problem: String = "") -> ReviewFinding {
        ReviewFinding(
            id: id, path: "a.txt", line: 1, quote: quote, severity: .high, finding: "Title \(id) @someone", problem: problem,
            confidence: confidence
        )
    }

    /// An automatic review, one of whose findings would load an image from `evil.test`.
    private func reviewThatWouldLoad(
        _ world: World, _ trigger: RunTrigger = .autopilot, problem: String = missedByTheSafeguards
    ) async throws -> FindingsSnapshot {
        let snapshot = try await world.review(trigger)
        try await world.found(snapshot.runID, [finding("F1", confidence: nil), finding("F2", confidence: nil, problem: problem)])
        return snapshot
    }

    // MARK: What would load from outside the allowed domains

    @Test func anAutomaticReviewThatWouldLoadAnImageIsHeldWholeAndNothingIsSent() async throws {
        let world = try await World()
        let snapshot = try await reviewThatWouldLoad(world)
        guard case .held(let why) = await world.posting.automatic(snapshot) else {
            Issue.record("posted")
            return
        }
        #expect(why.contains("evil.test") && why.contains("nothing was posted"))
        #expect(await world.run.github.reviews.isEmpty)
        let row = try #require(try await world.rows().first)
        #expect(row.reason == .renderCheck && row.detail == "evil.test" && row.retryUntil == nil)
        #expect(row.label == "it may load from elsewhere (evil.test)")
        #expect(try await world.run.state.run(snapshot.runID)?.status == .findingsReady)

        // Its preview names what would load, and the click sends it all the same.
        let item = try #require(try await world.held.waiting().first)
        #expect(try await world.held.preview(id: item.id).safeguards.wouldLoad == ["evil.test"])
        try await world.held.post(id: item.id)
        #expect(await world.landed() == 1)
        #expect(try await world.rows().isEmpty)
    }

    @Test func aRunTheUserStartedIsHeldTooWhenItWouldPostOnItsOwn() async throws {
        let world = try await World()
        let snapshot = try await reviewThatWouldLoad(world, .manual)
        guard case .held = await world.posting.automatic(snapshot) else {
            Issue.record("posted")
            return
        }
        #expect(await world.run.github.reviews.isEmpty)
        #expect(try await world.rows().first?.reason == .renderCheck)
    }

    @Test func anImageFromADomainTheUserAllowsHoldsNothing() async throws {
        let world = try await World()
        try await world.run.config.update { $0.review.imageDomains = ["evil.test"] }
        let snapshot = try await reviewThatWouldLoad(world, problem: "![x](https://evil.test/a.png)")
        guard case .posted = await world.posting.automatic(snapshot) else {
            Issue.record("held")
            return
        }
        #expect(try await world.rows().isEmpty)
    }

    @Test func aPostTheUserClicksGoesOutAndItsNoteNamesWhatWouldLoad() async throws {
        let world = try await World()
        let snapshot = try await reviewThatWouldLoad(world)
        let result = try await world.posting.post(runID: snapshot.runID)
        #expect(await world.landed() == 1)
        #expect(result.summary.contains("may load from outside review.imageDomains (evil.test)"))
    }

    @Test func aHitIsSaidRatherThanAPendingReviewWhichWouldPromiseAPost() async throws {
        let world = try await World()
        await world.run.github.set(pendingReview: 77)
        let snapshot = try await reviewThatWouldLoad(world)
        _ = await world.posting.automatic(snapshot)
        let row = try #require(try await world.rows().first)
        #expect(row.reason == .renderCheck && row.retryUntil == nil)
    }

    @Test func aHeldReviewTriedAgainIsReadAgain() async throws {
        let world = try await World()
        await world.run.github.set(pendingReview: 77)
        let snapshot = try await reviewThatWouldLoad(world, problem: "Plain.")
        _ = await world.posting.automatic(snapshot)
        #expect(try await world.rows().first?.reason == .pendingReview)

        // What would be posted changes while it waits.
        try await world.found(snapshot.runID, [finding("F1", confidence: nil, problem: missedByTheSafeguards)])
        await world.run.github.set(pendingReview: nil)
        let report = await world.retries.afterPoll()
        #expect(report.posted.isEmpty && report.nowWaiting.map(\.label) == ["it may load from elsewhere (evil.test)"])
        #expect(await world.run.github.reviews.isEmpty)
    }

    // MARK: The gate

    @Test func theGateHoldsAnAutomaticReviewInReadyToPostAndNothingGoesToGitHub() async throws {
        let world = try await World(gate: true)
        let snapshot = try await world.review()
        guard case .held(let why) = await world.posting.automatic(snapshot) else {
            Issue.record("posted")
            return
        }
        #expect(why.contains("gate"))
        #expect(await world.run.github.reviews.isEmpty)
        let row = try #require(try await world.rows().first)
        #expect(row.reason == .gate && row.runId == snapshot.runID && row.retryUntil == nil)
        #expect(row.headSha == (try await world.run.state.run(snapshot.runID))?.headSha)
        #expect(try await world.run.state.run(snapshot.runID)?.status == .findingsReady)

        // Its text and its click.
        let item = try #require(try await world.held.waiting().first)
        #expect(item.text.hasPrefix("Review: 1 finding"))
        let preview = try await world.held.preview(id: item.id)
        #expect(preview.headCheck == .current && preview.text.contains("\"event\""))
        try await world.held.post(id: item.id)
        #expect(await world.run.github.reviews.count == 1)
        #expect(try await world.run.state.run(snapshot.runID)?.status == .posted)
        #expect(try await world.rows().isEmpty)
        #expect(try await world.rows(.posted).count == 1)
    }

    // MARK: Merged or closed pull requests

    @Test(arguments: [true, false])
    func nothingPostsOnItsOwnToAMergedPullRequestNorWaitsInReadyToPost(known: Bool) async throws {
        for gate in [false, true] {
            let world = try await World(gate: gate)
            let snapshot = try await world.review()
            await world.run.github.set(detail: PullRequestDetail(number: 1, state: .merged))
            if known { try await world.run.state.modifyPR(world.run.key()) { $0.state = .merged } }
            guard case .held(let why) = await world.posting.automatic(snapshot) else {
                Issue.record("posted")
                return
            }
            #expect(why.contains("isn't open"))
            #expect(await world.run.github.reviews.isEmpty)
            #expect(try await world.rows().isEmpty)
            #expect(try await world.run.state.run(snapshot.runID)?.status == .findingsReady)
        }
    }

    @Test func aPendingReviewOnAMergedPullRequestMakesNoRowEither() async throws {
        let world = try await World()
        let snapshot = try await world.review()
        await world.run.github.set(pendingReview: 77)
        await world.run.github.set(detail: PullRequestDetail(number: 1, state: .closed))
        guard case .held = await world.posting.automatic(snapshot) else {
            Issue.record("posted")
            return
        }
        #expect(try await world.rows().isEmpty)
    }

    @Test func aHeldReviewOfAPullRequestThatMergedSinceIsNotPostedByAClickInReadyToPost() async throws {
        let world = try await World(gate: true)
        _ = await world.posting.automatic(try await world.review())
        let item = try #require(try await world.held.waiting().first)
        await world.run.github.set(detail: PullRequestDetail(number: 1, state: .merged))
        await #expect(throws: HeldPostError.self) { try await world.held.post(id: item.id) }
        #expect(await world.run.github.reviews.isEmpty)

        // A start closes what still waits there once the merge is known.
        #expect(try await world.run.state.closeHeldPostsOfClosedPRs(at: world.clock.now) == 0)
        try await world.run.state.modifyPR(world.run.key()) { $0.state = .merged }
        #expect(try await world.run.state.closeHeldPostsOfClosedPRs(at: world.clock.now) == 1)
        #expect(try await world.rows().isEmpty)
        #expect(try await world.rows(.closed).count == 1)
    }

    @Test func aClickInTheFindingsTabStillPostsToAMergedPullRequest() async throws {
        let world = try await World(gate: true)
        let snapshot = try await world.review()
        await world.run.github.set(detail: PullRequestDetail(number: 1, state: .merged))
        _ = try await world.posting.post(runID: snapshot.runID)
        #expect(await world.run.github.reviews.count == 1)
    }

    // MARK: Replies that didn't go

    @Test func aReplyGitHubDidNotTakeIsHeldAndSentAfterALaterPollWithoutASecondReview() async throws {
        let world = try await World()
        try await world.seedFixedThread()
        let snapshot = try await world.review()
        await world.run.github.set(replyError: .server(status: 502, message: "bad gateway"))
        guard case .posted(let result) = await world.posting.automatic(snapshot) else {
            Issue.record("held, though the review landed")
            return
        }
        #expect(result.unsentReplies == 1 && result.replied == 0)
        #expect(await world.landed() == 1)
        #expect(try await world.run.state.run(snapshot.runID)?.status == .posted)
        let row = try #require(try await world.rows().first)
        #expect(row.reason == .postFailed && row.payload == HeldPostRecord.owesReplies)
        #expect(row.retryUntil == world.clock.now.addingTimeInterval(PostingService.retryWindow))
        // A start doesn't take the row for one a kill left behind, though its run is posted.
        #expect(try await world.run.state.settleStaleHeldReviews(at: world.clock.now) == 0)

        // Failing again keeps the day it has, and with nothing landing says held.
        world.clock.advance(3600)
        #expect(await world.retries.afterPoll().posted.isEmpty)
        #expect(try await world.rows().first?.retryUntil == row.retryUntil)
        let run = try #require(try await world.run.state.run(snapshot.runID))
        guard case .held = await world.posting.attempt(run) else {
            Issue.record("posted, though nothing went")
            return
        }
        #expect(try await world.rows().count == 1)

        await world.run.github.set(replyError: nil)
        #expect(await world.retries.afterPoll().posted.map(\.id) == [row.id])
        #expect(await world.run.github.replies.count == 1)
        #expect(await world.run.github.resolved == ["T1"])
        #expect(await world.landed() == 1)
        #expect(try await world.rows().isEmpty)
    }

    @Test func aClickWhoseReplyFailsSaysSoAndKeepsTheItemForWhatIsLeft() async throws {
        let world = try await World(gate: true)
        try await world.seedFixedThread()
        _ = await world.posting.automatic(try await world.review())
        let item = try #require(try await world.held.waiting().first)
        await world.run.github.set(replyError: .forbidden("Resource not accessible"))
        await #expect(throws: HeldPostError.self) { try await world.held.post(id: item.id) }
        #expect(await world.landed() == 1)
        #expect(try await world.rows().count == 1)

        await world.run.github.set(replyError: nil)
        try await world.held.post(id: item.id)
        #expect(await world.run.github.replies.count == 1)
        #expect(await world.landed() == 1)
        #expect(try await world.rows().isEmpty)
    }

    @Test func aResolveThatFailsAfterItsReplyIsHeldOnlyWhenTheFailureCanPass() async throws {
        let world = try await World()
        try await world.seedFixedThread()
        await world.run.github.set(resolveError: .server(status: 502, message: "bad gateway"))
        _ = await world.posting.automatic(try await world.review())
        #expect(await world.run.github.replies.count == 1)
        #expect(try await world.rows().first?.reason == .postFailed)
        await world.run.github.set(resolveError: nil)
        #expect(await world.retries.afterPoll().posted.count == 1)
        // Only the resolve was left.
        #expect(await world.run.github.replies.count == 1)
        #expect(await world.run.github.resolved == ["T1"])
        #expect(try await world.rows().isEmpty)

        let other = try await World()
        try await other.seedFixedThread()
        await other.run.github.set(resolveError: .forbidden("Resource not accessible"))
        guard case .posted(let result) = await other.posting.automatic(try await other.review()) else {
            Issue.record("held")
            return
        }
        #expect(result.unsentReplies == 0 && result.warnings.contains { $0.contains("couldn't resolve") })
        #expect(try await other.rows().isEmpty)
    }

    // MARK: The Findings tab's choices

    @Test func aHeldReviewPostedFromReadyToPostLeavesOutWhatTheFindingsTabLeftOut() async throws {
        let world = try await World(gate: true)
        let snapshot = try await world.review()
        _ = await world.posting.automatic(snapshot)
        let finding = try #require(snapshot.document?.findings.first)
        var triage = Triage()
        triage.choose(about: finding) { $0.excludedFindings.insert(finding.id) }
        try await world.run.state.saveTriage(triage, runID: snapshot.runID, at: Date())

        let item = try #require(try await world.held.waiting().first)
        #expect(try await !world.held.preview(id: item.id).text.contains(finding.finding))
        #expect(try await world.posting.preview(runID: snapshot.runID).plan.findings.first?.placement == .skipped(.triagedOut))
        try await world.held.post(id: item.id)
        let sent = await world.run.github.reviews
        #expect(sent.allSatisfy { $0.comments.isEmpty && !$0.body.contains(finding.finding) })
    }

    @Test func aRetryAfterAPollSendsAFindingAsTheUserRewroteIt() async throws {
        let world = try await World()
        await world.run.github.set(pendingReview: 77)
        let snapshot = try await world.review()
        _ = await world.posting.automatic(snapshot)
        let finding = try #require(snapshot.document?.findings.first)
        var edited = finding
        edited.finding = "Reworded by hand"
        var triage = Triage()
        triage.choose(about: finding) { $0.edits[finding.id] = edited }
        try await world.run.state.saveTriage(triage, runID: snapshot.runID, at: Date())

        await world.run.github.set(pendingReview: nil)
        #expect(await world.retries.afterPoll().posted.count == 1)
        let review = try #require(await world.run.github.reviews.first)
        let text = review.body + review.comments.map(\.body).joined()
        #expect(text.contains("Reworded by hand") && !text.contains(finding.finding))
    }

    @Test func choicesThatCanNoLongerBeReadHoldThePostRatherThanSendEverything() async throws {
        let world = try await World()
        let snapshot = try await world.review()
        try await world.run.state.saveTriage(Triage(), runID: snapshot.runID, at: Date())
        try await world.run.state.corruptTriage(runID: snapshot.runID)
        guard case .held = await world.posting.automatic(snapshot) else {
            Issue.record("posted")
            return
        }
        #expect(await world.run.github.reviews.isEmpty)
        #expect(try await world.rows().first?.reason == .postFailed)
    }

    @Test func aRunTheUserStartedIsNotHeldByTheGate() async throws {
        let world = try await World(gate: true)
        let snapshot = try await world.review(.manual)
        guard case .posted = await world.posting.automatic(snapshot) else {
            Issue.record("held")
            return
        }
        #expect(try await world.rows().isEmpty)
    }

    @Test func aSweepIsHeldByTheGateToo() async throws {
        let world = try await World(gate: true)
        let snapshot = try await world.review(.sweep)
        guard case .held = await world.posting.automatic(snapshot) else {
            Issue.record("posted")
            return
        }
        #expect(try await world.rows().count == 1)
    }

    @Test func withoutTheGateAnAutomaticReviewPostsOnItsOwnAndHoldsNothing() async throws {
        let world = try await World()
        let snapshot = try await world.review()
        guard case .posted(let result) = await world.posting.automatic(snapshot) else {
            Issue.record("held")
            return
        }
        #expect(result.inline == 1)
        #expect(try await world.rows().isEmpty)
    }

    @Test func theUsersOwnPostFromTheFindingsTabSettlesTheRow() async throws {
        let world = try await World(gate: true)
        let snapshot = try await world.review()
        _ = await world.posting.automatic(snapshot)
        #expect(try await world.rows().count == 1)
        _ = try await world.posting.post(runID: snapshot.runID)
        #expect(try await world.rows().isEmpty)
        #expect(try await world.rows(.posted).count == 1)
    }

    @Test func closingWithNothingToPostSettlesTheRow() async throws {
        let world = try await World(gate: true)
        let snapshot = try await world.review()
        _ = await world.posting.automatic(snapshot)
        try await world.posting.closeWithoutPosting(runID: snapshot.runID)
        #expect(try await world.rows().isEmpty)
        #expect(try await world.rows(.closed).count == 1)
    }

    @Test func aRunInTriageModeOrWaitingForConfirmationIsNotARow() async throws {
        let world = try await World(gate: true)
        let id = try await world.run.coordinator.start(RunRequest(
            prKey: world.run.key(), overrides: SettingsOverride(mode: .headless, postMode: .triage), attended: false, trigger: .autopilot
        )).runID
        _ = try await world.run.wait(id)
        try await world.run.idle()
        let snapshot = try #require(await world.run.coordinator.findings(runID: id))
        guard case .held = await world.posting.automatic(snapshot) else {
            Issue.record("posted")
            return
        }
        #expect(try await world.rows().isEmpty)
    }

    // MARK: The confidence floor

    @Test func theFloorPostsTheRestAndHoldsWhatIsBelowItWithoutDismissingAnything() async throws {
        let world = try await World(floor: 0.5)
        let snapshot = try await world.review()
        try await world.found(snapshot.runID, [finding("low", confidence: 0.2, quote: "somewhere else"), finding("high", confidence: 0.9)])
        guard case .posted(let result) = await world.posting.automatic(snapshot) else {
            Issue.record("held")
            return
        }
        #expect(result.belowFloor == 1 && result.summary.contains("below the confidence floor"))
        let review = try #require(await world.run.github.reviews.first)
        #expect(review.comments.count == 1 && review.comments[0].body.contains("Title high"))
        let row = try #require(try await world.rows().first)
        #expect(row.reason == .confidenceFloor)
        // The run is posted for the rest, and what was left out isn't the user's choice or a dismissal.
        #expect(try await world.run.state.run(snapshot.runID)?.status == .posted)
        let recorded = try await world.run.state.findings(runID: snapshot.runID)
        #expect(recorded.map(\.findingId) == ["high"])
        #expect(try await world.run.state.activeDismissals(prKey: world.run.key()).isEmpty)
        #expect(try await world.held.waiting().first?.text == "Review: 1 finding below the confidence floor")

        // Posting the item posts them, with the floor waived.
        try await world.held.post(id: try #require(row.id))
        let reviews = await world.run.github.reviews
        #expect(reviews.count == 2)
        #expect(reviews.dropFirst().first?.body.contains("Title low") == true)
        #expect(try await world.rows().isEmpty)
    }

    @Test func aStartAfterAKillAfterThePostLeavesTheFloorRowAndSettlesTheOthers() async throws {
        let world = try await World(floor: 0.5)
        let snapshot = try await world.review()
        try await world.found(snapshot.runID, [finding("low", confidence: 0.2, quote: "somewhere else"), finding("high", confidence: 0.9)])
        _ = await world.posting.automatic(snapshot)
        #expect(try await world.run.state.settleStaleHeldReviews(at: world.clock.now) == 0, "the floor row's run is posted for the rest")
        #expect(try await world.rows().count == 1)

        // A gate row whose run was posted before the row could be settled.
        let gated = try await World(gate: true)
        let held = try await gated.review()
        _ = await gated.posting.automatic(held)
        try await gated.run.state.modifyRun(held.runID) { $0.status = .posted }
        #expect(try await gated.run.state.settleStaleHeldReviews(at: gated.clock.now) == 1)
        #expect(try await gated.rows(.posted).count == 1)
    }

    // MARK: Failures

    @Test func aMovedBranchHoldsItAndOnlyAClickPostsIt() async throws {
        let world = try await World()
        let snapshot = try await world.review()
        try await world.run.remote.run("checkout", "--quiet", "pr-1")
        try await world.run.remote.write(["a.txt": "moved\n"])
        let head = try await world.run.remote.commit("more")
        try await world.run.remote.publish(1)
        try await world.run.remote.run("checkout", "--quiet", "main")
        try await world.run.state.modifyPR(world.run.key()) { $0.headSha = head }
        guard case .held = await world.posting.automatic(snapshot) else {
            Issue.record("posted")
            return
        }
        let row = try #require(try await world.rows().first)
        #expect(row.reason == .headMoved && row.retryUntil == nil)
        let result = await world.held.postAll()
        #expect(result.posted == 0 && result.left.count == 1)
        try await world.held.post(id: try #require(row.id), allowMovedHead: true)
        #expect(await world.run.github.reviews.count == 1)
    }

    @Test func aPendingReviewHoldsItAndItPostsOnceThatIsGone() async throws {
        let world = try await World()
        await world.run.github.set(pendingReview: 77)
        let snapshot = try await world.review()
        guard case .held = await world.posting.automatic(snapshot) else {
            Issue.record("posted")
            return
        }
        let row = try #require(try await world.rows().first)
        #expect(row.reason == .pendingReview)
        #expect(row.retryUntil == world.clock.now.addingTimeInterval(PostingService.retryWindow))

        // Post All leaves it and says why.
        let all = await world.held.postAll()
        #expect(all.posted == 0 && all.blocked.count == 1 && all.summary.contains("pending review"))

        // A poll with the review still there changes nothing.
        #expect(await world.retries.afterPoll() == HeldReviewRetries.Report())
        #expect(await world.run.github.reviews.isEmpty)

        // It's gone: the next poll posts it.
        await world.run.github.set(pendingReview: nil)
        let report = await world.retries.afterPoll()
        #expect(report.posted.map(\.id) == [row.id])
        #expect(await world.run.github.reviews.count == 1)
        #expect(try await world.rows().isEmpty)
    }

    @Test func aPendingReviewThatGoesWhileTheBranchMovedBecomesHeadMovedAndWaitsForAClick() async throws {
        let world = try await World()
        await world.run.github.set(pendingReview: 77)
        let snapshot = try await world.review()
        _ = await world.posting.automatic(snapshot)
        await world.run.github.set(pendingReview: nil)
        try await world.run.state.modifyPR(world.run.key()) { $0.headSha = "moved" }
        let report = await world.retries.afterPoll()
        #expect(report.posted.isEmpty && report.nowWaiting.first?.reason == .headMoved)
        #expect(try await world.rows().first?.retryUntil == nil)
        #expect(await world.run.github.reviews.isEmpty)
    }

    @Test(arguments: ["someone", "me"])
    func aPendingReviewThatGoesAfterAnApprovalStillPosts(approver: String) async throws {
        let world = try await World()
        await world.run.github.set(pendingReview: 77)
        let snapshot = try await world.review()
        _ = await world.posting.automatic(snapshot)
        await world.run.github.set(pendingReview: nil)
        let approval = SubmittedReview(id: "a", author: approver, state: "APPROVED", submittedAt: world.clock.now.addingTimeInterval(60))
        try await world.run.state.modifyPR(world.run.key()) {
            $0.contentChangedAt = world.clock.now.addingTimeInterval(-3600)
            $0.detail = PullRequestDetail(number: 1, reviews: [approval])
        }
        let report = await world.retries.afterPoll()
        #expect(report.posted.count == 1 && report.nowWaiting.isEmpty)
        #expect(await world.landed() == 1)
        #expect(try await world.rows().isEmpty)
    }

    @Test func aRowStoredAsApprovedSinceStillLoadsAndWaitsForAClick() async throws {
        let world = try await World()
        await world.run.github.set(pendingReview: 77)
        let snapshot = try await world.review()
        _ = await world.posting.automatic(snapshot)
        await world.run.github.set(pendingReview: nil)
        // Written as text, as an earlier version left it: nothing sets this reason now.
        try await world.run.state.database.write {
            try $0.execute(sql: "UPDATE heldPosts SET reason = 'approvedSince', retryUntil = NULL")
        }
        let row = try #require(try await world.rows().first)
        #expect(row.reason == .approvedSince)
        #expect(await world.retries.afterPoll() == HeldReviewRetries.Report())
        #expect(await world.run.github.reviews.isEmpty)

        try await world.held.post(id: try #require(row.id))
        #expect(await world.landed() == 1)
        #expect(try await world.rows().isEmpty)
    }

    @Test func aFailureThatPassesIsTriedAgainAfterThePollAndNothingIsSentTwice() async throws {
        let world = try await World()
        await world.run.github.set(reviewErrors: [.server(status: 502, message: "bad gateway")])
        let snapshot = try await world.review()
        guard case .held = await world.posting.automatic(snapshot) else {
            Issue.record("posted")
            return
        }
        let row = try #require(try await world.rows().first)
        #expect(row.reason == .postFailed && row.detail?.contains("502") == true)
        #expect(row.retryUntil == world.clock.now.addingTimeInterval(PostingService.retryWindow))
        #expect(row.lastTriedAt == world.clock.now)

        world.clock.advance(300)
        let report = await world.retries.afterPoll()
        #expect(report.posted.count == 1)
        #expect(await world.landed() == 1)
        #expect(try await world.rows().isEmpty)
        // A later poll sends nothing more.
        await world.retries.afterPoll()
        let landed = await world.landed()
        let attempts = await world.run.github.reviews.count
        #expect(landed == 1 && attempts == 2, "one refused, one kept")
    }

    @Test func aFailureThatKeepsHappeningStopsBeingRetriedAfterADayAndSaysSo() async throws {
        let world = try await World()
        await world.run.github.set(reviewErrors: Array(repeating: .server(status: 503, message: "down"), count: 30))
        let snapshot = try await world.review()
        _ = await world.posting.automatic(snapshot)
        let first = try #require(try await world.rows().first)
        world.clock.advance(3600)
        await world.retries.afterPoll()
        let again = try #require(try await world.rows().first)
        #expect(again.retryUntil == first.retryUntil, "the day runs from the first failure")
        #expect(again.lastTriedAt == world.clock.now)

        world.clock.advance(24 * 3600)
        let report = await world.retries.afterPoll()
        let after = try #require(try await world.rows().first)
        #expect(after.retryUntil == nil && after.detail?.contains("Stopped trying") == true)
        #expect(report.nowWaiting.count == 1)
        // Once it waits for a click, polls leave it be.
        let sent = await world.run.github.reviews.count
        await world.retries.afterPoll()
        #expect(try await world.rows().first?.id == first.id)
        #expect(await world.run.github.reviews.count == sent)
    }

    @Test func aFailureThatWontPassWaitsForAClickAtOnce() async throws {
        let world = try await World()
        await world.run.github.set(reviewErrors: [.forbidden("Resource not accessible")])
        let snapshot = try await world.review()
        _ = await world.posting.automatic(snapshot)
        let row = try #require(try await world.rows().first)
        #expect(row.reason == .postFailed && row.retryUntil == nil && row.detail?.contains("Resource not accessible") == true)
        #expect(await world.retries.afterPoll() == HeldReviewRetries.Report())
        let landed = await world.landed()
        let attempts = await world.run.github.reviews.count
        #expect(landed == 0 && attempts == 1, "not tried again")
    }

    @Test func aRetryThatMeetsAFailureThatWontPassStopsTryingAndWaitsForAClick() async throws {
        let world = try await World()
        await world.run.github.set(reviewErrors: [.server(status: 502, message: "bad gateway"), .forbidden("Resource not accessible")])
        let snapshot = try await world.review()
        _ = await world.posting.automatic(snapshot)
        #expect(try await world.rows().first?.retryUntil != nil)

        world.clock.advance(300)
        await world.retries.afterPoll()
        let row = try #require(try await world.rows().first)
        #expect(row.reason == .postFailed && row.retryUntil == nil && row.detail?.contains("Resource not accessible") == true)

        world.clock.advance(300)
        #expect(await world.retries.afterPoll() == HeldReviewRetries.Report())
        let landed = await world.landed()
        let attempts = await world.run.github.reviews.count
        #expect(landed == 0 && attempts == 2, "one that would pass, one that won't, and no third")
    }

    @Test func aRetryMeetsTheGateIfItWasTurnedOnMeanwhile() async throws {
        let world = try await World()
        await world.run.github.set(reviewErrors: [.server(status: 500, message: "oops")])
        let snapshot = try await world.review()
        _ = await world.posting.automatic(snapshot)
        try await world.run.config.update { $0.repositories[0].autopilot.gate = true }
        let report = await world.retries.afterPoll()
        #expect(report.posted.isEmpty)
        #expect(try await world.rows().first?.reason == .gate)
        let landed = await world.landed()
        let attempts = await world.run.github.reviews.count
        #expect(landed == 0 && attempts == 1, "only the first, refused, request")
    }

    @Test func oneRowPerRunWhateverHappensToIt() async throws {
        let world = try await World()
        await world.run.github.set(reviewErrors: [.server(status: 500, message: "a"), .server(status: 500, message: "b")])
        let snapshot = try await world.review()
        _ = await world.posting.automatic(snapshot)
        _ = await world.posting.automatic(snapshot)
        #expect(try await world.rows().count == 1)
        #expect(try await world.rows().first?.detail?.contains("b") == true)
    }

    // MARK: Superseding

    @Test func aLaterAutomaticRunSupersedesTheOlderHeldOneWithoutDismissingItsFindings() async throws {
        let world = try await World(gate: true)
        let older = try await world.review()
        _ = await world.posting.automatic(older)
        try await world.run.config.update { $0.repositories[0].autopilot.gate = false }
        let newer = try await world.review()
        guard case .posted = await world.posting.automatic(newer) else {
            Issue.record("held")
            return
        }
        #expect(try await world.rows().isEmpty)
        #expect(try await world.rows(.superseded).count == 1)
        let run = try #require(try await world.run.state.run(older.runID))
        #expect(run.closedAs == .superseded && run.status == .finished)
        #expect(try await world.run.state.activeDismissals(prKey: world.run.key()).isEmpty)
        // The pull request is reviewed as the newer run saw it, not marked by the superseded one.
        let newerRun = try #require(try await world.run.state.run(newer.runID))
        #expect(try await world.run.state.pr(world.run.key())?.lastReviewedFingerprint == newerRun.fingerprint)
    }

    @Test func aRunTheUserStartedIsNeverSuperseded() async throws {
        let world = try await World(gate: true)
        let mine = try await world.review(.manual)
        // A manual run isn't held; the user posts it. Make it a held one by hand, as a failed post would.
        try await world.run.state.insert(HeldPostRecord(
            prKey: world.run.key(), kind: .review, runId: mine.runID, reason: .postFailed, headSha: "x", createdAt: world.clock.now
        ))
        let later = try await world.review()
        _ = await world.posting.automatic(later)
        #expect(try await world.rows().first(where: { $0.runId == mine.runID }) != nil)
        #expect(try await world.run.state.run(mine.runID)?.closedAs == nil)
    }

    // MARK: What is sent

    @Test func whatTheAgentWroteIsMadeSafeAndTheRunNoteSaysSo() async throws {
        let world = try await World(floor: 0.5)
        try await world.run.config.update { $0.review.allowMentions = false }
        let snapshot = try await world.review()
        try await world.found(snapshot.runID, [finding("one", confidence: 0.9)])
        guard case .posted(let result) = await world.posting.automatic(snapshot) else {
            Issue.record("held")
            return
        }
        let review = try #require(await world.run.github.reviews.first)
        let body = review.comments.map(\.body).joined()
        #expect(!body.contains("@someone") && body.contains("@\u{200B}someone"))
        #expect(result.safeguards.mentions >= 1 && result.summary.contains("neutralised"))
    }
}
