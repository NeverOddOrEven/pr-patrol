import Foundation
import Testing
@testable import PRPatrolCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let key = "github.com/o/r#1"

private func pr(number: Int = 1, mine: Bool = false, head: String = "h1", reviewed: String? = "h0", fingerprint: String? = nil, size: Int? = nil, created: Date = now) -> PRRecord {
    var record = PRRecord(
        ref: PRRef(repo: RepoRef(host: "github.com", owner: "o", name: "r"), number: number),
        summary: PullRequestSummary(number: number, title: "t", author: mine ? "me" : "them", headOid: head, baseRefName: "main", baseOid: "b"),
        eligibility: Eligibility(isMine: mine, exclusion: nil)
    )
    record.lastReviewedSha = reviewed
    record.lastReviewedFingerprint = reviewed == nil ? nil : "f0"
    record.diffFingerprint = fingerprint
    record.createdAt = created
    if let size {
        var summary = DiffSummary()
        summary.additions = size
        summary.files = 1
        record.diffSummary = summary
    }
    return record
}

private func run(
    _ status: RunStatus, trigger: RunTrigger = .autopilot, harness: String = "deep-review", closed: RunClosure? = nil,
    worst: Severity? = nil, worstCount: Int? = nil, fixed: Int? = nil, present: Int? = nil, head: String = "h1", fingerprint: String? = nil
) -> RunRecord {
    var run = RunRecord(
        id: "run-\(status.rawValue)", prKey: key, harnessId: harness, agent: .claude, mode: .headless, effort: "default",
        context: "default", postMode: .comment, status: status, startedAt: now, headSha: head
    )
    run.trigger = trigger
    run.closedAs = closed
    run.worstSeverity = worst
    run.worstCount = worstCount
    run.findingCount = worstCount
    run.fixedCount = fixed
    run.stillPresentCount = present
    run.fingerprint = fingerprint
    return run
}

private func event(_ type: EventType) -> EventRecord {
    EventRecord(id: 1, prKey: key, type: type, actor: nil, summary: "s", threadId: nil, createdAt: now, seenAt: nil)
}

private func held(_ reason: HeldPostReason = .gate) -> HeldPostRecord {
    HeldPostRecord(prKey: key, kind: .review, runId: "run-findingsReady", reason: reason, headSha: "h1", createdAt: now)
}

@Suite struct AutopilotReasonsTests {
    @Test func theTitlesSayWhatAutopilotDidInTheRowsOwnWords() {
        #expect(AttentionReason.autopilotPosted(worst: .high, count: 3).title == "Autopilot posted 3 high")
        #expect(AttentionReason.autopilotPosted(worst: .nit, count: 1).title == "Autopilot posted 1 nit")
        #expect(AttentionReason.autopilotPosted(worst: nil, count: 0).title == "Autopilot: nothing found")
        #expect(AttentionReason.readyToPost(worst: .high, count: 3).title == "3 high ready to post")
        #expect(AttentionReason.readyToPost(worst: nil, count: 0).title == "Ready to post")
        #expect(AttentionReason.recheckedSinceReview(fixed: 2, present: 1).title == "Updated since your review · re-check: 2 fixed, 1 still present")
        #expect(AttentionReason.recheckedSinceReview(fixed: 0, present: 2).title == "Updated since your review · re-check: 2 still present")
        #expect(AttentionReason.recheckedSinceReview(fixed: 0, present: 0).title == "Updated since your review · re-check: nothing to settle")
    }

    @Test func aPostAutopilotMadeIsYourMoveUntilThePullRequestIsOpened() {
        var overview = PROverview(
            pr: pr(reviewed: "h1"), unseen: [event(.autopilotPosted)], latestRun: run(.posted, worst: .high, worstCount: 3), trackedThreads: []
        )
        overview.latestAutomaticReview = run(.posted, worst: .high, worstCount: 3)
        let unseen = Attention.of(overview, now: now)
        #expect(unseen.group == .yourMove)
        #expect(unseen.reasons.first == .autopilotPosted(worst: .high, count: 3))
        overview.unseen = []
        #expect(Attention.of(overview, now: now).group == .done)
    }

    @Test func aReviewWithNothingToPostSaysSoUntilItIsSeen() {
        var overview = PROverview(
            pr: pr(reviewed: "h1"), unseen: [event(.autopilotPosted)], latestRun: run(.finished, closed: .noFindings, worst: nil, worstCount: 0),
            trackedThreads: []
        )
        overview.latestAutomaticReview = overview.latestRun
        #expect(Attention.of(overview, now: now).reasons == [.autopilotPosted(worst: nil, count: 0)])
    }

