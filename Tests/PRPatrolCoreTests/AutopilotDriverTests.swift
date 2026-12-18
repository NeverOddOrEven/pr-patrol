import Foundation
import Testing
@testable import PRPatrolCore

private let repoName = "org/repo"
private let hour: TimeInterval = 3600

/// Records what it is asked to start, and keeps the run in the state as the coordinator would.
private actor FakeStarter: RunStarting {
    let state: StateStore
    let clock: TestClock
    private(set) var requests: [RunRequest] = []
    var busy: Set<String> = []
    var failing: Set<String> = []
    var delay: Duration?
    private var counter = 0

    init(state: StateStore, clock: TestClock) {
        self.state = state
        self.clock = clock
    }

    func set(busy: Set<String>) { self.busy = busy }
    func set(failing: Set<String>) { self.failing = failing }
    func set(delay: Duration?) { self.delay = delay }

    func busyPRs() -> Set<String> { busy }

    func start(_ request: RunRequest) async throws -> RunStart {
        if let delay { try await Task.sleep(for: delay) }
        if failing.contains(request.prKey) { throw RunError("No.") }
        counter += 1
        let id = "run-\(counter)"
        requests.append(request)
        var run = RunRecord(
            id: id, prKey: request.prKey, harnessId: request.harnessID ?? "deep-review", agent: .claude, mode: .headless,
            status: .queued, startedAt: clock.now, headSha: "h1"
        )
        run.trigger = request.trigger
        try await state.save(run)
        busy.insert(request.prKey)
        return .background(runID: id)
    }
}

private final class PendingReviews: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = false
    private var count = 0

    var asked: Int { lock.withLock { count } }

    func set(pending: Bool) { lock.withLock { self.pending = pending } }

    func ask(_ prKey: String) -> Bool {
        lock.withLock {
            count += 1
            return pending
        }
    }
}

private struct Rig {
    let clock = TestClock()
    let home: TemporaryDirectory
    let state: StateStore
    let config: ConfigStore
    let starter: FakeStarter

    init(enabled: Bool = true, limit: Int? = nil, extra: @Sendable (inout Config) -> Void = { _ in }) async throws {
        home = try TemporaryDirectory()
        state = try StateStore()
        config = ConfigStore(paths: AppPaths(root: home.path("PRPatrol")))
        try await config.start()
        try await config.update {
            var repository = RepositoryConfig(name: repoName)
            repository.autopilot = RepositoryAutopilot(enabled: enabled)
            $0.repositories = [repository]
            $0.autopilot.dailyLimit = limit
            extra(&$0)
        }
        starter = FakeStarter(state: state, clock: clock)
    }

    func driver(pending: Set<String> = []) -> AutopilotDriver {
        AutopilotDriver(
            state: state, config: config, starter: starter, hasPendingReview: { pending.contains($0) },
            calendar: Self.calendar, now: { [clock] in clock.now }
        )
    }

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    func key(_ number: Int) -> String { PRRef(repo: RepoRef(host: "github.com", owner: "org", name: "repo"), number: number).key }

    /// A settled pull request, other people's, eligible `eligibleHoursAgo` ago.
    @discardableResult
    func add(_ number: Int, eligibleHoursAgo: Double = 30, changedHoursAgo: Double = 6, reviewed: String? = nil, fingerprint: String = "f1") async throws -> PRRecord {
        let ref = PRRef(repo: RepoRef(host: "github.com", owner: "org", name: "repo"), number: number)
        var record = PRRecord(
            ref: ref, summary: PullRequestSummary(number: number, title: "PR \(number)", author: "them", headOid: "h\(number)"),
            eligibility: Eligibility(isMine: false, exclusion: nil)
        )
        record.diffFingerprint = fingerprint
        record.contentChangedAt = clock.now.addingTimeInterval(-changedHoursAgo * hour)
        record.eligibleSince = clock.now.addingTimeInterval(-eligibleHoursAgo * hour)
        record.lastReviewedFingerprint = reviewed
        try await state.save(record)
        return record
    }
}

