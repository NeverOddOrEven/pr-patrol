import Foundation
import Testing
@testable import PRPatrolCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let minute: TimeInterval = 60
private let hour: TimeInterval = 3600
private let prKey = "github.com/org/repo#1"

private func config(enabled: Bool = true, replyMinutes: Double? = nil, repoReplyMinutes: Double? = nil) -> Config {
    var config = Config()
    var repository = RepositoryConfig(name: "org/repo")
    repository.autopilot = RepositoryAutopilot(enabled: enabled)
    repository.autopilot.replySettleMinutes = repoReplyMinutes
    config.repositories = [repository]
    if let replyMinutes { config.autopilot.replySettleMinutes = replyMinutes }
    return config
}

/// One of PR Patrol's threads on a pull request of someone else's, then the comments after it, as (author, minutes ago).
private func thread(
    _ after: [(author: String, minutesAgo: Double)], resolved: Bool = false, bots: Set<Int> = []
) -> ReviewThread {
    thread("T1", after, resolved: resolved, bots: bots)
}

private func thread(
    _ id: String, _ after: [(author: String, minutesAgo: Double)], resolved: Bool = false, bots: Set<Int> = []
) -> ReviewThread {
    var comments = [ThreadComment(
        id: "\(id)-c0", author: "me", body: Marker(runID: "r0", findingID: "f-\(id)", fingerprint: "fp").text,
        createdAt: now.addingTimeInterval(-10 * hour)
    )]
    for (index, entry) in after.enumerated() {
        comments.append(ThreadComment(
            id: "\(id)-c\(index + 1)", author: entry.author, body: "text", createdAt: now.addingTimeInterval(-entry.minutesAgo * minute),
            isBot: bots.contains(index)
        ))
    }
    return ReviewThread(id: id, isResolved: resolved, comments: comments)
}

private func record(
    threads: [ReviewThread], mine: Bool = false, changedHoursAgo: Double = 6, reviewed: String? = "f1", fingerprint: String = "f1"
) -> PRRecord {
    var record = PRRecord(
        ref: PRRef(repo: RepoRef(host: "github.com", owner: "org", name: "repo"), number: 1),
        summary: PullRequestSummary(number: 1, title: "PR", author: mine ? "me" : "them", headOid: "h1"),
        eligibility: Eligibility(isMine: mine, exclusion: nil)
    )
    record.diffFingerprint = fingerprint
    record.contentChangedAt = now.addingTimeInterval(-changedHoursAgo * hour)
    record.eligibleSince = now.addingTimeInterval(-30 * hour)
    record.lastReviewedFingerprint = reviewed
    record.detail = PullRequestDetail(number: 1, threads: threads)
    return record
}

private func run(
    _ id: String, _ status: RunStatus, asked: [String: String]? = nil, trigger: RunTrigger = .autopilot, startedNothing: Bool? = nil,
    fingerprint: String? = "f1"
) -> RunRecord {
    var run = RunRecord(
        id: id, prKey: prKey, harnessId: "re-check", agent: .claude, mode: .headless, effort: "high", context: "default",
        postMode: .comment, status: status, startedAt: now.addingTimeInterval(-hour), headSha: "h1"
    )
    run.trigger = trigger
    run.fingerprint = fingerprint
    run.repliesAsked = asked
    run.startedNothing = startedNothing
    return run
}

/// The pull request as the store reads it: what waits is worked out from the stored comments and the runs.
private func pull(
    _ record: PRRecord, runs: [RunRecord] = [], limit: Int = 2, session: Bool = false, held: Set<String> = [], pending: Bool = false
) -> Autopilot.PullRequest {
    Autopilot.PullRequest(
        record: record, runs: runs, hasSession: session, heldRunIDs: held, openThreads: 1, hasPendingReview: pending,
        waitingReplies: Autopilot.waitingReplies(record: record, tracked: [], runs: runs, viewer: "me", limit: limit)
    )
}

private func input(
    _ pulls: [Autopilot.PullRequest], config: Config = config(), waive: Autopilot.Waivers = [],
    kinds: Set<Autopilot.Kind> = [.review, .recheck, .followUp]
) -> Autopilot.Input {
    Autopilot.Input(config: config, now: now, pullRequests: pulls, waive: waive, kinds: kinds)
}

