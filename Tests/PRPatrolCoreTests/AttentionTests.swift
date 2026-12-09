import Foundation
import Testing
@testable import PRPatrolCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func pr(
    mine: Bool = false, eligible: Bool = true, state: PullRequestState = .open, decision: String? = nil, head: String = "h1",
    reviewed: String? = nil, threads: [ReviewThread] = []
) -> PRRecord {
    var record = PRRecord(
        ref: PRRef(repo: RepoRef(host: "github.com", owner: "o", name: "r"), number: 1),
        summary: PullRequestSummary(number: 1, title: "t", author: mine ? "me" : "them", headOid: head, baseRefName: "main", baseOid: "b"),
        eligibility: Eligibility(isMine: mine, exclusion: eligible ? nil : "no label")
    )
    record.state = state
    record.reviewDecision = decision
    record.lastReviewedSha = reviewed
    record.detail = PullRequestDetail(number: 1, threads: threads)
    return record
}

private func makeThread(_ id: String, lastBy: String, resolved: Bool = false) -> ReviewThread {
    ReviewThread(id: id, isResolved: resolved, comments: [ThreadComment(id: id + "c", author: lastBy, body: "x")])
}

private func run(_ status: RunStatus, closed: RunClosure? = nil) -> RunRecord {
    var run = RunRecord(
        id: "r\(status.rawValue)", prKey: "github.com/o/r#1", harnessId: "h", agent: .claude, mode: .headless,
        effort: "default", context: "default", postMode: .comment, status: status, startedAt: now, headSha: "h1"
    )
    run.closedAs = closed
    return run
}

private func overview(
    _ record: PRRecord, unseen: [EventRecord] = [], latest: RunRecord? = nil, pending: RunRecord? = nil,
    tracked: [ThreadRecord] = [], preferences: PRPreferences? = nil, viewer: String? = "me"
) -> PROverview {
    PROverview(
        pr: record, unseen: unseen, latestRun: latest, trackedThreads: tracked, pendingRun: pending,
        preferences: preferences, viewer: viewer
    )
}

private func event(_ type: EventType) -> EventRecord {
    EventRecord(id: 1, prKey: "github.com/o/r#1", type: type, actor: "x", summary: "s", threadId: nil, createdAt: now, seenAt: nil)
}

private func tracked(_ id: String) -> ThreadRecord {
    ThreadRecord(threadId: id, prKey: "github.com/o/r#1", origin: .prpatrol, isResolved: false)
}

@Suite struct AttentionTests {
    @Test func aNewEligiblePRIsYourMoveBecauseItIsNotReviewed() {
        let result = Attention.of(overview(pr()), now: now)
        #expect(result.group == .yourMove)
        #expect(result.reasons == [.notReviewed(seenSince: nil)])
    }

    @Test func findingsWaitingAndAFailedRunEachNeedMe() {
        let waiting = Attention.of(overview(pr(reviewed: "h1"), latest: run(.findingsReady), pending: run(.findingsReady)), now: now)
        #expect(waiting.reasons.first == .findingsWaiting)
        let failed = Attention.of(overview(pr(reviewed: "h1"), latest: run(.failed)), now: now)
        #expect(failed.group == .yourMove)
        #expect(failed.reasons == [.failedRun])
    }

    @Test func aReviewCutShortByAQuitNeedsMeButIsNotAFailure() {
        let cut = Attention.of(overview(pr(reviewed: "h1"), latest: run(.interrupted)), now: now)
        #expect(cut.group == .yourMove)
        #expect(cut.reasons == [.interruptedRun])
        #expect(PRChip.of(overview(pr(reviewed: "h1"), latest: run(.interrupted))) == .interrupted)
    }

    @Test func aPushSinceMyReviewNeedsMeAgain() {
        var record = pr(head: "h2", reviewed: "h1")
        record.diffFingerprint = "new"
        record.lastReviewedFingerprint = "old"
        #expect(Attention.of(overview(record), now: now).reasons == [.updatedSinceReview])
    }

    @Test func aReviewedUpToDatePRWithNothingOpenIsDone() {
        let result = Attention.of(overview(pr(reviewed: "h1"), latest: run(.posted)), now: now)
        #expect(result.group == .done)
        #expect(result.reasons.isEmpty)
    }