@Suite struct AutopilotDriverTests {
    @Test func startsEachCandidateOldestFirstAsAnUnattendedHeadlessAutomaticReview() async throws {
        let rig = try await Rig()
        try await rig.add(1, eligibleHoursAgo: 10)
        try await rig.add(2, eligibleHoursAgo: 50)
        let report = await rig.driver().afterPoll()
        #expect(report.started.map(\.prKey) == [rig.key(2), rig.key(1)])
        let requests = await rig.starter.requests
        let first = try #require(requests.first)
        #expect(!first.attended)
        #expect(first.trigger == .autopilot)
        #expect(first.overrides.mode == .headless)
        // Its findings post as soon as they validate, whatever the repository's own post mode is.
        #expect(first.overrides.postMode == .comment)
        #expect(first.harnessID == nil)
    }

    @Test func aRepositoryWithAutopilotOffStartsNothing() async throws {
        let rig = try await Rig(enabled: false)
        try await rig.add(1)
        let report = await rig.driver().afterPoll()
        #expect(report.started.isEmpty)
        #expect(await rig.starter.requests.isEmpty)
    }

    @Test func theRepositorysAutopilotHarnessAndAgentAreUsed() async throws {
        let rig = try await Rig()
        try await rig.config.update {
            $0.repositories[0].autopilot.harness = "quick-pass"
            $0.repositories[0].autopilot.agent = .copilot
        }
        try await rig.add(1)
        await rig.driver().afterPoll()
        let request = try #require(await rig.starter.requests.first)
        #expect(request.harnessID == "quick-pass")
        #expect(request.overrides.agent == .copilot)
    }

    @Test func aReviewedPullRequestWhoseContentChangedGetsTheReCheckHarness() async throws {
        let rig = try await Rig()
        try await rig.add(1, reviewed: "old", fingerprint: "new")
        // With no open PR Patrol thread there is nothing to re-check.
        #expect(await rig.driver().afterPoll().started.isEmpty)
        try await rig.state.save(ThreadRecord(threadId: "t", prKey: rig.key(1), origin: .prpatrol, isResolved: false))
        let report = await rig.driver().afterPoll()
        #expect(report.started.map(\.kind) == [.recheck])
        #expect(await rig.starter.requests.first?.harnessID == HarnessTemplate.recheckID)
    }

    @Test func aPullRequestWithASessionIsLeftAlone() async throws {
        let rig = try await Rig()
        try await rig.add(1)
        await rig.starter.set(busy: [rig.key(1)])
        #expect(await rig.driver().afterPoll().started.isEmpty)
    }

    @Test func aStartThatFailsIsReportedAndOthersGoOn() async throws {
        let rig = try await Rig()
        try await rig.add(1, eligibleHoursAgo: 50)
        try await rig.add(2, eligibleHoursAgo: 10)
        await rig.starter.set(failing: [rig.key(1)])
        let report = await rig.driver().afterPoll()
        #expect(report.started.map(\.prKey) == [rig.key(2)])
        #expect(report.failures[rig.key(1)] == "No.")
    }

    @Test func theUsersPendingReviewHoldsItBackWithoutSpendingTheLimit() async throws {
        let rig = try await Rig(limit: 1)
        try await rig.add(1, eligibleHoursAgo: 50)
        try await rig.add(2, eligibleHoursAgo: 10)
        let report = await rig.driver(pending: [rig.key(1)]).afterPoll()
        #expect(report.heldByPendingReview == [rig.key(1)])
        #expect(report.started.map(\.prKey) == [rig.key(2)])
    }

    @Test func aRunAlreadyMadeAtThisContentIsNotRepeatedAtTheNextPoll() async throws {
        let rig = try await Rig()
        try await rig.add(1)
        let driver = rig.driver()
        #expect(await driver.afterPoll().started.count == 1)
        await rig.starter.set(busy: [])
        try await rig.state.modifyRun("run-1") { $0.status = .cancelled; $0.endedAt = rig.clock.now }
        #expect(await driver.afterPoll().started.isEmpty)
    }

