import Foundation
import Testing
@testable import PRPatrolCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let hour: TimeInterval = 3600

private func config(enabled: Bool = true, settleHours: Double? = nil, muted: Bool = false) -> Config {
    var config = Config()
    var repository = RepositoryConfig(name: "org/repo")
    repository.muted = muted
    repository.autopilot = RepositoryAutopilot(enabled: enabled)
    repository.autopilot.settleHours = settleHours
    config.repositories = [repository]
    return config
}

/// A settled, never-reviewed, other person's pull request: the plainest candidate.
private func record(
    _ number: Int = 1, mine: Bool = false, eligible: Bool = true, state: PullRequestState = .open, changedHoursAgo: Double? = 5,
    eligibleHoursAgo: Double = 30, reviewed: String? = nil, fingerprint: String? = "f1", head: String = "h1"
) -> PRRecord {
    var record = PRRecord(
        ref: PRRef(repo: RepoRef(host: "github.com", owner: "org", name: "repo"), number: number),
        summary: PullRequestSummary(number: number, title: "PR \(number)", author: mine ? "me" : "them", headOid: head),
        eligibility: Eligibility(isMine: mine, exclusion: eligible ? nil : "no label")
    )
    record.state = state
    record.diffFingerprint = fingerprint
    record.contentChangedAt = changedHoursAgo.map { now.addingTimeInterval(-$0 * hour) }
    record.eligibleSince = now.addingTimeInterval(-eligibleHoursAgo * hour)
    record.lastReviewedFingerprint = reviewed
    return record
}

private func run(
    _ status: RunStatus, trigger: RunTrigger = .autopilot, fingerprint: String? = "f1", head: String = "h1", closed: RunClosure? = nil,
    id: String = "run", startedHoursAgo: Double = 1
) -> RunRecord {
    var run = RunRecord(
        id: id, prKey: "github.com/org/repo#1", harnessId: "h", agent: .claude, mode: .headless, effort: "high",
        context: "default", postMode: .comment, status: status, startedAt: now.addingTimeInterval(-startedHoursAgo * hour), headSha: head
    )
    run.trigger = trigger
    run.fingerprint = fingerprint
    run.closedAs = closed
    return run
}

private func pull(
    _ record: PRRecord = record(), runs: [RunRecord] = [], preferences: PRPreferences? = nil, session: Bool = false,
    held: Set<String> = [], threads: Int = 0, pending: Bool = false
) -> Autopilot.PullRequest {
    Autopilot.PullRequest(
        record: record, preferences: preferences, runs: runs, hasSession: session, heldRunIDs: held, openThreads: threads,
        hasPendingReview: pending
    )
}

private func input(
    _ pulls: [Autopilot.PullRequest], config: Config = config(), waive: Autopilot.Waivers = [],
    kinds: Set<Autopilot.Kind> = [.review, .recheck]
) -> Autopilot.Input {
    Autopilot.Input(config: config, now: now, pullRequests: pulls, waive: waive, kinds: kinds)
}

private func verdict(_ pull: Autopilot.PullRequest, config: Config = config(), waive: Autopilot.Waivers = []) -> Autopilot.Verdict {
    Autopilot.verdict(for: pull, input([pull], config: config, waive: waive))
}

private func approval(by author: String = "carol", hoursAgo: Double, state: String = "APPROVED") -> SubmittedReview {
    SubmittedReview(id: "r-\(author)-\(hoursAgo)", author: author, state: state, submittedAt: now.addingTimeInterval(-hoursAgo * hour))
}

@Suite struct AutopilotCandidateTests {
    @Test func aSettledUnreviewedPullRequestIsACandidate() {
        #expect(verdict(pull()) == .candidate(.review))
        #expect(Autopilot.candidates(input([pull()])).map(\.prKey) == ["github.com/org/repo#1"])
    }

    @Test func theUsersOwnPullRequestsAreNeverCandidates() {
        #expect(verdict(pull(record(mine: true))) == .excluded(.mine))
        #expect(verdict(pull(record(mine: true)), waive: .sweep) == .excluded(.mine))
    }

