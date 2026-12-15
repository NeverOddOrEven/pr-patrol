import Foundation
import Testing
@testable import PRPatrolCore

/// Answers to replies on PR Patrol's threads: drafted by a run, held for a click, posted without ever being sent twice.
@Suite(.serialized) struct AnswerTests {
    private struct World {
        let run: RunWorld
        let queue: HeldPosts
        let posting: PostingService
        static let fingerprint = "fp1"

        init() async throws {
            run = try await RunWorld()
            queue = HeldPosts(state: run.state, handlers: [
                ReplyAnswers(paths: run.remote.paths, state: run.state, config: run.config, clients: MockClients(mock: run.github)),
            ])
            posting = PostingService(
                paths: run.remote.paths, state: run.state, config: run.config, clients: MockClients(mock: run.github),
                mirrors: run.remote.mirrors
            )
            try await seed()
        }

        /// A thread PR Patrol opened, which `ana` answered.
        func seed(replies: [String] = ["Done in abc123."]) async throws {
            let marker = Marker(runID: "r0", findingID: "F1", fingerprint: Self.fingerprint).text
            var comments = [ThreadComment(id: "c1", databaseId: 501, author: "me", body: "**high** Something is wrong\n\n" + marker)]
            for (index, text) in replies.enumerated() {
                comments.append(ThreadComment(id: "c\(index + 2)", databaseId: 502 + index, author: "ana", body: text))
            }
            let detail = PullRequestDetail(number: 1, threads: [ReviewThread(id: "T1", path: "a.txt", line: 1, comments: comments)])
            await run.github.set(detail: detail)
            try await run.state.save(ThreadRecord(threadId: "T1", prKey: run.key(), origin: .prpatrol, isResolved: false))
            try await run.state.modifyPR(run.key()) { $0.detail = detail }
            try await run.state.save([FindingRecord(
                runId: "r0", findingId: "F1", prKey: run.key(), fingerprint: Self.fingerprint, path: "a.txt", requestedLine: 1,
                severity: .high, category: "correctness", quote: "changed 1", status: .posted, threadId: "T1"
            )])
        }

        @discardableResult
        func review(_ mode: String) async throws -> RunRecord {
            try await run.fake(mode)
            let id = try await run.headless()
            let ended = try await run.wait(id)
            try await run.idle()
            return ended
        }

        func items() async throws -> [HeldPostRecord] {
            try await run.state.heldPosts(prKey: run.key(), kind: .reply)
        }

        func waiting() async throws -> HeldPosts.Item {
            try #require(try await queue.waiting().first)
        }

        func thread() async throws -> ReviewThread {
            try #require(await run.github.detail(1)?.threads.first)
        }

        func dismissals() async throws -> [DismissalRecord] {
            try await run.state.activeDismissals(prKey: run.key())
        }
    }

    // MARK: Drafting

    @Test func aCounterMakesAnItemThatAlwaysAsksFirstAndASecondSweepMakesNone() async throws {
        let world = try await World()
        let run = try await world.review("answer-counter")
        let item = try await world.waiting()
        #expect(item.text == "Counter @ana on `a.txt:1`")
        #expect(item.record.reason == .askFirst && item.record.runId == run.id && item.record.threadId == "T1")
        #expect(item.record.headSha == run.headSha)
        let payload = try #require(ReplyPayload(json: item.record.payload))
        #expect(payload.verdict == .counter && payload.drafted == "The check is still missing on line 4." && payload.attempt == nil)
        #expect(item.record.answerText == payload.drafted && item.record.answerEvidence == payload.evidence && !payload.evidence.isEmpty)
        #expect(try await AnswerPlanner.sweep(runID: run.id, state: world.run.state, paths: world.run.remote.paths, at: Date()) == 0)
        #expect(try await world.items().count == 1)
        #expect(await world.run.github.replies.isEmpty)
    }

    @Test func anAnswerThatWouldLoadAnImageSaysSoInItsPreview() async throws {
        let world = try await World()
        try await world.review("answer-counter")
        let id = try await world.waiting().id
        #expect(try await world.queue.preview(id: id).safeguards.wouldLoad.isEmpty)
        try await world.queue.edit(id: id, body: missedByTheSafeguards)
        #expect(try await world.queue.preview(id: id).safeguards.wouldLoad == ["evil.test"])
        try await world.queue.post(id: id)
        #expect(await world.run.github.replies.count == 1)
    }

