import Foundation
import Testing
@testable import PRPatrolCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let key = "github.com/o/r#1"

private func pr(mine: Bool = false, threads: [ReviewThread] = []) -> PRRecord {
    var record = PRRecord(
        ref: PRRef(repo: RepoRef(host: "github.com", owner: "o", name: "r"), number: 1),
        summary: PullRequestSummary(number: 1, title: "t", author: mine ? "me" : "them", headOid: "h1", baseRefName: "main", baseOid: "b"),
        eligibility: Eligibility(isMine: mine, exclusion: nil)
    )
    record.lastReviewedSha = "h1"
    record.detail = PullRequestDetail(number: 1, threads: threads)
    return record
}

/// A thread PR Patrol opened, then `rounds` exchanges with the author, then the author's word.
private func argument(_ id: String = "t1", rounds: Int) -> ReviewThread {
    var comments = [ThreadComment(id: "\(id)-0", author: "me", body: "**high** problem")]
    for round in 0..<rounds {
        comments.append(ThreadComment(id: "\(id)-a\(round)", author: "ana", body: "why?"))
        comments.append(ThreadComment(id: "\(id)-m\(round)", author: "me", body: "because"))
    }
    comments.append(ThreadComment(id: "\(id)-last", author: "ana", body: "still no"))
    return ReviewThread(id: id, path: "a.swift", line: 1, comments: comments)
}

private func record(_ id: String, origin: ThreadOrigin = .prpatrol) -> ThreadRecord {
    ThreadRecord(threadId: id, prKey: key, origin: origin, isResolved: false)
}

private func run(answered: Int?, marks: Bool, trigger: RunTrigger = .autopilot) -> RunRecord {
    var run = RunRecord(
        id: "r1", prKey: key, harnessId: marks ? "default" : HarnessTemplate.recheckID, agent: .claude, mode: .headless,
        effort: "default", context: "default", postMode: .comment, status: .posted, startedAt: now, headSha: "h1"
    )
    run.trigger = trigger
    run.answeredCount = answered
    return run
}

private func unseen(_ type: EventType) -> EventRecord {
    EventRecord(id: 1, prKey: key, type: type, actor: "x", summary: "s", threadId: nil, createdAt: now, seenAt: nil)
}

private func overview(
    _ record: PRRecord, tracked: [ThreadRecord] = [], held: Int = 0, limit: Int = 2, latest: RunRecord? = nil, events: [EventRecord] = []
) -> PROverview {
    var overview = PROverview(pr: record, unseen: events, latestRun: latest, trackedThreads: tracked, viewer: "me")
    overview.heldAnswers = held
    overview.talkToAuthorAfter = limit
    overview.latestAutomaticReview = latest
    return overview
}

@Suite struct ClosedLoopAttentionTests {
    @Test func theTitlesSayWhatIsWaiting() {
        #expect(AttentionReason.talkToAuthor(threads: 2).title == "Talk to the author: 2 threads")
        #expect(AttentionReason.talkToAuthor(threads: 1).title == "Talk to the author: 1 thread")
        #expect(AttentionReason.answersReady(count: 2).title == "2 answers ready to post")
        #expect(AttentionReason.answersReady(count: 1).title == "1 answer ready to post")
        #expect(AttentionReason.autopilotAnswered(count: 2).title == "Autopilot answered 2 replies")
        #expect(AttentionReason.autopilotAnswered(count: 1).title == "Autopilot answered 1 reply")
    }

    @Test func heldAnswersMakeAPullRequestYoursToMoveEvenWithNothingElseOpen() {
        let result = Attention.of(overview(pr(), held: 2), now: now)
        #expect(result.group == .yourMove)
        #expect(result.reasons.first == .answersReady(count: 2))
    }

    @Test func aThreadAtItsRoundLimitSaysTalkToTheAuthorInPlaceOfAReplyToAnswer() {
        let stopped = pr(threads: [argument("t1", rounds: 2), argument("t2", rounds: 2)])
        let result = Attention.of(overview(stopped, tracked: [record("t1"), record("t2")]), now: now)
        #expect(result.group == .yourMove)
        #expect(result.reasons == [.talkToAuthor(threads: 2)])
    }

    @Test func aThreadUnderTheLimitIsStillAReplyToAnswerAndTheTwoAreCountedApart() {
        let mixed = pr(threads: [argument("t1", rounds: 2), argument("t2", rounds: 1)])
        let result = Attention.of(overview(mixed, tracked: [record("t1"), record("t2")]), now: now)
        #expect(result.reasons == [.talkToAuthor(threads: 1), .unansweredThread(count: 1)])
        // A higher limit for the repository puts both back to replies to answer.
        #expect(Attention.of(overview(mixed, tracked: [record("t1"), record("t2")], limit: 3), now: now).reasons == [.unansweredThread(count: 2)])
    }

    @Test func talkToTheAuthorIsOnlyForPRPatrolsThreadsOnSomeoneElsesPullRequest() {
        let own = pr(mine: true, threads: [argument(rounds: 2)])
        #expect(Attention.of(overview(own, tracked: [record("t1")]), now: now).reasons == [.unansweredThread(count: 1)])
        let others = pr(threads: [argument(rounds: 2)])
        #expect(Attention.of(overview(others, tracked: [record("t1", origin: .mention)]), now: now).reasons == [.unansweredThread(count: 1)])
    }

    @Test func autopilotAnsweringIsNewsUntilThePullRequestIsOpened() {
        let answered = run(answered: 2, marks: false)
        #expect(Attention.of(overview(pr(), latest: answered, events: [unseen(.autopilotPosted)]), now: now).reasons.first == .autopilotAnswered(count: 2))
        // Seen: no line.
        #expect(Attention.of(overview(pr(), latest: answered), now: now).group == .done)
        // A run that answered nothing is not news of answers.
        #expect(Attention.of(overview(pr(), latest: run(answered: nil, marks: false), events: [unseen(.autopilotPosted)]), now: now).group == .done)
    }

    @Test func aReviewThatMarksReviewedKeepsItsOwnLine() {
        let review = run(answered: 1, marks: true)
        #expect(review.marksReviewed)
        let reasons = Attention.of(overview(pr(), latest: review, events: [unseen(.autopilotPosted)]), now: now).reasons
        #expect(!reasons.contains(.autopilotAnswered(count: 1)))
        #expect(reasons.first == .autopilotPosted(worst: nil, count: 0))
    }
}

@Suite struct ClosedLoopOverviewStoreTests {
    @Test func theStoreCountsWaitingAnswersOfBothKindsPerPullRequestAndNothingElse() async throws {
        let store = try StateStore()
        let ref = PRRef(repo: RepoRef(host: "github.com", owner: "o", name: "r"), number: 1)
        try await store.save(PRRecord(
            ref: ref, summary: PullRequestSummary(number: 1, title: "t", author: "them", headOid: "h1", baseRefName: "main"),
            eligibility: Eligibility(isMine: false, exclusion: nil)
        ))
        for (kind, status) in [(HeldPostKind.reply, HeldPostStatus.waiting), (.resolution, .waiting), (.reply, .posted), (.splitProposal, .waiting)] {
            var item = HeldPostRecord(
                prKey: ref.key, kind: kind, runId: nil, reason: .askFirst, headSha: "h1", createdAt: now, threadId: "T", payload: "{}"
            )
            item.status = status
            _ = try await store.insert(item)
        }
        #expect(try await store.overviews().first?.heldAnswers == 2)
    }
}