private func verdict(_ pull: Autopilot.PullRequest, config: Config = config(), waive: Autopilot.Waivers = []) -> Autopilot.Verdict {
    Autopilot.verdict(for: pull, input([pull], config: config, waive: waive))
}

@Suite struct WaitingReplyTests {
    @Test func aReplyNobodyWasAskedAboutWaitsAndKnowsItsCommentAndTime() {
        let waiting = Autopilot.waitingReplies(
            record: record(threads: [thread([(author: "ana", minutesAgo: 45)])]), tracked: [], runs: [], viewer: "me", limit: 2
        )
        #expect(waiting == [Autopilot.WaitingReply(threadId: "T1", commentId: "T1-c1", at: now.addingTimeInterval(-45 * minute))])
    }

    @Test func aReplyAnAnswerRunWasAskedAboutNoLongerWaits() {
        let pulls = record(threads: [thread([(author: "ana", minutesAgo: 45)])])
        for status in [RunStatus.finished, .failed, .cancelled, .findingsReady] {
            let asked = [run("r", status, asked: ["T1": "T1-c1"])]
            #expect(Autopilot.waitingReplies(record: pulls, tracked: [], runs: asked, viewer: "me", limit: 2).isEmpty, "\(status)")
        }
    }

    @Test func aRunACrashCutShortDoesNotCountAsAskedAndANewReplyWaitsAgain() {
        let first = record(threads: [thread([(author: "ana", minutesAgo: 45)])])
        let cut = [run("r", .interrupted, asked: ["T1": "T1-c1"])]
        #expect(Autopilot.waitingReplies(record: first, tracked: [], runs: cut, viewer: "me", limit: 2).count == 1)

        let later = record(threads: [thread([(author: "ana", minutesAgo: 45), (author: "me", minutesAgo: 30), (author: "ana", minutesAgo: 5)])])
        let answered = [run("r", .finished, asked: ["T1": "T1-c1"])]
        #expect(Autopilot.waitingReplies(record: later, tracked: [], runs: answered, viewer: "me", limit: 3).map(\.commentId) == ["T1-c3"])
    }

    @Test func nothingWaitsOnTheUsersOwnPullRequestOrWhenTheThreadIsResolvedOrTheUsersWordIsLast() {
        let reply = [(author: "ana", minutesAgo: 45.0)]
        #expect(Autopilot.waitingReplies(record: record(threads: [thread(reply)], mine: true), tracked: [], runs: [], viewer: "me", limit: 2).isEmpty)
        #expect(Autopilot.waitingReplies(record: record(threads: [thread(reply, resolved: true)]), tracked: [], runs: [], viewer: "me", limit: 2).isEmpty)
        #expect(Autopilot.waitingReplies(record: record(threads: [thread(reply + [(author: "me", minutesAgo: 5)])]), tracked: [], runs: [], viewer: "me", limit: 2).isEmpty)
        #expect(Autopilot.waitingReplies(record: record(threads: [thread(reply)]), tracked: [], runs: [], viewer: nil, limit: 2).isEmpty)
    }

    @Test func aBotsCommentIsNotAReplyAndDoesNotHideOne() {
        let bot = record(threads: [thread([(author: "github-actions", minutesAgo: 45)], bots: [0])])
        #expect(Autopilot.waitingReplies(record: bot, tracked: [], runs: [], viewer: "me", limit: 2).isEmpty)
        let after = record(threads: [thread([(author: "ana", minutesAgo: 45), (author: "github-actions", minutesAgo: 40)], bots: [1])])
        #expect(Autopilot.waitingReplies(record: after, tracked: [], runs: [], viewer: "me", limit: 2).map(\.commentId) == ["T1-c1"])
    }

    @Test func theRoundLimitIsTheCallersAndStopsAnswersAtIt() {
        let twoRounds = record(threads: [thread([
            (author: "ana", minutesAgo: 300), (author: "me", minutesAgo: 280), (author: "ana", minutesAgo: 200),
            (author: "me", minutesAgo: 150), (author: "ana", minutesAgo: 45),
        ])])
        #expect(Autopilot.waitingReplies(record: twoRounds, tracked: [], runs: [], viewer: "me", limit: 2).isEmpty)
        #expect(Autopilot.waitingReplies(record: twoRounds, tracked: [], runs: [], viewer: "me", limit: 3).count == 1)
    }
}