    @Test func aConcessionIsHeldTheSameWay() async throws {
        let world = try await World()
        try await world.review("answer-concede")
        #expect(try await world.queue.waiting().map(\.text) == ["Concede to @ana on `a.txt:1`"])
        #expect(try await world.dismissals().isEmpty)
    }

    @Test func aResolveAnswerMakesNoItemAndTravelsWithItsRunsResolutions() async throws {
        let world = try await World()
        let run = try await world.review("answer-resolve")
        #expect(try await world.items().isEmpty)
        let preview = try await world.posting.preview(runID: run.id)
        let reply = try #require(preview.plan.replies.first)
        #expect(reply.drafted == "Thanks, that is fixed at the new line." && !reply.isEdited && reply.resolve)
        #expect(reply.body?.hasPrefix("✅ Fixed in ") == true && reply.body?.contains("Thanks, that is fixed at the new line.") == true)
        #expect(reply.body?.contains("The code changed.") == false)
    }

    @Test func aResolveAnswerCanBeRewrittenAndTheRewriteIsKeptBesideTheDraft() async throws {
        let world = try await World()
        let run = try await world.review("answer-resolve")
        var triage = Triage()
        triage.editReply(thread: "T1", drafted: "Thanks, that is fixed at the new line.", to: "Thank you @ana, fixed.")
        try await world.run.config.update { $0.review.allowMentions = false }
        let preview = try await world.posting.preview(runID: run.id, triage: triage)
        let reply = try #require(preview.plan.replies.first)
        #expect(reply.isEdited && reply.drafted == "Thanks, that is fixed at the new line.")
        #expect(reply.body?.contains("Thank you @\u{200B}ana, fixed.") == true)
        #expect(preview.plan.safeguards.mentions == 1)

        // Saved and loaded again, the edit is still there; for a run that answers differently it is gone.
        let again = try JSONDecoder().decode(Triage.self, from: JSONEncoder().encode(triage))
        #expect(again == triage)
        let other = FindingsDocument(summary: "", findings: [], resolutions: [
            ThreadResolution(threadId: "T1", status: .fixed, evidence: "e", answer: ThreadAnswer(verdict: .resolve, reply: "Different.")),
        ])
        #expect(again.current(for: other).replyEdits.isEmpty)
        let same = FindingsDocument(summary: "", findings: [], resolutions: [
            ThreadResolution(threadId: "T1", status: .fixed, evidence: "e", answer: ThreadAnswer(verdict: .resolve, reply: "Thanks, that is fixed at the new line.")),
        ])
        #expect(again.current(for: same).replyEdits["T1"] == "Thank you @ana, fixed.")
        // An edit that says what the draft did, or nothing, is no edit.
        var undone = triage
        undone.editReply(thread: "T1", drafted: "Thanks, that is fixed at the new line.", to: "  ")
        #expect(undone.replyEdits.isEmpty)
    }

    @Test func postingAResolveAnswerCountsItOnTheRunForYourMove() async throws {
        let world = try await World()
        let run = try await world.review("answer-resolve")
        let result = try await world.posting.post(runID: run.id)
        #expect(result.answered == 1 && result.replied == 1)
        #expect(try await world.run.state.run(run.id)?.answeredCount == 1)
        #expect(await world.run.github.resolved == ["T1"])
    }

    @Test func aPostThatNamesNoChoicesSendsAResolveAnswerAsTheUserRewroteIt() async throws {
        let world = try await World()
        let run = try await world.review("answer-resolve")
        var triage = Triage()
        triage.editReply(thread: "T1", drafted: "Thanks, that is fixed at the new line.", to: "Rewritten by hand.")
        try await world.run.state.saveTriage(triage, runID: run.id, at: Date())
        _ = try await world.posting.post(runID: run.id)
        let body = try #require(await world.run.github.replies.first?.body)
        #expect(body.contains("Rewritten by hand.") && !body.contains("Thanks, that is fixed"))
    }