    @Test func aCallWhileAnotherIsStartingRunsIsFoldedIntoIt() async throws {
        let rig = try await Rig()
        try await rig.add(1)
        try await rig.add(2)
        await rig.starter.set(delay: .milliseconds(150))
        let driver = rig.driver()
        async let first = driver.afterPoll()
        try await Task.sleep(for: .milliseconds(30))
        let second = await driver.afterPoll()
        #expect(second.started.isEmpty)
        #expect(await first.started.count == 2)
        #expect(await rig.starter.requests.count == 2)
    }
}

@Suite struct AutopilotLimitAcrossRestartTests {
    @Test func theDailyLimitHoldsAndTheRestIsLeftForTheNextPoll() async throws {
        let rig = try await Rig(limit: 2)
        for number in 1...4 { try await rig.add(number, eligibleHoursAgo: Double(100 - number)) }
        let report = await rig.driver().afterPoll()
        #expect(report.started.map(\.prKey) == [rig.key(1), rig.key(2)])
        #expect(report.heldByLimit.map(\.prKey) == [rig.key(3), rig.key(4)])
    }

    @Test func aRestartDoesNotResetItAndPutsBackNoMoreThanItAllows() async throws {
        let rig = try await Rig(limit: 2)
        for number in 1...4 { try await rig.add(number, eligibleHoursAgo: Double(100 - number)) }
        await rig.driver().afterPoll()
        // What a quit does to runs that were waiting for a place, then a fresh driver, which counts from the database.
        try await rig.state.failInterruptedRuns(at: rig.clock.now)
        await rig.starter.set(busy: [])
        let report = await rig.driver().afterPoll()
        // Today's two reviews were cut short before they began, so they don't count; putting them back does.
        #expect(report.putBack.map(\.prKey) == [rig.key(1), rig.key(2)])
        #expect(report.started.isEmpty)
        #expect(report.heldByLimit.map(\.prKey) == [rig.key(3), rig.key(4)])
        // Another restart: those two are running now, so the limit is reached and nothing more starts.
        await rig.starter.set(busy: [])
        let again = await rig.driver().afterPoll()
        #expect(again.started.isEmpty && again.putBack.isEmpty)
    }

    @Test func aRunACrashCutShortIsNotCountedAgainstIt() async throws {
        let rig = try await Rig(limit: 1)
        try await rig.add(1)
        var cut = RunRecord(
            id: "cut", prKey: rig.key(9), harnessId: "h", agent: .claude, mode: .headless, status: .interrupted,
            startedAt: rig.clock.now.addingTimeInterval(-hour), headSha: "x"
        )
        cut.trigger = .autopilot
        try await rig.state.save(cut)
        #expect(await rig.driver().afterPoll().started.count == 1)
    }

    @Test func aRunOfAnotherDayIsNotCounted() async throws {
        let rig = try await Rig(limit: 1)
        try await rig.add(1)
        var old = RunRecord(
            id: "old", prKey: rig.key(9), harnessId: "h", agent: .claude, mode: .headless, status: .finished,
            startedAt: rig.clock.now.addingTimeInterval(-30 * hour), headSha: "x"
        )
        old.trigger = .autopilot
        try await rig.state.save(old)
        #expect(await rig.driver().afterPoll().started.count == 1)
    }

    @Test func theNextSettleTimeIsTheSameAfterARestart() async throws {
        let home = try TemporaryDirectory()
        let path = home.path("state.sqlite")
        var config = Config()
        var repository = RepositoryConfig(name: repoName)
        repository.autopilot = RepositoryAutopilot(enabled: true)
        config.repositories = [repository]
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try StateStore(path: path)
        var record = PRRecord(
            ref: PRRef(repo: RepoRef(host: "github.com", owner: "org", name: "repo"), number: 1),
            summary: PullRequestSummary(number: 1, title: "t", author: "them", headOid: "h"), eligibility: Eligibility(isMine: false, exclusion: nil)
        )
        record.diffFingerprint = "f"
        record.contentChangedAt = now.addingTimeInterval(-1 * hour)
        try await first.save(record)
        func next(_ store: StateStore) async throws -> Date? {
            Autopilot.nextSettle(.init(config: config, now: now, pullRequests: try await store.autopilotPullRequests(repoKeys: ["github.com/org/repo"])))
        }
        let before = try await next(first)
        #expect(before == now.addingTimeInterval(3 * hour))
        let after = try await next(try StateStore(path: path))
        #expect(after == before)
    }
}