    @Test func aPostOnTheUsersOwnPullRequestOrByTheUserIsNotAutopilotsNews() {
        var mine = PROverview(pr: pr(mine: true, reviewed: "h1"), unseen: [event(.autopilotPosted)], latestRun: run(.posted), trackedThreads: [])
        mine.latestAutomaticReview = run(.posted)
        #expect(!Attention.of(mine, now: now).reasons.contains { if case .autopilotPosted = $0 { true } else { false } })
        var manual = PROverview(pr: pr(reviewed: "h1"), unseen: [], latestRun: run(.posted, trigger: .manual), trackedThreads: [])
        manual.latestAutomaticReview = nil
        #expect(Attention.of(manual, now: now).group == .done)
    }

    @Test func aHeldReviewReadsAsReadyToPostAndAnyOtherWaitingOneAsFindingsWaiting() {
        let waiting = run(.findingsReady, worst: .high, worstCount: 3)
        var overview = PROverview(pr: pr(reviewed: "h1"), unseen: [], latestRun: waiting, trackedThreads: [], pendingRun: waiting)
        #expect(Attention.of(overview, now: now).reasons.first == .findingsWaiting)
        overview.heldReview = held()
        #expect(Attention.of(overview, now: now).reasons.first == .readyToPost(worst: .high, count: 3))
        #expect(Attention.of(overview, now: now).group == .yourMove)
    }

    @Test func anAutomaticReCheckSaysWhatItSettledWhileTheNewCodeStillWaitsForTheUser() {
        let recheck = run(.posted, harness: HarnessTemplate.recheckID, fixed: 2, present: 1, head: "h2", fingerprint: "f2")
        var record = pr(head: "h2", reviewed: "h0", fingerprint: "f2")
        record.lastReviewedFingerprint = "f0"
        let overview = PROverview(pr: record, unseen: [], latestRun: recheck, trackedThreads: [])
        #expect(Attention.of(overview, now: now).reasons == [.recheckedSinceReview(fixed: 2, present: 1)])
        // A re-check at older content says nothing about this one.
        let stale = run(.posted, harness: HarnessTemplate.recheckID, fixed: 2, present: 1, head: "h1", fingerprint: "f1")
        #expect(Attention.of(PROverview(pr: record, unseen: [], latestRun: stale, trackedThreads: []), now: now).reasons == [.updatedSinceReview])
        // The user's own re-check isn't autopilot's.
        let manual = run(.posted, trigger: .manual, harness: HarnessTemplate.recheckID, fixed: 2, present: 1, head: "h2", fingerprint: "f2")
        #expect(Attention.of(PROverview(pr: record, unseen: [], latestRun: manual, trackedThreads: []), now: now).reasons == [.updatedSinceReview])
    }

    @Test func anAutomaticReCheckDoesntTurnTheNewCodeIntoAnAutopilotPostNews() {
        let recheck = run(.posted, harness: HarnessTemplate.recheckID, fixed: 1, present: 0, head: "h2", fingerprint: "f2")
        var record = pr(head: "h2", reviewed: "h0", fingerprint: "f2")
        record.lastReviewedFingerprint = "f0"
        var overview = PROverview(pr: record, unseen: [event(.autopilotPosted)], latestRun: recheck, trackedThreads: [])
        overview.latestAutomaticReview = recheck
        let reasons = Attention.of(overview, now: now).reasons
        #expect(reasons == [.recheckedSinceReview(fixed: 1, present: 0)])
    }
}

@Suite struct RiskSortTests {
    private func overview(
        _ number: Int, pending: Severity? = nil, open: Severity? = nil, size: Int? = nil, created: Double = 0
    ) -> PROverview {
        let waiting = pending.map { run(.findingsReady, worst: $0, worstCount: 1) }
        var overview = PROverview(
            pr: pr(number: number, size: size, created: Date(timeIntervalSince1970: created)), unseen: [], latestRun: waiting,
            trackedThreads: [], pendingRun: waiting
        )
        overview.openSeverity = open
        return overview
    }

    private func order(_ overviews: [PROverview]) -> [Int] {
        PRListing.order(overviews, by: .risk).map(\.pr.number)
    }

    @Test func theWorstOpenFindingGoesFirstWhetherItWaitsForAClickOrIsPostedAndUnresolved() {
        let list = [overview(1, pending: .low), overview(2, open: .critical), overview(3, pending: .high), overview(4, open: .medium, size: 5)]
        #expect(order(list) == [2, 3, 4, 1])
        #expect(overview(5, pending: .low, open: .high).riskSeverity == .high)
    }

    @Test func ThenTheLargerChangeAndThenTheOneThatHasWaitedLonger() {
        let list = [
            overview(1, pending: .high, size: 10, created: 50), overview(2, pending: .high, size: 90, created: 90),
            overview(3, pending: .high, size: 10, created: 20),
        ]
        #expect(order(list) == [2, 3, 1])
    }

    @Test func pullRequestsWithNoFindingsKnownComeAfterThoseWithFindings() {
        let list = [overview(1, size: 500), overview(2, pending: .nit, size: 1), overview(3)]
        #expect(order(list) == [2, 1, 3])
        #expect(overview(1).riskSeverity == nil)
    }