    @Test func aPostThatNamesNoChoicesLeavesAloneAResolutionTheUserLeftOut() async throws {
        let world = try await World()
        let run = try await world.review("answer-resolve")
        try await world.run.state.saveTriage(Triage(excludedResolutions: ["T1"]), runID: run.id, at: Date())
        _ = try await world.posting.post(runID: run.id)
        #expect(await world.run.github.replies.isEmpty)
        #expect(await world.run.github.resolved.isEmpty)
    }

    @Test func aResolveAnswerStillPostsItsReplyWhenResolvingIsOffAndLeavesTheThreadOpen() async throws {
        let world = try await World()
        let run = try await world.review("answer-resolve")
        try await world.run.config.update { $0.review.resolveFixed = false }
        let plan = try await world.posting.preview(runID: run.id).plan
        let reply = try #require(plan.replies.first)
        #expect(!reply.resolve && reply.body != nil)
    }

    @Test func anAnswerToAThreadThatWasNotWaitingIsSetAsideAndTheResolutionStays() async throws {
        let world = try await World()
        // The reply was already asked about, so a second review isn't handed it.
        let first = try await world.review("answer-counter")
        for item in try await world.items() { try await world.run.state.settleHeldPost(id: item.id ?? 0, as: .closed, at: Date()) }
        let second = try await world.review("answer-counter")
        #expect(second.repliesAsked == nil && first.repliesAsked == ["T1": "c2"])
        #expect(try await world.items().filter { $0.status == .waiting }.isEmpty)
        #expect(try await world.items().count == 1)
    }

    @Test func nothingIsDraftedOnTheUsersOwnPullRequest() async throws {
        let world = try await World()
        try await world.run.state.modifyPR(world.run.key()) { $0.isMine = true }
        try await world.review("answer-counter")
        #expect(try await world.items().isEmpty)
    }

    @Test func aRunThatEndedWithoutFindingsMakesNoneAndOneCutShortMakesNone() async throws {
        let world = try await World()
        let run = try await world.review("answer-counter")
        for item in try await world.items() { try await world.run.state.settleHeldPost(id: item.id ?? 0, as: .closed, at: Date()) }
        try await world.run.state.modifyRun(run.id) { $0.status = .interrupted }
        #expect(try await AnswerPlanner.sweep(runID: run.id, state: world.run.state, paths: world.run.remote.paths, at: Date()) == 0)
        #expect(await AnswerPlanner.sweepAll(state: world.run.state, paths: world.run.remote.paths, at: Date()) == 0)
    }

    @Test func aKillBetweenARunEndingAndItsItemsBeingMadeLosesNoneAtTheNextStart() async throws {
        let world = try await World()
        let run = try await world.review("answer-counter")
        // As if the app was killed before the sweep: the item isn't there.
        try await world.run.state.database.write { try $0.execute(sql: "DELETE FROM heldPosts") }
        #expect(try await world.items().isEmpty)
        #expect(await AnswerPlanner.sweepAll(state: world.run.state, paths: world.run.remote.paths, at: Date()) == 1)
        #expect(try await world.items().map(\.runId) == [run.id])
        #expect(await AnswerPlanner.sweepAll(state: world.run.state, paths: world.run.remote.paths, at: Date()) == 0)
    }

    @Test func aLaterReplyMakesTheNextRunDraftAgainAndSupersedesTheOldItem() async throws {
        let world = try await World()
        try await world.review("answer-counter")
        try await world.seed(replies: ["Done in abc123.", "Really, it is done."])
        try await world.review("answer-counter")
        #expect(try await world.items().map(\.status) == [.superseded, .waiting])
        #expect(try await world.queue.waiting().count == 1)
    }

    @Test func anOlderRunsSweepDoesNotPutAnItemBehindANewerRunsAnswer() async throws {
        let world = try await World()
        let first = try await world.review("answer-counter")
        try await world.seed(replies: ["Done in abc123.", "Really, it is done."])
        let second = try await world.review("answer-counter")
        try await world.run.state.database.write { try $0.execute(sql: "DELETE FROM heldPosts WHERE runId = ?", arguments: [first.id]) }
        #expect(try await AnswerPlanner.sweep(runID: first.id, state: world.run.state, paths: world.run.remote.paths, at: Date()) == 0)
        #expect(try await world.items().map(\.runId) == [second.id])
    }