@Suite struct AnAutomaticReCheckTests {
    private func run(_ id: String, trigger: RunTrigger, harness: String) -> RunRecord {
        var run = RunRecord(
            id: id, prKey: "github.com/org/repo#1", harnessId: harness, agent: .claude, mode: .headless, status: .findingsReady,
            startedAt: Date(), headSha: "h2"
        )
        run.trigger = trigger
        run.fingerprint = "new"
        return run
    }

    private func store(reviewed: String?) async throws -> StateStore {
        let state = try StateStore()
        var record = PRRecord(
            ref: PRRef(repo: RepoRef(host: "github.com", owner: "org", name: "repo"), number: 1),
            summary: PullRequestSummary(number: 1, title: "t", author: "them", headOid: "h2"), eligibility: Eligibility(isMine: false, exclusion: nil)
        )
        record.lastReviewedFingerprint = reviewed
        record.lastReviewedSha = reviewed.map { _ in "h1" }
        try await state.save(record)
        return state
    }

    @Test func doesNotMarkTheNewContentReviewed() async throws {
        let state = try await store(reviewed: "old")
        try await state.save(run("auto", trigger: .autopilot, harness: HarnessTemplate.recheckID))
        _ = try await state.markReviewed(runID: "auto", closedAs: .posted, status: .posted)
        let pr = try #require(try await state.pr("github.com/org/repo#1"))
        #expect(pr.lastReviewedFingerprint == "old" && pr.lastReviewedSha == "h1")
        #expect(try await state.run("auto")?.closedAs == .posted)
    }

    @Test func aManualReCheckBehavesAsItDid() async throws {
        let state = try await store(reviewed: "old")
        try await state.save(run("manual", trigger: .manual, harness: HarnessTemplate.recheckID))
        _ = try await state.markReviewed(runID: "manual", closedAs: .posted, status: .posted)
        #expect(try await state.pr("github.com/org/repo#1")?.lastReviewedFingerprint == "new")
    }

    @Test func anAutomaticFullReviewDoesMarkIt() async throws {
        let state = try await store(reviewed: nil)
        try await state.save(run("full", trigger: .autopilot, harness: "deep-review"))
        _ = try await state.markReviewed(runID: "full", closedAs: .posted, status: .posted)
        #expect(try await state.pr("github.com/org/repo#1")?.lastReviewedFingerprint == "new")
    }
}

@Suite struct SweepTests {
    @Test func countsTheUnreviewedInEveryWatchedRepositoryWhetherOrNotAutopilotIsOnAndIgnoringTheSettleTime() async throws {
        let rig = try await Rig(enabled: false)
        try await rig.add(1, changedHoursAgo: 0.1)
        try await rig.add(2, eligibleHoursAgo: 90, changedHoursAgo: 20)
        let found = await rig.driver().sweepCandidates()
        #expect(found.map(\.prKey) == [rig.key(2), rig.key(1)])
        // Autopilot's own pass starts nothing there.
        #expect(await rig.driver().afterPoll().started.isEmpty)
    }

    @Test func aSweepMakesFirstReviewsOnlyAndNoReChecks() async throws {
        let rig = try await Rig()
        try await rig.add(1)
        try await rig.add(2, reviewed: "old", fingerprint: "new")
        let found = await rig.driver().sweepCandidates()
        #expect(found.map(\.prKey) == [rig.key(1)])
    }

    @Test func aSweepIgnoresTheDailyLimitAndStartsHeadlessRunsTriggeredBySweep() async throws {
        let rig = try await Rig(limit: 1)
        for number in 1...3 { try await rig.add(number, eligibleHoursAgo: Double(30 + number)) }
        let report = await rig.driver().sweep()
        #expect(report.started.count == 3)
        #expect(report.started.allSatisfy { $0.trigger == .sweep })
        let requests = await rig.starter.requests
        #expect(requests.allSatisfy { $0.trigger == .sweep && !$0.attended && $0.overrides.mode == .headless && $0.overrides.postMode == .comment })
        #expect(requests.allSatisfy { $0.harnessID == nil })
    }