@Suite struct FollowUpVerdictTests {
    private let settled = record(threads: [thread([(author: "ana", minutesAgo: 45)])])

    @Test func aSettledReplyAtUnchangedContentIsAFollowUpCandidate() {
        #expect(verdict(pull(settled)) == .candidate(.followUp))
        #expect(Autopilot.candidates(input([pull(settled)])).map(\.kind) == [.followUp])
    }

    @Test func aReplyWaitsForItsOwnQuietTimeAndSoDoesTheTimerAndUpNext() {
        let fresh = record(threads: [thread([(author: "ana", minutesAgo: 10)])])
        let due = now.addingTimeInterval(20 * minute)
        #expect(verdict(pull(fresh)) == .settling(.followUp, until: due))
        #expect(Autopilot.candidates(input([pull(fresh)])).isEmpty)
        #expect(Autopilot.upNext(input([pull(fresh)])).map(\.settlesAt) == [due])
        #expect(Autopilot.upNext(input([pull(fresh)])).map(\.kind) == [.followUp])
        #expect(Autopilot.nextSettle(input([pull(fresh)])) == due)
    }

    @Test func theQuietTimeIsTheRepositorysOwnBeforeTheGlobalOne() {
        let fresh = record(threads: [thread([(author: "ana", minutesAgo: 10)])])
        #expect(verdict(pull(fresh), config: config(replyMinutes: 5)) == .candidate(.followUp))
        #expect(verdict(pull(fresh), config: config(replyMinutes: 120, repoReplyMinutes: 5)) == .candidate(.followUp))
        #expect(verdict(pull(fresh), config: config(replyMinutes: 5, repoReplyMinutes: 60)) == .settling(.followUp, until: now.addingTimeInterval(50 * minute)))
    }

    @Test func theNewestOfSeveralRepliesSetsTheTime() {
        let two = record(threads: [
            thread("T1", [(author: "ana", minutesAgo: 90)]), thread("T2", [(author: "bo", minutesAgo: 10)]),
        ])
        #expect(verdict(pull(two)) == .settling(.followUp, until: now.addingTimeInterval(20 * minute)))
    }

    @Test func contentChangedSinceTheReviewMustHaveSettledToo() {
        let changed = record(threads: [thread([(author: "ana", minutesAgo: 45)])], changedHoursAgo: 1, reviewed: "old")
        // Both are waiting; the re-check is the earlier of the two, and the run it makes answers the reply as well.
        let verdict = verdict(pull(changed))
        #expect(verdict == .settling(.recheck, until: now.addingTimeInterval(3 * hour)))
    }

    @Test func aReCheckThatIsDueAnswersTheRepliesAndStaysAReCheck() {
        let changed = record(threads: [thread([(author: "ana", minutesAgo: 45)])], reviewed: "old")
        #expect(verdict(pull(changed)) == .candidate(.recheck))
    }

    @Test func aReCheckAlreadyMadeAtThisContentLeavesALaterReplyToAFollowUp() {
        let changed = record(threads: [thread([(author: "ana", minutesAgo: 45)])], reviewed: "old")
        let made = [run("earlier", .finished, asked: [:])]
        // The re-check ran at this content and was asked nothing; a reply since waits.
        #expect(verdict(pull(changed, runs: made)) == .candidate(.followUp))
    }

    @Test func aFollowUpNeverStartsWhereAnotherRunIsOrFindingsWaitOrItIsApprovedOrAReviewIsPending() {
        #expect(verdict(pull(settled, session: true)) == .excluded(.busy))
        var waiting = run("w", .findingsReady)
        waiting.closedAs = nil
        #expect(verdict(pull(settled, runs: [waiting])) == .excluded(.findingsWaiting))
        #expect(verdict(pull(settled, runs: [run("held", .finished)], held: ["held"])) == .excluded(.findingsWaiting))
        #expect(verdict(pull(settled, pending: true)) == .excluded(.pendingReview))
        var approved = settled
        approved.detail?.reviews = [SubmittedReview(id: "r", author: "carol", state: "APPROVED", submittedAt: now.addingTimeInterval(-hour))]
        #expect(verdict(pull(approved)) == .excluded(.approved))
    }