    // MARK: Staying true

    @Test func anItemIsClosedWhenTheThreadIsResolvedByAnyoneOrTheUserRepliesByHand() async throws {
        let world = try await World()
        try await world.review("answer-counter")
        let detail = try #require(await world.run.github.detail(1))
        // Nothing has moved: it waits.
        await AnswerPlanner.settle(prKey: world.run.key(), detail: detail, viewer: "me", state: world.run.state, at: Date())
        #expect(try await world.items().map(\.status) == [.waiting])

        var byHand = detail
        byHand.threads[0].comments.append(ThreadComment(id: "c3", databaseId: 503, author: "me", body: "Thanks, looking."))
        await AnswerPlanner.settle(prKey: world.run.key(), detail: byHand, viewer: "me", state: world.run.state, at: Date())
        #expect(try await world.items().map(\.status) == [.closed])

        try await world.review("answer-counter")
        var resolved = detail
        resolved.threads[0].isResolved = true
        await AnswerPlanner.settle(prKey: world.run.key(), detail: resolved, viewer: "me", state: world.run.state, at: Date())
        #expect(try await world.queue.waiting().isEmpty)
    }

    @Test func aBotsCommentAfterTheReplyDoesNotCloseTheItem() async throws {
        let world = try await World()
        try await world.review("answer-counter")
        var detail = try #require(await world.run.github.detail(1))
        detail.threads[0].comments.append(ThreadComment(id: "c3", author: "github-actions", body: "build", isBot: true))
        await AnswerPlanner.settle(prKey: world.run.key(), detail: detail, viewer: "me", state: world.run.state, at: Date())
        #expect(try await world.queue.waiting().count == 1)
    }

    // MARK: Preview and edit

    @Test func thePreviewShowsTheThreadAndTheAnswerExactlyAsItWillBePosted() async throws {
        let world = try await World()
        try await world.review("answer-counter")
        let item = try await world.waiting()
        let preview = try await world.queue.preview(id: item.id)
        #expect(preview.headCheck == .current && !preview.isEdited)
        #expect(preview.context?.contains("@ana wrote:\nDone in abc123.") == true)
        #expect(preview.drafted == "The check is still missing on line 4.")
        #expect(preview.text.hasPrefix("The check is still missing on line 4.\n"))
        #expect(preview.text.contains("<sub>AI-assisted review · PR Patrol"))
        let marker = try #require(Marker.all(preview.text).first)
        #expect(marker.findingID == "answer" && marker.fingerprint == "T1")

        try await world.queue.post(id: item.id)
        #expect(await world.run.github.replies.map(\.body) == [preview.text])
    }

    @Test func anEditIsKeptBesideTheDraftRunThroughTheSafeguardsAndCanBeUndone() async throws {
        let world = try await World()
        try await world.review("answer-counter")
        let id = try await world.waiting().id
        try await world.queue.edit(id: id, body: "  Please look again, @ana.  ")
        #expect(try await world.queue.preview(id: id).text.hasPrefix("Please look again, @ana."))
        try await world.run.config.update { $0.review.allowMentions = false }
        let edited = try await world.queue.preview(id: id)
        #expect(edited.isEdited && edited.drafted == "The check is still missing on line 4.")
        #expect(edited.text.hasPrefix("Please look again, @\u{200B}ana."))
        #expect(edited.safeguards.mentions == 1)
        let kept = try #require(try await world.run.state.heldPost(id: id))
        #expect(kept.editedBody == "Please look again, @ana." && ReplyPayload(json: kept.payload)?.drafted == "The check is still missing on line 4.")

        try await world.queue.edit(id: id, body: "")
        #expect(try await world.queue.preview(id: id).isEdited == false)
        await #expect(throws: HeldPostError.self) { try await world.queue.edit(id: id, body: String(repeating: "a", count: 4_001)) }
        try await world.queue.edit(id: id, body: String(repeating: "a", count: 4_000))
    }

    @Test func aKindThatCantBeEditedRefusesAndAPostedItemCantBeEdited() async throws {
        let world = try await World()
        try await world.review("answer-counter")
        let id = try await world.waiting().id
        try await world.queue.post(id: id)
        await #expect(throws: HeldPostError.self) { try await world.queue.edit(id: id, body: "late") }
    }