    @Test func aSweepOfSomeStartsOnlyThoseThatAreStillCandidates() async throws {
        let rig = try await Rig()
        try await rig.add(1)
        try await rig.add(2)
        await rig.starter.set(busy: [rig.key(2)])
        let report = await rig.driver().sweep([rig.key(1), rig.key(2), rig.key(9)])
        #expect(report.started.map(\.prKey) == [rig.key(1)])
    }

    @Test func aSweepUsesTheRepositorysAutopilotHarnessAndAgentOrTheGlobalOnes() async throws {
        let rig = try await Rig { config in
            config.repositories[0].autopilot.harness = "quick-pass"
            config.repositories[0].autopilot.agent = .copilot
        }
        try await rig.add(1)
        _ = await rig.driver().sweep()
        let request = try #require(await rig.starter.requests.first)
        #expect(request.harnessID == "quick-pass" && request.overrides.agent == .copilot)
    }

    @Test func aPullRequestWithTheUsersPendingReviewIsLeftForLater() async throws {
        let rig = try await Rig()
        try await rig.add(1)
        let report = await rig.driver(pending: [rig.key(1)]).sweep()
        #expect(report.started.isEmpty && report.heldByPendingReview == [rig.key(1)])
    }

    @Test func theSheetGroupsByRepositoryAndSaysWhereEachOnesFindingsGo() {
        var config = Config()
        var gated = RepositoryConfig(name: "org/gated")
        gated.autopilot.gate = true
        config.repositories = [RepositoryConfig(name: "org/plain"), gated, RepositoryConfig(name: "org/quiet")]
        func candidate(_ repo: String, _ number: Int) -> Autopilot.Candidate {
            Autopilot.Candidate(prKey: "github.com/\(repo)#\(number)", repoKey: "github.com/\(repo)", kind: .review, fingerprint: "f", eligibleSince: nil)
        }
        let plan = SweepPlan.of([candidate("org/gated", 3), candidate("org/plain", 1), candidate("org/plain", 2)], config: config)
        #expect(plan.count == 3)
        #expect(plan.groups.map(\.repoName) == ["org/plain", "org/gated"])
        #expect(plan.groups.map(\.findings) == [.posted, .readyToPost])
        #expect(plan.groups[0].prKeys == ["github.com/org/plain#1", "github.com/org/plain#2"])
        #expect(plan.summary(of: plan.groups[1]) == "Findings wait in Ready to Post.")
        config.autopilot.gate = true
        #expect(SweepPlan.of([candidate("org/plain", 1)], config: config).groups[0].findings == .readyToPost)
    }
}

@Suite struct AutopilotStandingTests {
    @Test func upNextCountsDownToTheSettleTimeAndDueSaysWhyItHasntStarted() async throws {
        let rig = try await Rig(limit: 1)
        try await rig.add(1, changedHoursAgo: 1)
        try await rig.add(2, eligibleHoursAgo: 40, changedHoursAgo: 6)
        try await rig.add(3, eligibleHoursAgo: 30, changedHoursAgo: 6)
        let standing = await rig.driver(pending: [rig.key(3)]).standing()
        #expect(standing.upNext.map(\.prKey) == [rig.key(1)])
        #expect(standing.upNext[0].settlesAt == rig.clock.now.addingTimeInterval(3 * hour))
        #expect(standing.due.map(\.prKey) == [rig.key(2), rig.key(3)])
        #expect(standing.dueByPendingReview == [rig.key(3)] && standing.dueByLimit.isEmpty)
        #expect(standing.dailyLimit == 1 && standing.startedToday == 0)
    }

    @Test func atTheDailyLimitEveryDueOneSaysSo() async throws {
        let rig = try await Rig(limit: 1)
        try await rig.add(1)
        try await rig.add(2)
        _ = await rig.driver().afterPoll()
        let standing = await rig.driver().standing()
        #expect(standing.startedToday == 1)
        #expect(Set(standing.dueByLimit) == Set(standing.due.map(\.prKey)))
    }