    @Test func aThreadWhoseLastWordIsSomeoneElsesNeedsMeAndMineWaitsOnThem() {
        let theirs = pr(reviewed: "h1", threads: [makeThread("t1", lastBy: "author")])
        #expect(Attention.of(overview(theirs, tracked: [tracked("t1")]), now: now).reasons == [.unansweredThread(count: 1)])
        let mine = pr(reviewed: "h1", threads: [makeThread("t1", lastBy: "me")])
        let waiting = Attention.of(overview(mine, tracked: [tracked("t1")]), now: now)
        #expect(waiting.group == .waitingOnOthers)
        #expect(waiting.reasons == [.awaitingReply(count: 1)])
        // A resolved thread, or one I'm not tracking, doesn't count.
        let resolved = pr(reviewed: "h1", threads: [makeThread("t1", lastBy: "author", resolved: true), makeThread("t2", lastBy: "author")])
        #expect(Attention.of(overview(resolved, tracked: [tracked("t1")]), now: now).group == .done)
    }

    @Test func withoutKnowingWhoIAmNoThreadCounts() {
        let record = pr(reviewed: "h1", threads: [makeThread("t1", lastBy: "author")])
        #expect(Attention.of(overview(record, tracked: [tracked("t1")], viewer: nil), now: now).group == .done)
    }

    @Test func onMyOwnPRChangesRequestedApprovalAndFeedbackNeedMe() {
        #expect(Attention.of(overview(pr(mine: true, decision: "CHANGES_REQUESTED")), now: now).reasons == [.changesRequested])
        #expect(Attention.of(overview(pr(mine: true, decision: "APPROVED")), now: now).reasons == [.approved])
        let feedback = Attention.of(overview(pr(mine: true), unseen: [event(.newFeedback), event(.threadReply)]), now: now)
        #expect(feedback.reasons == [.newFeedback(count: 2)])
        // Nothing yet: waiting on a reviewer, and never "not reviewed" for my own work.
        let quiet = Attention.of(overview(pr(mine: true)), now: now)
        #expect(quiet.group == .waitingOnOthers)
        #expect(quiet.reasons == [.awaitingReview])
    }

    @Test func snoozedPRsWaitAndComeBackOnAPushOrWhenTheTimeIsUp() {
        var preferences = PRPreferences(prKey: "github.com/o/r#1")
        preferences.snoozeSha = "h1"
        #expect(Attention.of(overview(pr(), preferences: preferences), now: now).group == .waitingOnOthers)
        #expect(Attention.of(overview(pr(), preferences: preferences), now: now).reasons == [.snoozed(until: nil)])
        // A push ends it.
        #expect(Attention.of(overview(pr(head: "h2"), preferences: preferences), now: now).group == .yourMove)

        preferences = PRPreferences(prKey: "github.com/o/r#1")
        preferences.snoozeUntil = now.addingTimeInterval(3_600)
        #expect(Attention.of(overview(pr(), preferences: preferences), now: now).group == .waitingOnOthers)
        #expect(Attention.of(overview(pr(), preferences: preferences), now: now.addingTimeInterval(3_601)).group == .yourMove)
    }

    @Test func pullRequestsThatAreClosedOrNotEligibleAreInNoGroup() {
        #expect(Attention.of(overview(pr(state: .merged)), now: now).group == nil)
        #expect(Attention.of(overview(pr(eligible: false)), now: now).group == nil)
    }

    @Test func everyOpenEligiblePRIsInExactlyOneGroupWhateverItsState() {
        let flags = [false, true]
        var checked = 0
        for mine in flags { for decision in [nil, "APPROVED", "CHANGES_REQUESTED"] as [String?] {
            for reviewed in [nil, "h1"] as [String?] { for head in ["h1", "h2"] {
                for runs in [nil, RunStatus.failed, .findingsReady, .posted] as [RunStatus?] {
                    for thread in [nil, "author", "me"] as [String?] { for snoozed in flags { for unseen in flags {
                        let threads = thread.map { [makeThread("t", lastBy: $0)] } ?? []
                        let record = pr(mine: mine, decision: decision, head: head, reviewed: reviewed, threads: threads)
                        var preferences = PRPreferences(prKey: record.key)
                        if snoozed { preferences.snoozeSha = "h1" }
                        let latest = runs.map { run($0) }
                        let item = overview(
                            record, unseen: unseen ? [event(.newFeedback)] : [], latest: latest,
                            pending: runs == .findingsReady ? latest : nil, tracked: thread == nil ? [] : [tracked("t")],
                            preferences: preferences
                        )
                        let result = Attention.of(item, now: now)
                        let groups = [PRFilter.yourMove, PRFilter.waitingOnOthers, PRFilter.done].filter { $0.includes(item, hasSession: false, now: now) }
                        #expect(groups.count == 1)
                        // The reasons and the group agree.
                        #expect(result.group != nil)
                        #expect((result.group == .done) == result.reasons.isEmpty)
                        checked += 1
                    } } }
                }
            } }
        } }
        #expect(checked == 2 * 3 * 2 * 2 * 4 * 3 * 2 * 2)
    }