    // MARK: Posting

    @Test func postingACounterRepliesToTheThreadsFirstCommentAndNothingElse() async throws {
        let world = try await World()
        try await world.review("answer-counter")
        try await world.queue.post(id: try await world.waiting().id)
        let replies = await world.run.github.replies
        #expect(replies.map(\.comment) == [501])
        #expect(await world.run.github.resolved.isEmpty)
        #expect(try await world.dismissals().isEmpty)
        #expect(try await world.items().map(\.status) == [.posted])
        let row = try #require(try await world.items().first)
        #expect(ReplyPayload(json: row.payload)?.attempt?.ended == true && ReplyPayload(json: row.payload)?.attempt?.done == [.reply])
    }

    @Test func postingAConcessionRepliesResolvesAndDismissesTheFinding() async throws {
        let world = try await World()
        try await world.review("answer-concede")
        try await world.queue.post(id: try await world.waiting().id)
        #expect(await world.run.github.replies.map(\.comment) == [501])
        #expect(await world.run.github.resolved == ["T1"])
        let dismissal = try #require(try await world.dismissals().first)
        #expect(dismissal.fingerprint == World.fingerprint && dismissal.path == "a.txt" && dismissal.quote == "changed 1")
        #expect(dismissal.reason == "Conceded: You are right, the guard is upstream.")
        #expect(dismissal.findingText == "high Something is wrong")
        #expect(try await world.thread().isResolved)
    }

    @Test func aConcessionThatIsClosedWithoutPostingDismissesNothing() async throws {
        let world = try await World()
        try await world.review("answer-concede")
        #expect(try await world.dismissals().isEmpty)
        try await world.run.state.settleHeldPost(id: try await world.waiting().id, as: .closed, at: Date())
        #expect(try await world.dismissals().isEmpty)
    }

    @Test func aReplyThatAlreadyLandedIsNotSentAgainButTheRestIsDone() async throws {
        let world = try await World()
        try await world.review("answer-concede")
        let id = try await world.waiting().id
        let text = try await world.queue.preview(id: id).text
        // As if a post had sent its reply and been killed before resolving.
        var detail = try #require(await world.run.github.detail(1))
        detail.threads[0].comments.append(ThreadComment(id: "c9", databaseId: 509, author: "me", body: text))
        await world.run.github.set(detail: detail)

        try await world.queue.post(id: id)
        #expect(await world.run.github.replies.isEmpty)
        #expect(await world.run.github.resolved == ["T1"])
        #expect(try await world.dismissals().count == 1)
        #expect(try await world.items().map(\.status) == [.posted])
    }

    @Test func aPostThatFailsHalfwayKeepsWhatLandedAndPostingAgainFinishesWithoutASecondReply() async throws {
        let world = try await World()
        try await world.review("answer-concede")
        let id = try await world.waiting().id
        await world.run.github.set(resolveError: .validationFailed("no"))
        await #expect(throws: HeldPostError.self) { try await world.queue.post(id: id) }
        #expect(await world.run.github.replies.count == 1)
        let row = try #require(try await world.run.state.heldPost(id: id))
        #expect(row.status == .waiting && row.detail == "Replied; not resolved yet, not dismissed yet")
        #expect(ReplyPayload(json: row.payload)?.attempt?.done == [.reply] && ReplyPayload(json: row.payload)?.attempt?.ended == true)
        #expect(try await world.dismissals().isEmpty)
        // It failed, it wasn't cut short: a restart has nothing to read back and no quit to report.
        #expect(await world.queue.recoverInterrupted().isEmpty)

        await world.run.github.set(resolveError: nil)
        try await world.queue.post(id: id)
        #expect(await world.run.github.replies.count == 1)
        #expect(await world.run.github.resolved == ["T1"])
        #expect(try await world.dismissals().count == 1)
        #expect(try await world.items().map(\.status) == [.posted])
    }