    @Test func aPullRequestWithAPendingReviewIsNamedWhenTheLimitIsNotTheReason() async throws {
        let rig = try await Rig()
        try await rig.add(1)
        let standing = await rig.driver(pending: [rig.key(1)]).standing()
        #expect(standing.dueByPendingReview == [rig.key(1)] && standing.dueByLimit.isEmpty)
    }

    @Test func standingAsksGitHubAboutAPendingReviewAtMostOnceAMinuteAndStartingAlwaysAsks() async throws {
        let rig = try await Rig()
        try await rig.add(1)
        let github = PendingReviews()
        let driver = AutopilotDriver(
            state: rig.state, config: rig.config, starter: rig.starter, hasPendingReview: { github.ask($0) },
            calendar: Rig.calendar, now: { [clock = rig.clock] in clock.now }
        )
        #expect(await driver.standing().dueByPendingReview.isEmpty)
        github.set(pending: true)
        #expect(await driver.standing().dueByPendingReview.isEmpty)
        #expect(github.asked == 1)

        rig.clock.advance(AutopilotDriver.pendingReviewFreshness + 1)
        #expect(await driver.standing().dueByPendingReview == [rig.key(1)])
        #expect(github.asked == 2)

        // A start goes by what GitHub says now, not by what standing kept.
        github.set(pending: false)
        #expect(await driver.afterPoll().started.map(\.prKey) == [rig.key(1)])
        #expect(github.asked == 3)
    }

    @Test func nothingIsListedWhereAutopilotIsOff() async throws {
        let rig = try await Rig(enabled: false)
        try await rig.add(1)
        let standing = await rig.driver().standing()
        #expect(standing.upNext.isEmpty && standing.due.isEmpty)
    }
}

@Suite struct AutopilotBacklogTests {
    @Test func turningItOnWouldReviewTheSettledBacklogAtOnce() async throws {
        let rig = try await Rig(enabled: false)
        try await rig.add(1)
        try await rig.add(2, reviewed: "old", fingerprint: "other")
        try await rig.add(3, changedHoursAgo: 0.5)
        let key = RepoRef(RepositoryConfig(name: repoName)).key
        // One unreviewed that has settled; the re-check has nothing open to re-check; the third is still settling.
        #expect(await rig.driver().backlog(inRepository: key) == 1)
        #expect(await rig.driver().backlog(inRepository: "github.com/org/other") == 0)
    }
}

extension Rig {
    /// A pull request reviewed at its current content, with a thread of PR Patrol's that `rounds` exchanges have gone
    /// back and forth on and whose last comment is a reply from `ana`, written `replyMinutesAgo` ago.
    func addReplied(_ number: Int = 1, replyMinutesAgo: Double = 45, rounds: Int = 0, eligibleHoursAgo: Double = 30) async throws {
        var record = try await add(number, eligibleHoursAgo: eligibleHoursAgo, reviewed: "f1", fingerprint: "f1")
        let thread = "T\(number)"
        var comments = [ThreadComment(
            id: "\(thread)-0", author: "me", body: Marker(runID: "r0", findingID: "f-\(number)", fingerprint: "fp").text,
            createdAt: clock.now.addingTimeInterval(-20 * hour)
        )]
        for round in 0..<rounds {
            let ago = Double(rounds - round) * 600 + replyMinutesAgo
            comments.append(ThreadComment(id: "\(thread)-a\(round)", author: "ana", body: "no", createdAt: clock.now.addingTimeInterval(-ago * 60)))
            comments.append(ThreadComment(id: "\(thread)-m\(round)", author: "me", body: "ok", createdAt: clock.now.addingTimeInterval(-(ago - 5) * 60)))
        }
        comments.append(ThreadComment(id: "\(thread)-last", author: "ana", body: "still no", createdAt: clock.now.addingTimeInterval(-replyMinutesAgo * 60)))
        record.detail = PullRequestDetail(number: number, threads: [ReviewThread(id: thread, comments: comments)])
        try await state.save(record)
        try await state.save(ThreadRecord(threadId: thread, prKey: record.key, origin: .prpatrol, isResolved: false))
        var repo = RepoRecord(key: "github.com/org/repo", host: "github.com", name: repoName)
        repo.viewerLogin = "me"
        try await state.save(repo)
    }