    @Test func aPullRequestThatIsNotOpenOrNotEligibleIsNot() {
        #expect(verdict(pull(record(state: .merged))) == .excluded(.notOpen))
        #expect(verdict(pull(record(eligible: false))) == .excluded(.notEligible))
    }

    @Test func autopilotMustBeOnInTheRepository() {
        #expect(verdict(pull(), config: config(enabled: false)) == .excluded(.autopilotOff))
        // A sweep ignores that, and uses the global settings where the repository has none of its own.
        #expect(verdict(pull(), config: config(enabled: false), waive: .autopilotOff) == .candidate(.review))
    }

    @Test func aPullRequestNotYetSettledWaitsForItsSettleTime() {
        let fresh = record(changedHoursAgo: 1)
        #expect(verdict(pull(fresh)) == .settling(.review, until: now.addingTimeInterval(3 * hour)))
        #expect(Autopilot.candidates(input([pull(fresh)])).isEmpty)
        #expect(Autopilot.upNext(input([pull(fresh)])).map(\.settlesAt) == [now.addingTimeInterval(3 * hour)])
    }

    @Test func theSettleTimeIsTheRepositorysOwnBeforeTheGlobalOne() {
        var global = config(settleHours: nil)
        global.autopilot.settleHours = 8
        #expect(verdict(pull(record(changedHoursAgo: 5)), config: global) == .settling(.review, until: now.addingTimeInterval(3 * hour)))
        #expect(verdict(pull(record(changedHoursAgo: 5)), config: config(settleHours: 2)) == .candidate(.review))
    }

    @Test func aSweepIgnoresTheSettleTime() {
        #expect(verdict(pull(record(changedHoursAgo: 0.1)), waive: .settle) == .candidate(.review))
    }

    @Test func noSettleClockMeansNotACandidateUntilItHasOne() {
        #expect(verdict(pull(record(changedHoursAgo: nil))) == .excluded(.noSettleClock))
        #expect(verdict(pull(record(changedHoursAgo: nil)), waive: .settle) == .candidate(.review))
        #expect(verdict(pull(record(fingerprint: nil))) == .excluded(.noContentFingerprint))
    }

    @Test func mutedAndSnoozedPullRequestsAreLeftAlone() {
        var muted = PRPreferences(prKey: "github.com/org/repo#1")
        muted.muted = true
        #expect(verdict(pull(preferences: muted)) == .excluded(.muted))
        var snoozed = PRPreferences(prKey: "github.com/org/repo#1")
        snoozed.snoozeUntil = now.addingTimeInterval(hour)
        #expect(verdict(pull(preferences: snoozed)) == .excluded(.snoozed))
        #expect(verdict(pull(), config: config(muted: true)) == .excluded(.muted))
    }

    @Test func aSessionOrAWaitingOrRunningRunBlocksIt() {
        #expect(verdict(pull(session: true)) == .excluded(.busy))
    }

    @Test func aRunWithFindingsWaitingOrHeldBlocksIt() {
        #expect(verdict(pull(runs: [run(.findingsReady, trigger: .manual)])) == .excluded(.findingsWaiting))
        let held = run(.posted, fingerprint: "f1", id: "held")
        #expect(verdict(pull(runs: [held], held: ["held"])) == .excluded(.findingsWaiting))
    }

    @Test func aStaleAutomaticRunWaitingAtOlderContentDoesNotBlockAFreshReview() {
        // The branch moved while it was reviewed, so it was held; once the new content settles a fresh one starts.
        let stale = run(.findingsReady, fingerprint: "older")
        #expect(verdict(pull(runs: [stale], held: [stale.id])) == .candidate(.review))
        // The user's own run waiting is never stale, and an automatic one at this content isn't either.
        #expect(verdict(pull(runs: [run(.findingsReady, trigger: .manual, fingerprint: "older")])) == .excluded(.findingsWaiting))
        #expect(verdict(pull(runs: [run(.findingsReady, fingerprint: "f1")])) == .excluded(.findingsWaiting))
    }

    @Test(arguments: [RunStatus.finished, .failed, .cancelled, .posted])
    func anAutomaticRunAtThisContentIsAnAttemptWhateverBecameOfIt(status: RunStatus) {
        #expect(verdict(pull(runs: [run(status)])) == .excluded(.attemptedAtThisContent))
    }