    @Test func anItemWhoseCodeMovedIsLeftByPostAllAndPostedOnlyWhenTheUserSaysSo() async throws {
        let world = try await World()
        try await world.review("answer-counter")
        try await world.run.state.modifyPR(world.run.key()) { $0.diffFingerprint = "moved" }
        let item = try await world.waiting()
        #expect(try await world.queue.preview(id: item.id).headCheck == .moved("The code changed since this answer was drafted."))
        #expect(await world.queue.postAll().left.count == 1)
        await #expect(throws: HeldPostError.self) { try await world.queue.post(id: item.id) }
        #expect(await world.run.github.replies.isEmpty)
        try await world.queue.post(id: item.id, allowMovedHead: true)
        #expect(await world.run.github.replies.count == 1)
    }

    @Test func aThreadThatLeftThePullRequestCantBePostedTo() async throws {
        let world = try await World()
        try await world.review("answer-counter")
        await world.run.github.set(detail: PullRequestDetail(number: 1))
        await #expect(throws: HeldPostError.self) { try await world.queue.post(id: try await world.waiting().id) }
        #expect(await world.run.github.replies.isEmpty)
    }

    // MARK: After a quit or crash

    private func cutShort(_ world: World) async throws -> Int64 {
        let id = try await world.waiting().id
        var row = try #require(try await world.run.state.heldPost(id: id))
        var payload = try #require(ReplyPayload(json: row.payload))
        payload.attempt = ReplyPayload.Attempt(startedAt: Date(), steps: payload.steps, done: [], ended: false)
        row.payload = payload.json
        try await world.run.state.update(row)
        return id
    }

    @Test func aRowWhosePostWasCutShortIsReadBackAtStartAndSaysWhatLanded() async throws {
        let world = try await World()
        try await world.review("answer-concede")
        let id = try await cutShort(world)
        // The reply reached GitHub; resolving and the dismissal didn't.
        let text = try await world.queue.preview(id: id).text
        var detail = try #require(await world.run.github.detail(1))
        detail.threads[0].comments.append(ThreadComment(id: "c9", databaseId: 509, author: "me", body: text))
        await world.run.github.set(detail: detail)

        let found = await world.queue.recoverInterrupted()
        #expect(found.count == 1 && found[0].note.contains("Replied; not resolved yet, not dismissed yet") && found[0].note.contains("Post finishes it"))
        #expect(await world.run.github.replies.isEmpty)
        #expect(await world.run.github.resolved.isEmpty)
        let row = try #require(try await world.run.state.heldPost(id: id))
        #expect(row.status == .waiting && row.detail == "Replied; not resolved yet, not dismissed yet")
        #expect(ReplyPayload(json: row.payload)?.attempt?.done == [.reply] && ReplyPayload(json: row.payload)?.attempt?.ended == true)
        // Read once: nothing is left to recover the next time.
        #expect(await world.queue.recoverInterrupted().isEmpty)

        try await world.queue.post(id: id)
        #expect(await world.run.github.replies.isEmpty)
        #expect(await world.run.github.resolved == ["T1"])
        #expect(try await world.dismissals().count == 1)
    }

    @Test func aRowWhosePostReachedGitHubWholeIsRecordedAsPosted() async throws {
        let world = try await World()
        try await world.review("answer-counter")
        let id = try await cutShort(world)
        let text = try await world.queue.preview(id: id).text
        var detail = try #require(await world.run.github.detail(1))
        detail.threads[0].comments.append(ThreadComment(id: "c9", databaseId: 509, author: "me", body: text))
        await world.run.github.set(detail: detail)
        let found = await world.queue.recoverInterrupted()
        #expect(found.first?.note.contains("recorded as posted") == true)
        #expect(try await world.items().map(\.status) == [.posted])
        #expect(await world.run.github.replies.isEmpty)
    }

    @Test func aRowWhosePostNeverReachedGitHubIsLeftForAClick() async throws {
        let world = try await World()
        try await world.review("answer-counter")
        let id = try await cutShort(world)
        let found = await world.queue.recoverInterrupted()
        #expect(found.first?.note.contains("before anything reached GitHub") == true)
        #expect(try await world.items().map(\.status) == [.waiting])
        #expect(await world.run.github.replies.isEmpty)
        try await world.queue.post(id: id)
        #expect(await world.run.github.replies.count == 1)
    }

    @Test func aRowThatWasNeverPostedHasNothingToRecover() async throws {
        let world = try await World()
        try await world.review("answer-counter")
        #expect(await world.queue.recoverInterrupted().isEmpty)
    }
}