    /// The run that was handed the thread's newest reply, as the coordinator records it when it reads the threads.
    func asked(_ number: Int, comment: String, status: RunStatus, id: String = "asked", startedNothing: Bool? = nil) async throws {
        var run = RunRecord(
            id: id, prKey: key(number), harnessId: HarnessTemplate.recheckID, agent: .claude, mode: .headless, status: status,
            startedAt: clock.now.addingTimeInterval(-60), headSha: "h\(number)"
        )
        run.trigger = .autopilot
        run.fingerprint = "f1"
        run.repliesAsked = ["T\(number)": comment]
        run.startedNothing = startedNothing
        try await state.save(run)
    }
}

@Suite struct FollowUpDriverTests {
    @Test func aSettledReplyStartsAnUnattendedFollowUpWithTheReCheckHarnessAsAnAutopilotRun() async throws {
        let rig = try await Rig()
        try await rig.addReplied()
        let report = await rig.driver().afterPoll()
        #expect(report.started.map(\.kind) == [.followUp])
        #expect(report.started.map(\.trigger) == [.autopilot])
        let request = try #require(await rig.starter.requests.first)
        #expect(request.harnessID == HarnessTemplate.recheckID)
        #expect(!request.attended)
        #expect(request.overrides.mode == .headless)
        #expect(request.trigger == .autopilot)
    }

    @Test func aFreshReplyWaitsAndIsListedUpNextWithItsTime() async throws {
        let rig = try await Rig()
        try await rig.addReplied(replyMinutesAgo: 10)
        let report = await rig.driver().afterPoll()
        #expect(report.started.isEmpty)
        let standing = await rig.driver().standing()
        #expect(standing.upNext.map(\.kind) == [.followUp])
        #expect(standing.upNext.map(\.settlesAt) == [rig.clock.now.addingTimeInterval(20 * 60)])
        // Time passes, and the same read now has it due.
        rig.clock.advance(21 * 60)
        #expect(await rig.driver().afterPoll().started.map(\.kind) == [.followUp])
    }

    @Test func aFollowUpIsOneOfTheDailyLimitsReviews() async throws {
        let rig = try await Rig(limit: 1)
        try await rig.addReplied(1, eligibleHoursAgo: 50)
        try await rig.addReplied(2, eligibleHoursAgo: 40)
        let report = await rig.driver().afterPoll()
        #expect(report.started.map(\.prKey) == [rig.key(1)])
        #expect(report.heldByLimit.map(\.prKey) == [rig.key(2)])
        #expect(report.heldByLimit.map(\.kind) == [.followUp])
    }

    @Test func theRoundLimitIsTheRepositorysOwnBeforeTheGlobalOne() async throws {
        let rig = try await Rig()
        try await rig.addReplied(rounds: 2)
        #expect(await rig.driver().afterPoll().started.isEmpty)
        try await rig.config.update { $0.review.talkToAuthorAfter = 3 }
        #expect(await rig.driver().afterPoll().started.count == 1)

        let other = try await Rig { $0.repositories[0].talkToAuthorAfter = 1; $0.review.talkToAuthorAfter = 5 }
        try await other.addReplied(rounds: 1)
        #expect(await other.driver().afterPoll().started.isEmpty)
    }

    @Test func aReplyAlreadyAskedAboutIsNotStartedAgainButANewOneIs() async throws {
        let rig = try await Rig()
        try await rig.addReplied()
        try await rig.asked(1, comment: "T1-last", status: .findingsReady)
        await rig.starter.set(busy: [])
        #expect(await rig.driver().afterPoll().started.isEmpty)

        // The run finished and its findings were dealt with; the author writes again, and the user's answer came before it.
        var record = try #require(try await rig.state.pr(rig.key(1)))
        var comments = try #require(record.detail?.threads.first?.comments)
        comments.append(ThreadComment(id: "T1-me", author: "me", body: "reply", createdAt: rig.clock.now.addingTimeInterval(-40 * 60)))
        comments.append(ThreadComment(id: "T1-new", author: "ana", body: "again", createdAt: rig.clock.now.addingTimeInterval(-35 * 60)))
        record.detail?.threads[0].comments = comments
        try await rig.state.save(record)
        try await rig.state.save({
            var run = try #require(try await rig.state.run("asked"))
            run.status = .finished
            return run
        }())
        #expect(await rig.driver().afterPoll().started.map(\.kind) == [.followUp])
    }