    @Test func aSupersededRunIsAnAttempt() {
        #expect(verdict(pull(runs: [run(.finished, closed: .superseded)])) == .excluded(.attemptedAtThisContent))
    }

    @Test func cancellingARunDoesNotRestartTheSameReviewAtTheNextPoll() {
        #expect(verdict(pull(runs: [run(.cancelled)])) == .excluded(.attemptedAtThisContent))
    }

    @Test func aSweepsRunCountsAsAnAttemptToo() {
        #expect(verdict(pull(runs: [run(.failed, trigger: .sweep)])) == .excluded(.attemptedAtThisContent))
    }

    @Test func aRunTheUserStartedIsNotAnAutomaticAttempt() {
        #expect(verdict(pull(runs: [run(.failed, trigger: .manual)])) == .candidate(.review))
    }

    @Test func aRunAtOtherContentIsNotAnAttemptAtThis() {
        #expect(verdict(pull(runs: [run(.failed, fingerprint: "older")])) == .candidate(.review))
    }

    @Test func aRunThatNeverGotAFingerprintCountsByItsHead() {
        #expect(verdict(pull(runs: [run(.failed, fingerprint: nil, head: "h1")])) == .excluded(.attemptedAtThisContent))
        #expect(verdict(pull(runs: [run(.failed, fingerprint: nil, head: "older")])) == .candidate(.review))
    }

    @Test func aRunAQuitOrCrashCutShortIsNoAttempt() {
        #expect(verdict(pull(runs: [run(.interrupted)])) == .candidate(.review))
    }

    @Test func afterTwoInterruptedAutomaticRunsAtOneContentItIsLeftAlone() {
        let one = pull(runs: [run(.interrupted, id: "a")])
        #expect(verdict(one) == .candidate(.review))
        let two = pull(runs: [run(.interrupted, id: "a"), run(.interrupted, id: "b")])
        #expect(verdict(two) == .excluded(.interruptedTooOften))
        #expect(Autopilot.interruptedAttemptLimit == 2)
        // Other content starts afresh.
        let other = pull(runs: [run(.interrupted, fingerprint: "x", id: "a"), run(.interrupted, fingerprint: "x", id: "b")])
        #expect(verdict(other) == .candidate(.review))
    }

    @Test func aRunThatOnlyWaitedForAPlaceIsNoStepTowardTheBound() {
        func waited(_ id: String) -> RunRecord {
            var run = run(.interrupted, id: id)
            run.startedNothing = true
            return run
        }
        #expect(verdict(pull(runs: [waited("a"), waited("b"), waited("c")])) == .candidate(.review))
        var spent = run(.interrupted, id: "d")
        spent.startedNothing = false
        #expect(verdict(pull(runs: [waited("a"), spent, run(.interrupted, id: "e")])) == .excluded(.interruptedTooOften))
    }

    @Test func theInterruptedBoundIsReusableForAnyContent() {
        let runs = [run(.interrupted, id: "a"), run(.interrupted, trigger: .sweep, id: "b"), run(.interrupted, trigger: .manual, id: "c")]
        let attempts = Autopilot.attempts(in: runs) { _ in true }
        #expect(attempts == Autopilot.Attempts(made: false, interrupted: 2))
        #expect(attempts.exhausted)
    }

    @Test func anApprovalAtThisContentLeavesItAlone() {
        var approved = record()
        approved.detail = PullRequestDetail(number: 1, reviews: [approval(hoursAgo: 2)])
        #expect(verdict(pull(approved)) == .excluded(.approved))
    }

    @Test func anApprovalBeforeTheContentChangedDoesNotCount() {
        var approved = record(changedHoursAgo: 5)
        approved.detail = PullRequestDetail(number: 1, reviews: [approval(hoursAgo: 8)])
        #expect(verdict(pull(approved)) == .candidate(.review))
    }

    @Test func changesRequestedOrCommentsFromOthersDoNotStopIt() {
        var other = record()
        other.detail = PullRequestDetail(number: 1, reviews: [
            approval(by: "dave", hoursAgo: 2, state: "CHANGES_REQUESTED"), approval(by: "erin", hoursAgo: 2, state: "COMMENTED"),
        ])
        #expect(verdict(pull(other)) == .candidate(.review))
    }