    @Test func notWhereAutopilotIsOffTheUserOwnsItOrItIsMuted() {
        #expect(verdict(pull(settled), config: config(enabled: false)) == .excluded(.autopilotOff))
        #expect(verdict(pull(record(threads: [thread([(author: "ana", minutesAgo: 45)])], mine: true))) == .excluded(.mine))
        var muted = config()
        muted.repositories[0].muted = true
        #expect(verdict(pull(settled), config: muted) == .excluded(.muted))
    }

    @Test func aSweepAsksOnlyForReviewsAndNeverStartsAFollowUp() {
        let kinds: Set<Autopilot.Kind> = [.review]
        #expect(Autopilot.candidates(input([pull(settled)], waive: .sweep, kinds: kinds)).isEmpty)
        // Waiving the settle time makes a fresh reply a candidate for the kinds that are asked for.
        let fresh = record(threads: [thread([(author: "ana", minutesAgo: 1)])])
        #expect(verdict(pull(fresh), waive: .settle) == .candidate(.followUp))
    }

    @Test func nothingToAnswerSaysSoAndLeavesTheOtherReasonsAlone() {
        let quiet = record(threads: [thread([(author: "ana", minutesAgo: 45), (author: "me", minutesAgo: 30)])])
        #expect(verdict(pull(quiet)) == .excluded(.reviewedAtThisContent))
        #expect(Autopilot.followUpVerdict(for: pull(quiet), input([pull(quiet)])) == .excluded(.nothingToAnswer))
    }

    @Test func aRunACrashCutShortIsRetriedOnceAndThenTheLoopStops() {
        let cut = { (id: String) in run(id, .interrupted, asked: ["T1": "T1-c1"], startedNothing: false) }
        #expect(verdict(pull(settled, runs: [cut("a")])) == .candidate(.followUp))
        #expect(verdict(pull(settled, runs: [cut("a"), cut("b")])) == .excluded(.interruptedTooOften))
        // One that was only waiting for a place spent nothing and is not counted.
        let waiting = { (id: String) in run(id, .interrupted, asked: ["T1": "T1-c1"], startedNothing: true) }
        #expect(verdict(pull(settled, runs: [waiting("a"), waiting("b"), waiting("c")])) == .candidate(.followUp))
        // A run by hand that was cut short doesn't count against the automatic bound.
        let byHand = { (id: String) in run(id, .interrupted, asked: ["T1": "T1-c1"], trigger: .manual, startedNothing: false) }
        #expect(verdict(pull(settled, runs: [byHand("a"), byHand("b")])) == .candidate(.followUp))
    }

    @Test func aReplyAfterTheCutShortRunsRepliesStartsTheCountAgain() {
        let reply = record(threads: [thread([(author: "ana", minutesAgo: 90), (author: "me", minutesAgo: 80), (author: "ana", minutesAgo: 45)])])
        let cut = { (id: String) in run(id, .interrupted, asked: ["T1": "T1-c1"], startedNothing: false) }
        #expect(verdict(pull(reply, runs: [cut("a"), cut("b")], limit: 3)) == .candidate(.followUp))
    }
}

@Suite struct FollowUpStoreTests {
    private func store(viewer: String? = "me") async throws -> StateStore {
        let state = try StateStore()
        var repo = RepoRecord(key: "github.com/org/repo", host: "github.com", name: "org/repo")
        repo.viewerLogin = viewer
        try await state.save(repo)
        try await state.save(record(threads: [thread([(author: "ana", minutesAgo: 45)])]))
        return state
    }