    @Test func aFollowUpACrashCutShortIsStartedAgainOnceAndThenNotAgain() async throws {
        let rig = try await Rig()
        try await rig.addReplied()
        try await rig.asked(1, comment: "T1-last", status: .interrupted, id: "first", startedNothing: false)
        #expect(await rig.driver().afterPoll().started.map(\.kind) == [.followUp])

        let again = try await Rig()
        try await again.addReplied()
        try await again.asked(1, comment: "T1-last", status: .interrupted, id: "first", startedNothing: false)
        try await again.asked(1, comment: "T1-last", status: .interrupted, id: "second", startedNothing: false)
        #expect(await again.driver().afterPoll().started.isEmpty)
    }

    @Test func whereAReviewIsAlsoDueTheOneRunAnswersTheReplyAndNoSecondOneStarts() async throws {
        let rig = try await Rig()
        try await rig.addReplied()
        var record = try #require(try await rig.state.pr(rig.key(1)))
        record.diffFingerprint = "f2"
        try await rig.state.save(record)
        let report = await rig.driver().afterPoll()
        #expect(report.started.map(\.kind) == [.recheck])
    }

    @Test func aSweepNeverStartsAFollowUp() async throws {
        let rig = try await Rig()
        try await rig.addReplied()
        #expect(await rig.driver().sweepCandidates().isEmpty)
        #expect(await rig.driver().sweep().started.isEmpty)
    }

    @Test func theTimerIsRebuiltAtStartFromTheStoredComments() async throws {
        let rig = try await Rig()
        try await rig.addReplied(replyMinutesAgo: 10)
        let first = await rig.driver().standing().upNext
        let restarted = AutopilotDriver(state: rig.state, config: rig.config, starter: rig.starter, now: { [clock = rig.clock] in clock.now })
        #expect(await restarted.standing().upNext == first)
    }
}

@Suite struct WhyAReviewHasntStartedTests {
    private func why(
        _ standing: AutopilotDriver.Standing = .init(), paused: Bool = false, inUse: Int = 0, places: Int = 2, ahead: Int = 0
    ) -> String {
        standing.whyNotStarted("org/repo#1", pollingPaused: paused, placesInUse: inUse, places: places, ahead: ahead)
    }

    @Test func aFullDayIsSaidWithTheCount() {
        var standing = AutopilotDriver.Standing(dailyLimit: 5)
        standing.startedToday = 5
        standing.dueByLimit = ["org/repo#1"]
        #expect(why(standing, inUse: 2) == "The daily limit is reached: 5 of 5 started today.")
    }

    @Test func aPendingReviewIsSaid() {
        var standing = AutopilotDriver.Standing()
        standing.dueByPendingReview = ["org/repo#1"]
        #expect(why(standing) == "Waiting for your pending review on it.")
    }

    @Test func pausedPollingComesBeforeThePlaces() {
        #expect(why(paused: true, inUse: 2) == "Polling is paused while the Mac is locked, inactive or asleep.")
    }

    @Test func everyPlaceInUseIsSaidAndHowManyAreAhead() {
        #expect(why(inUse: 2, places: 2) == "No free place: all 2 are in use.")
        #expect(why(inUse: 2, places: 2, ahead: 1) == "No free place: 1 review is ahead.")
        #expect(why(inUse: 1, places: 1, ahead: 3) == "No free place: 3 reviews are ahead.")
    }

    // The count is of every run holding a place, the user's own too, which `automaticRuns` never saw.
    @Test func aPlaceTheUsersOwnRunHoldsStillCounts() {
        #expect(why(inUse: 1, places: 1) == "No free place: all 1 are in use.")
        #expect(why(inUse: 0, places: 1) == "Starts after the next poll.")
    }

    @Test func aFreePlaceAndNothingElseMeansTheNextPoll() {
        #expect(why(inUse: 1, places: 2) == "Starts after the next poll.")
    }
}