    @Test func aWithdrawnApprovalAndTheAuthorsOwnDoNotCount() {
        var other = record()
        other.detail = PullRequestDetail(number: 1, reviews: [
            approval(by: "carol", hoursAgo: 3), approval(by: "carol", hoursAgo: 2, state: "DISMISSED"),
            approval(by: "them", hoursAgo: 2),
        ])
        #expect(verdict(pull(other)) == .candidate(.review))
    }

    @Test func aPendingReviewOfTheUsersStopsIt() {
        #expect(verdict(pull(pending: true)) == .excluded(.pendingReview))
    }

    @Test func aReviewedPullRequestWhoseContentChangedIsAReCheckCandidateOnlyWithOpenThreads() {
        let changed = record(reviewed: "old", fingerprint: "new")
        #expect(verdict(pull(changed, threads: 2)) == .candidate(.recheck))
        #expect(verdict(pull(changed, threads: 0)) == .excluded(.nothingToRecheck))
        #expect(verdict(pull(record(reviewed: "f1"), threads: 2)) == .excluded(.reviewedAtThisContent))
    }

    @Test func anAutomaticReCheckAtThisContentIsNotRepeated() {
        // It doesn't mark the pull request reviewed, so only the attempt rule keeps it from running again.
        let changed = record(reviewed: "old", fingerprint: "new")
        #expect(verdict(pull(changed, runs: [run(.finished, fingerprint: "new")], threads: 1)) == .excluded(.attemptedAtThisContent))
    }

    @Test func aSweepTakesOnlyTheUnreviewed() {
        let pulls = [pull(record(1)), pull(record(2, reviewed: "old", fingerprint: "new"), threads: 1)]
        #expect(Autopilot.candidates(input(pulls, waive: .sweep, kinds: [.review])).map(\.kind) == [.review])
        #expect(Autopilot.candidates(input(pulls)).map(\.kind).sorted { $0.rawValue < $1.rawValue } == [.recheck, .review])
    }

    @Test func candidatesAreOrderedOldestEligibleFirst() {
        var other = config()
        other.repositories[0].autopilot.enabled = true
        let pulls = [
            pull(record(1, eligibleHoursAgo: 10)), pull(record(2, eligibleHoursAgo: 50)), pull(record(3, eligibleHoursAgo: 30)),
        ]
        #expect(Autopilot.candidates(input(pulls)).map(\.prKey) == [2, 3, 1].map { "github.com/org/repo#\($0)" })
    }

    @Test func enablingAutopilotMakesTheWholeSettledBacklogCandidatesAtOnce() {
        let pulls = (1...6).map { pull(record($0, changedHoursAgo: Double($0) * 5)) }
        #expect(Autopilot.candidates(input(pulls, config: config(enabled: false))).isEmpty)
        #expect(Autopilot.candidates(input(pulls, config: config(enabled: true))).count == 6)
    }

    @Test func theNextSettleTimeIsTheEarliestAmongThoseThatWouldOtherwiseBeCandidates() {
        let pulls = [
            pull(record(1, changedHoursAgo: 1)), pull(record(2, changedHoursAgo: 3)), pull(record(3, mine: true, changedHoursAgo: 3.9)),
            pull(record(4, changedHoursAgo: 0.5), pending: true),
        ]
        #expect(Autopilot.nextSettle(input(pulls)) == now.addingTimeInterval(1 * hour))
        #expect(Autopilot.nextSettle(input([pull()])) == nil)
    }
}