    @Test func aPinnedPullRequestStillComesFirst() {
        var pinned = overview(1)
        pinned.preferences.pinned = true
        #expect(order([overview(2, pending: .critical), pinned]) == [1, 2])
    }
}

@Suite struct FindingsSummaryTests {
    private func finding(_ id: String, _ severity: Severity) -> ReviewFinding {
        ReviewFinding(id: id, path: "a", line: 1, quote: id, severity: severity, finding: id)
    }

    @Test func aRunKeepsHowManyFindingsAndTheWorstSeverityWithItsCount() {
        var record = run(.findingsReady)
        record.summarize(FindingsDocument(summary: "s", findings: [finding("a", .medium), finding("b", .high), finding("c", .high), finding("d", .nit)]))
        #expect(record.findingCount == 4 && record.worstSeverity == .high && record.worstCount == 2)
        record.summarize(FindingsDocument(summary: "s"))
        #expect(record.findingCount == 0 && record.worstSeverity == nil && record.worstCount == nil)
    }

    @Test func aReCheckKeepsHowItSettledTheThreads() {
        var record = run(.findingsReady)
        let resolutions = [
            ThreadResolution(threadId: "1", status: .fixed, evidence: "e"), ThreadResolution(threadId: "2", status: .fixedLater, evidence: "e"),
            ThreadResolution(threadId: "3", status: .stillPresent, evidence: "e"), ThreadResolution(threadId: "4", status: .unclear, evidence: "e"),
        ]
        record.summarize(FindingsDocument(summary: "s", resolutions: resolutions))
        #expect(record.fixedCount == 2 && record.stillPresentCount == 1)
    }

    @Test func theSummaryAndTheHeldReviewSurviveTheStoreAndReachTheOverview() async throws {
        let store = try StateStore()
        let record = pr(reviewed: nil)
        try await store.save(record)
        var waiting = run(.findingsReady, worst: .high, worstCount: 3)
        waiting.id = "r1"
        try await store.save(waiting)
        var posted = run(.posted, worst: .medium, worstCount: 1)
        posted.id = "r2"
        posted.startedAt = now.addingTimeInterval(-60)
        try await store.save(posted)
        _ = try await store.insert(HeldPostRecord(prKey: key, kind: .review, runId: "r1", reason: .gate, headSha: "h1", createdAt: now))
        try await store.save([FindingRecord(
            runId: "r2", findingId: "F1", prKey: key, fingerprint: "x", path: "a", requestedLine: 1, severity: .critical, category: "c",
            quote: "q", status: .posted, threadId: "T1"
        )])
        try await store.save(ThreadRecord(threadId: "T1", prKey: key, origin: .prpatrol, isResolved: false))
        let overview = try #require(try await store.overviews().first)
        #expect(overview.pendingRun?.worstSeverity == .high && overview.pendingRun?.worstCount == 3)
        #expect(overview.heldReview?.runId == "r1")
        #expect(overview.openSeverity == .critical)
        #expect(overview.latestAutomaticReview?.id == "r2")
        try await store.save(ThreadRecord(threadId: "T1", prKey: key, origin: .prpatrol, isResolved: true))
        #expect(try await store.overviews().first?.openSeverity == nil)
    }
}

@Suite struct HeldRowMarkTests {
    private let utc = TimeZone(identifier: "UTC")!

    private func row(_ reason: HeldPostReason, until: Date? = now.addingTimeInterval(3600), tried: Date? = nil) -> HeldPostRecord {
        HeldPostRecord(prKey: key, kind: .review, runId: "r", reason: reason, headSha: "h", createdAt: now, retryUntil: until, lastTriedAt: tried)
    }

    @Test func aRowThatWillPostOnItsOwnSaysWhyNotYetAndWhenItIsTriedNext() {
        let midnight: TimeInterval = 1_799_971_200
        let tried = Date(timeIntervalSince1970: midnight + 14 * 3600 + 120)
        #expect(row(.postFailed, tried: tried).mark(timeZone: utc) == "GitHub didn't answer at 14:02 · trying again after the next poll")
        #expect(row(.pendingReview).mark(timeZone: utc) == "Waiting for your pending review · posts once it is gone")
        #expect(row(.postFailed).mark(timeZone: utc) == "GitHub didn't answer · trying again after the next poll")
    }

    @Test func aRowThatWaitsForAClickHasNoMarkWhateverItsReason() {
        let reasons: [HeldPostReason] = [.askFirst, .gate, .confidenceFloor, .headMoved, .pendingReview, .postFailed, .approvedSince]
        for reason in reasons {
            #expect(row(reason, until: nil).mark(timeZone: utc) == nil, "\(reason)")
        }
        #expect(row(.gate).mark(timeZone: utc) == nil)
        #expect(row(.headMoved).mark(timeZone: utc) == nil)
    }
}