    @Test func tomorrowMeansTheNextLocalEightAM() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        let evening = calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 22, minute: 30))!
        let expected = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 8))!
        #expect(Snooze.tomorrow(from: evening, calendar: calendar) == expected)
        let early = calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 1))!
        #expect(Snooze.tomorrow(from: early, calendar: calendar) == expected)
    }
}

@Suite struct PreferencesStoreTests {
    private func saved(_ store: StateStore, eligible: Bool = true, head: String = "h1", at date: Date) async throws {
        try await store.commit(pr: pr(eligible: eligible, head: head), threads: [], seen: [], events: [], at: date)
    }

    @Test func eligibleSinceIsNotedOnceAndLaterPollsDoNotMoveIt() async throws {
        let store = try StateStore()
        let first = now
        try await saved(store, eligible: false, at: first)
        #expect(try await store.pr("github.com/o/r#1")?.eligibleSince == nil)
        try await saved(store, at: first.addingTimeInterval(60))
        try await saved(store, head: "h2", at: first.addingTimeInterval(120))
        #expect(try await store.pr("github.com/o/r#1")?.eligibleSince == first.addingTimeInterval(60))
        // Ineligible again, then eligible again: still the first time.
        try await saved(store, eligible: false, at: first.addingTimeInterval(180))
        try await saved(store, at: first.addingTimeInterval(240))
        #expect(try await store.pr("github.com/o/r#1")?.eligibleSince == first.addingTimeInterval(60))
    }

    @Test func preferencesSurvivePollsAndAreDroppedWhenBackToDefault() async throws {
        let store = try StateStore()
        try await saved(store, at: now)
        try await store.updatePreferences(prKey: "github.com/o/r#1") { $0.pinned = true; $0.snoozeSha = "h1" }
        try await saved(store, head: "h2", at: now.addingTimeInterval(60))
        let overview = try #require(try await store.overviews().first)
        #expect(overview.preferences.pinned)
        #expect(overview.preferences.snoozeSha == "h1")
        try await store.updatePreferences(prKey: "github.com/o/r#1") { $0 = PRPreferences(prKey: $0.prKey) }
        #expect(try await store.overviews().first?.preferences.isDefault == true)
    }

    @Test func markingUnseenBringsBackTheLatestActivityOnly() async throws {
        let store = try StateStore()
        try await saved(store, at: now)
        try await store.add([PatrolEvent(.threadReply, summary: "a"), PatrolEvent(.threadReply, summary: "b")], prKey: "github.com/o/r#1", at: now)
        try await store.markSeen(prKey: "github.com/o/r#1", at: now)
        #expect(try await store.overviews().first?.unseen.isEmpty == true)
        #expect(try await store.markLatestUnseen(prKey: "github.com/o/r#1"))
        #expect(try await store.overviews().first?.unseen.map(\.summary) == ["b"])
        #expect(try await store.markLatestUnseen(prKey: "github.com/o/missing#9") == false)
    }
}

@Suite struct MutingTests {
    private func polled(_ number: Int, repo: String = "r") -> PolledEvent {
        let ref = PRRef(repo: RepoRef(host: "github.com", owner: "o", name: repo), number: number)
        return PolledEvent(pr: ref, title: "t", event: PatrolEvent(.threadReply, actor: "a", summary: "s"))
    }

    @Test func aMutedPRAndAMutedRepositoryMakeNoNotificationButOthersStillDo() {
        var config = NotificationConfig()
        config.systemNotifications = true
        let events = [polled(1), polled(2), polled(3, repo: "other")]
        #expect(NotificationPlanner.plan(events, config: config).count == 2)
        let muted = NotificationPlanner.plan(events, config: config, muted: ["github.com/o/r#1", "github.com/o/other"])
        #expect(muted.flatMap(\.prKeys) == ["github.com/o/r#2"])
        #expect(NotificationPlanner.plan(events, config: config, muted: ["github.com/o/r", "github.com/o/other"]).isEmpty)
    }