@Suite struct AutopilotDailyLimitTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    @Test func countsOnlyTodaysAutopilotRowsSoARestartDoesNotResetIt() {
        let runs = [
            run(.finished, id: "a", startedHoursAgo: 1), run(.failed, id: "b", startedHoursAgo: 2),
            run(.finished, trigger: .manual, id: "c", startedHoursAgo: 1), run(.finished, trigger: .sweep, id: "d", startedHoursAgo: 1),
            run(.finished, id: "old", startedHoursAgo: 40),
        ]
        #expect(Autopilot.startedToday(runs, now: now, calendar: calendar) == 2)
    }

    @Test func skipsInterruptedRows() {
        let runs = [run(.interrupted, id: "a"), run(.finished, id: "b")]
        #expect(Autopilot.startedToday(runs, now: now, calendar: calendar) == 1)
    }

    @Test func startsOnlyWhatTheLimitAllowsOldestFirst() {
        let pulls = (1...5).map { pull(record($0, eligibleHoursAgo: Double(100 - $0))) }
        let candidates = Autopilot.candidates(input(pulls))
        let split = Autopilot.startable(candidates, limit: 3, startedToday: 1)
        #expect(split.start.map(\.prKey) == candidates.prefix(2).map(\.prKey))
        #expect(split.deferred.count == 3)
        #expect(Autopilot.startable(candidates, limit: nil, startedToday: 99).start.count == 5)
        #expect(Autopilot.startable(candidates, limit: 2, startedToday: 5).start.isEmpty)
    }
}

@Suite struct AutopilotConfigTests {
    private func decode(_ yaml: String) throws -> Config {
        try ConfigCodec.decode(yaml)
    }

    @Test func anExistingConfigStillLoadsWithAutopilotOff() throws {
        let config = try decode("pollIntervalMinutes: 15\nrepositories:\n  - name: org/repo\n")
        #expect(config.autopilot == AutopilotConfig())
        #expect(config.autopilot.settleHours == 4)
        #expect(config.autopilot.dailyLimit == nil && config.autopilot.gate == false && config.autopilot.confidenceFloor == nil)
        #expect(config.repositories[0].autopilot.enabled == false)
    }

    @Test func theLayersPutTheRepositoryBeforeTheGlobalOne() throws {
        let config = try decode("""
        autopilot: { settleHours: 6, dailyLimit: 5, gate: true, confidenceFloor: 0.5 }
        repositories:
          - name: org/repo
            autopilot: { enabled: true, settleHours: 2, harness: quick, agent: claude }
          - name: org/plain
        """)
        let first = config.autopilot(for: config.repositories[0])
        #expect(first.enabled && first.settleHours == 2 && first.gate && first.confidenceFloor == 0.5 && first.dailyLimit == 5)
        #expect(first.harness == "quick" && first.agent == .claude && first.settleInterval == 7200)
        // A repository with none of its own uses the global ones, and has autopilot off.
        let second = config.autopilot(for: config.repositories[1])
        #expect(!second.enabled && second.settleHours == 6 && second.gate && second.harness == nil)
        let off = try decode("autopilot: { gate: true }\nrepositories:\n  - name: org/repo\n    autopilot: { enabled: true, gate: false }\n")
        #expect(off.autopilot(for: off.repositories[0]).gate == false)
    }

    @Test func anUnknownKeyIsAnError() {
        #expect(throws: (any Error).self) { try decode("autopilot: { settleHour: 4 }") }
        #expect(throws: (any Error).self) { try decode("repositories:\n  - name: org/repo\n    autopilot: { enable: true }\n") }
    }

    @Test func validationCatchesNonsense() {
        // The codec validates while it decodes, so a nonsense value is an error naming what is wrong.
        func problems(_ yaml: String) -> [String] {
            do {
                _ = try decode(yaml)
                return []
            } catch let error as ConfigError {
                return error.problems
            } catch {
                return ["\(error)"]
            }
        }
        #expect(problems("autopilot: { settleHours: -1 }").count == 1)
        #expect(problems("autopilot: { dailyLimit: 0 }").count == 1)
        #expect(problems("autopilot: { confidenceFloor: 1.5 }").count == 1)
        #expect(problems("repositories:\n  - name: org/repo\n    autopilot: { enabled: true, harness: \"a b\" }\n").count == 1)
        #expect(problems("repositories:\n  - name: org/repo\n    harnesses: [one]\n    autopilot: { enabled: true, harness: two }\n").count == 1)
        #expect(problems("autopilot: { settleHours: 0.1, dailyLimit: 3, confidenceFloor: 0.5 }\nrepositories:\n  - name: org/repo\n    autopilot: { enabled: true, settleHours: 0 }\n").isEmpty)
    }
}