    @Test func theReadFillsInWhatWaitsFromTheStoredCommentsTheViewerAndTheLimit() async throws {
        let state = try await store()
        let found = try await state.autopilotPullRequests(repoKeys: ["github.com/org/repo"])
        #expect(found.first?.waitingReplies.map(\.commentId) == ["T1-c1"])
        // The limit is the repository's.
        let none = try await state.autopilotPullRequests(repoKeys: ["github.com/org/repo"], replyLimit: { _ in 0 })
        #expect(none.first?.waitingReplies.isEmpty == true)
    }

    @Test func aRepositoryWhoseViewerIsNotKnownYetHasNothingWaiting() async throws {
        let state = try await store(viewer: nil)
        let found = try await state.autopilotPullRequests(repoKeys: ["github.com/org/repo"])
        #expect(found.first?.waitingReplies.isEmpty == true)
    }

    @Test func aRunThatWasAskedIsReadAfterARestartAndTheReplyNoLongerWaits() async throws {
        let first = try await store()
        try await first.save(run("asked", .finished, asked: ["T1": "T1-c1"]))
        let found = try await first.autopilotPullRequests(repoKeys: ["github.com/org/repo"])
        #expect(found.first?.waitingReplies.isEmpty == true)
    }
}

@Suite struct FollowUpConfigTests {
    @Test func theDefaultsAreHalfAnHourAndTwoRoundsAndAnOldFileStillLoads() throws {
        let config = try ConfigCodec.decode("repositories: []\n")
        #expect(config.autopilot.replySettleMinutes == 30)
        #expect(config.review.talkToAuthorAfter == 2)
        #expect(Config().talkToAuthorAfter(forRepositoryKey: "github.com/any/where") == 2)
    }

    @Test func aRepositoryReplacesBothAndTheGlobalFillsTheRest() throws {
        var config = Config()
        config.review.talkToAuthorAfter = 4
        config.autopilot.replySettleMinutes = 20
        var repository = RepositoryConfig(name: "org/repo")
        config.repositories = [repository, RepositoryConfig(name: "org/other")]
        repository.talkToAuthorAfter = 3
        repository.autopilot.replySettleMinutes = 5
        config.repositories[0] = repository
        #expect(config.talkToAuthorAfter(forRepositoryKey: "github.com/org/repo") == 3)
        #expect(config.talkToAuthorAfter(forRepositoryKey: "github.com/org/other") == 4)
        #expect(config.autopilot(forRepositoryKey: "github.com/org/repo")?.replySettleMinutes == 5)
        #expect(config.autopilot(forRepositoryKey: "github.com/org/other")?.replySettleMinutes == 20)
        #expect(config.autopilot(forRepositoryKey: "github.com/org/repo")?.replySettleInterval == 300)
    }

    @Test func theNewKeysAreReadFromYAMLAndWrittenBack() throws {
        let text = """
        review:
          talkToAuthorAfter: 3
        autopilot:
          replySettleMinutes: 15
        repositories:
          - name: org/repo
            talkToAuthorAfter: 5
            autopilot:
              enabled: true
              replySettleMinutes: 2
        """
        let config = try ConfigCodec.decode(text)
        #expect(config.review.talkToAuthorAfter == 3)
        #expect(config.autopilot.replySettleMinutes == 15)
        #expect(config.repositories[0].talkToAuthorAfter == 5)
        #expect(config.repositories[0].autopilot.replySettleMinutes == 2)
        #expect(try ConfigCodec.decode(try ConfigCodec.encode(config)) == config)
    }

    @Test func nonsenseIsRefusedWithAMessage() throws {
        var config = Config()
        config.review.talkToAuthorAfter = 0
        #expect(ConfigValidator.problems(in: config).contains { $0.contains("talkToAuthorAfter") })
        config = Config()
        config.autopilot.replySettleMinutes = -1
        #expect(ConfigValidator.problems(in: config).contains { $0.contains("replySettleMinutes") })
        config = Config()
        var repository = RepositoryConfig(name: "org/repo")
        repository.talkToAuthorAfter = 0
        repository.autopilot.replySettleMinutes = .nan
        config.repositories = [repository]
        let problems = ConfigValidator.problems(in: config)
        #expect(problems.contains { $0.contains("org/repo") && $0.contains("talkToAuthorAfter") })
        #expect(problems.contains { $0.contains("org/repo") && $0.contains("replySettleMinutes") })
    }
}