    @Test func theDockBadgeCountsWhatNeedsMeByDefaultAndSkipsMutedOnes() {
        let needs = overview(pr())
        var mutedByPR = overview(pr())
        mutedByPR.preferences.muted = true
        let done = overview(pr(reviewed: "h1"), latest: run(.posted))
        let unseen = overview(pr(reviewed: "h1"), unseen: [event(.threadReply)], latest: run(.posted))
        let all = [needs, mutedByPR, done, unseen]
        #expect(DockBadge.count(all, mode: .yourMove, now: now) == 1)
        #expect(DockBadge.count(all, mode: .unseen, now: now) == 1)
        #expect(DockBadge.count(all, mode: .yourMove, mutedRepositories: ["github.com/o/r"], now: now) == 0)
        #expect(NotificationConfig().dockBadgeCounts == .yourMove)
    }
}

@Suite struct ListingTests {
    private func item(_ number: Int, title: String = "Fix", repo: String = "r", updated: Double = 0, created: Double = 0, size: (Int, Int)? = nil, pinned: Bool = false, labels: [String] = []) -> PROverview {
        var record = pr()
        record.number = number
        record.key = "github.com/o/\(repo)#\(number)"
        record.repo = "o/\(repo)"
        record.title = title
        record.labels = labels
        record.updatedAt = Date(timeIntervalSince1970: updated)
        record.createdAt = Date(timeIntervalSince1970: created)
        if let size {
            var summary = DiffSummary()
            summary.additions = size.0
            summary.deletions = size.1
            summary.files = 3
            record.diffSummary = summary
        }
        var preferences = PRPreferences(prKey: record.key)
        preferences.pinned = pinned
        return overview(record, preferences: preferences)
    }

    @Test func everyWordOfTheSearchMustMatchSomewhere() {
        let target = item(12, title: "Fix the parser", labels: ["ready for review"])
        #expect(PRListing.matches(target, query: ""))
        #expect(PRListing.matches(target, query: "parser"))
        #expect(PRListing.matches(target, query: "PARSER fix"))
        #expect(PRListing.matches(target, query: "#12"))
        #expect(PRListing.matches(target, query: "ready"))
        #expect(PRListing.matches(target, query: "o/r"))
        #expect(!PRListing.matches(target, query: "parser nope"))
    }

    @Test func pinnedPullRequestsComeFirstWhateverTheOrder() {
        let list = [item(1, updated: 30), item(2, updated: 10, pinned: true), item(3, updated: 20)]
        #expect(PRListing.order(list, by: .updated).map(\.pr.number) == [2, 1, 3])
    }

    @Test func eachOrderIsStable() {
        let list = [item(1, updated: 1, created: 5, size: (1, 1)), item(2, updated: 9, created: 1, size: (50, 5)), item(3, updated: 9, created: 1)]
        #expect(PRListing.order(list, by: .updated).map(\.pr.number) == [2, 3, 1])
        #expect(PRListing.order(list, by: .created).map(\.pr.number) == [1, 2, 3])
        // A change whose size isn't known yet goes last.
        #expect(PRListing.order(list, by: .size).map(\.pr.number) == [2, 1, 3])
        let repos = [item(4, repo: "b"), item(2, repo: "a"), item(1, repo: "a")]
        #expect(PRListing.order(repos, by: .repository).map(\.pr.number) == [1, 2, 4])
    }

    @Test func onlyAReviewUnderWayOrAnOpenSessionCountsAsInProgress() {
        #expect(PRChip.reviewing(since: now).isInProgress)
        #expect(PRChip.sessionOpen.isInProgress)
        // Findings that are ready wait on me, whatever the session is doing.
        for chip in [PRChip.eligible, .findingsReady, .reviewed(sha: "abc"), .updatedSinceReview, .failed, .merged, .closed] {
            #expect(!chip.isInProgress)
        }
    }

    @Test func theSizeLineReadsPlainly() {
        var summary = DiffSummary()
        summary.additions = 120
        summary.deletions = 8
        summary.files = 1
        #expect(summary.sizeLine == "+120 −8 · 1 file")
        summary.files = 5
        #expect(summary.sizeLine == "+120 −8 · 5 files")
    }
}
