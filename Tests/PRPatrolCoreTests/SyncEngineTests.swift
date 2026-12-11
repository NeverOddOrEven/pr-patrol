import Foundation
import Testing
@testable import PRPatrolCore

private actor Fingerprints: ChangeFingerprinting {
    var byHead: [String: String] = [:]
    func set(_ fingerprint: String, for head: String) { byHead[head] = fingerprint }
    func change(for pr: PRRef, host: GitHubHost, baseRef: String, headSha: String) throws -> ChangeFingerprint {
        guard let value = byHead[headSha] else { throw ProcessFailure(message: "fetch failed") }
        return ChangeFingerprint(fingerprint: value)
    }
}

private actor BranchChecks: BranchChecking {
    var asked: [String] = []
    func branchStatus(for pr: PRRef, host: GitHubHost, baseRef: String, baseSha: String, headSha: String) -> BranchStatus {
        asked.append("\(headSha) \(baseSha)")
        return BranchStatus(headSha: headSha, baseSha: baseSha, behind: 2)
    }
}

private actor Closures: ClosedPRHandling {
    var closed: [PRRef] = []
    func pullRequestClosed(_ pr: PRRef) { closed.append(pr) }
}

private struct Harness {
    let github = MockGitHub()
    let clock = TestClock()
    let fingerprints = Fingerprints()
    let branches = BranchChecks()
    let closures = Closures()
    let store: StateStore
    let engine: SyncEngine
    var config = Config()

    init() throws {
        store = try StateStore()
        engine = SyncEngine(
            store: store, clients: MockClients(mock: github), fingerprinter: fingerprints, branchChecker: branches,
            closedHandler: closures, now: { [clock] in clock.now }
        )
        config.repositories = [RepositoryConfig(name: "org/repo")]
    }

    @discardableResult
    func poll() async -> RepoPollResult {
        clock.advance(900)
        return await engine.poll(config: config)[0]
    }
}

private func pr(_ number: Int, author: String = "other", head: String = "h1", labels: [String] = ["ready for review"]) -> PullRequestSummary {
    PullRequestSummary(number: number, title: "PR \(number)", author: author, labels: labels, headOid: head)
}

@Suite struct SyncEngineTests {
    @Test func theFirstSyncShowsEligiblePRsQuietly() async throws {
        let harness = try Harness()
        await harness.github.set(pullRequests: [pr(1), pr(2, labels: []), pr(3, author: "me")])
        let first = await harness.poll()
        #expect(first.isFirstSync)
        #expect(first.events.map(\.pr.number) == [1])
        let overviews = try await harness.store.overviews()
        #expect(overviews.filter { !$0.unseen.isEmpty }.map(\.pr.number) == [1])
        #expect(overviews.count == 3)
        // Only eligible PRs have their discussion fetched.
        #expect(await harness.github.detailRequests == [[1, 3]])
    }

    @Test func aPollLimitedToSomeRepositoriesLeavesTheOthersAlone() async throws {
        var harness = try Harness()
        harness.config.repositories.append(RepositoryConfig(name: "org/other"))
        await harness.github.set(pullRequests: [pr(1)])
        let results = await harness.engine.poll(config: harness.config, only: ["github.com/org/other"])
        #expect(results.map(\.repo.fullName) == ["org/other"])
        #expect(try await harness.store.repo("github.com/org/repo") == nil)
        #expect(try await harness.store.repo("github.com/org/other")?.lastPollAt != nil)
    }

    @Test func anEligibleBranchIsCheckedAgainstItsBaseOnceForEachHeadAndBase() async throws {
        let harness = try Harness()
        await harness.github.set(pullRequests: [pr(1), pr(2, labels: [])])
        await harness.poll()
        #expect(try await harness.store.pr("github.com/org/repo#1")?.branchStatus?.behind == 2)
        // Checking could mean a fetch, which a pull request that isn't eligible never otherwise costs.
        #expect(try await harness.store.pr("github.com/org/repo#2")?.branchStatus == nil)
        await harness.poll()
        #expect(await harness.branches.asked.count == 1)

        // The base moving on is enough, though nothing about the pull request changed.
        var moved = pr(1)
        moved.baseOid = "newer"
        await harness.github.set(pullRequests: [moved, pr(2, labels: [])])
        await harness.poll()
        #expect(await harness.branches.asked.last == "h1 newer")
        #expect(try await harness.store.pr("github.com/org/repo#1")?.branchStatus?.baseSha == "newer")
    }

    @Test func addingTheLabelIsNewsOnce() async throws {
        let harness = try Harness()
        await harness.github.set(pullRequests: [pr(2, labels: [])])
        await harness.poll()
        await harness.github.set(pullRequests: [pr(2)])
        let second = await harness.poll()
        #expect(!second.isFirstSync)
        #expect(second.events.map(\.event.type) == [.newEligible])
        #expect(await harness.poll().events.isEmpty)
    }

    @Test func whatIDidMyselfIsNotNews() async throws {
        let harness = try Harness()
        await harness.fingerprints.set("a", for: "h1")
        await harness.fingerprints.set("b", for: "h2")
        await harness.github.set(pullRequests: [pr(1, author: "me"), pr(2)])
        await harness.poll()
        await harness.github.set(pullRequests: [pr(1, author: "me", head: "h2"), pr(2)])
        #expect(await harness.poll().events.isEmpty)
        await harness.github.set(pullRequests: [pr(1, author: "me", head: "h2")])
        await harness.github.set(detail: PullRequestDetail(number: 2, state: .merged, closedBy: "Me"))
        #expect(await harness.poll().events.isEmpty)
        #expect(await harness.closures.closed.map(\.number) == [2])
    }

    @Test func aPollLeavesTheReviewMarksToRuns() async throws {
        let store = try StateStore()
        let ref = PRRef(repo: RepoRef(host: "github.com", owner: "org", name: "repo"), number: 1)
        let stale = PRRecord(ref: ref, summary: pr(1), eligibility: Eligibility(isMine: false, exclusion: nil))
        try await store.save(stale)
        try await store.modifyPR(ref.key) {
            $0.lastReviewedSha = "h1"
            $0.lastReviewedFingerprint = "f"
        }
        try await store.commit(pr: stale, threads: [], seen: [], events: [], at: Date())
        let saved = try #require(try await store.pr(ref.key))
        #expect(saved.lastReviewedSha == "h1")
        #expect(saved.lastReviewedFingerprint == "f")
    }

    @Test func rebasesAreSilentAndRealChangesAreNot() async throws {
        let harness = try Harness()
        await harness.fingerprints.set("same", for: "h1")
        await harness.fingerprints.set("same", for: "rebased")
        await harness.fingerprints.set("different", for: "pushed")
        await harness.github.set(pullRequests: [pr(1)])
        await harness.poll()

        await harness.github.set(pullRequests: [pr(1, head: "rebased")])
        #expect(await harness.poll().events.isEmpty)
        #expect(try await harness.store.pr("github.com/org/repo#1")?.headSha == "rebased")

        await harness.github.set(pullRequests: [pr(1, head: "pushed")])
        #expect(await harness.poll().events.map(\.event.type) == [.updated])
        #expect(await harness.poll().events.isEmpty)
    }

    @Test func updatesAreMeasuredAgainstTheLastReview() async throws {
        let harness = try Harness()
        await harness.fingerprints.set("reviewed", for: "h1")
        await harness.fingerprints.set("changed", for: "h2")
        await harness.fingerprints.set("reviewed", for: "h3")
        await harness.github.set(pullRequests: [pr(1)])
        await harness.poll()
        try await harness.store.modifyPR("github.com/org/repo#1") { $0.lastReviewedFingerprint = "reviewed" }

        await harness.github.set(pullRequests: [pr(1, head: "h2")])
        #expect(await harness.poll().events.map(\.event.type) == [.updated])
        // Reverting to what was reviewed leaves nothing new to look at.
        await harness.github.set(pullRequests: [pr(1, head: "h3")])
        #expect(await harness.poll().events.isEmpty)
    }

    @Test func aFailedFingerprintIsRetried() async throws {
        let harness = try Harness()
        await harness.fingerprints.set("a", for: "h1")
        await harness.github.set(pullRequests: [pr(1)])
        await harness.poll()
        await harness.github.set(pullRequests: [pr(1, head: "h2")])
        #expect(await harness.poll().events.isEmpty)
        await harness.fingerprints.set("b", for: "h2")
        #expect(await harness.poll().events.map(\.event.type) == [.updated])
    }

    @Test func mergedPRsRaiseAnEventAndAreHandedToCleanup() async throws {
        let harness = try Harness()
        await harness.github.set(pullRequests: [pr(1)])
        await harness.poll()
        let held = try await harness.store.insert(HeldPostRecord(
            prKey: "github.com/org/repo#1", kind: .splitProposal, runId: nil, reason: .askFirst, headSha: "h", createdAt: Date()
        ))
        await harness.github.set(pullRequests: [])
        await harness.github.set(detail: PullRequestDetail(number: 1, state: .merged))
        #expect(await harness.poll().events.map(\.event.type) == [.merged])
        #expect(await harness.closures.closed.map(\.number) == [1])
        let stored = try await harness.store.pr("github.com/org/repo#1")
        #expect(stored?.state == .merged)
        #expect(stored?.closedAt != nil)
        // Nothing waits to go to a pull request that is no longer open.
        #expect(try await harness.store.heldPost(id: held.id ?? 0)?.status == .closed)
        #expect(await harness.poll().events.isEmpty)
    }

    @Test func trackedThreadsKeepRaisingEventsAfterTheLabelGoes() async throws {
        let harness = try Harness()
        let mine = ThreadComment(id: "1", author: "me", body: "note")
        await harness.github.set(pullRequests: [pr(1)])
        await harness.github.set(detail: PullRequestDetail(number: 1, threads: [ReviewThread(id: "t", comments: [mine])]))
        await harness.poll()

        let reply = ThreadComment(id: "2", author: "other", body: "done", createdAt: harness.clock.now + 10)
        await harness.github.set(pullRequests: [pr(1, labels: [])])
        await harness.github.set(detail: PullRequestDetail(number: 1, threads: [ReviewThread(id: "t", comments: [mine, reply])]))
        #expect(await harness.poll().events.map(\.event.type) == [.threadReply])
    }

    @Test func errorsAreRecordedPerRepository() async throws {
        let harness = try Harness()
        await harness.github.set(listError: .ssoRequired(url: "https://example.invalid/sso"))
        let result = await harness.poll()
        #expect(result.error?.contains("single sign-on") == true)
        let repo = try await harness.store.repo("github.com/org/repo")
        #expect(repo?.lastError == result.error)
        #expect(repo?.lastPollAt == nil)
    }

    @Test func markingSeenClearsTheBadge() async throws {
        let harness = try Harness()
        await harness.github.set(pullRequests: [pr(1), pr(2)])
        await harness.poll()
        try await harness.store.markSeen(prKey: "github.com/org/repo#1", at: harness.clock.now)
        #expect(try await harness.store.overviews().count { !$0.unseen.isEmpty } == 1)
        try await harness.store.markAllSeen(at: harness.clock.now)
        #expect(try await harness.store.overviews().count { !$0.unseen.isEmpty } == 0)
    }
}

@Suite struct PollScheduleTests {
    private let now = Date(timeIntervalSince1970: 100_000)

    private func next(last: TimeInterval?, failures: Int = 0, limit: RateLimit? = nil) -> TimeInterval {
        PollSchedule.next(
            lastPoll: last.map { now.addingTimeInterval(-$0) }, interval: 900, failures: failures,
            rateLimit: limit, now: now, jitter: 0
        ).timeIntervalSince(now)
    }

    @Test func catchUpRule() {
        #expect(next(last: nil) == 0)
        #expect(next(last: 1000) <= 0)
        #expect(next(last: 300) == 600)
    }

    @Test func backsOffOnErrorsUpToALimit() {
        #expect(next(last: 0, failures: 1) == 900)
        #expect(next(last: 0, failures: 2) == 1800)
        #expect(next(last: 0, failures: 20) == 3600)
    }

    @Test func aFailedReadBackIsTriedAgainSoonAndThenLessOften() {
        #expect(PollSchedule.retryDelay(attempt: 1) == 5)
        #expect(PollSchedule.retryDelay(attempt: 2) == 15)
        #expect(PollSchedule.retryDelay(attempt: 3) == 45)
        #expect(PollSchedule.retryDelay(attempt: 40) == 300)
    }

    @Test func waitsOutALowRateLimit() {
        let reset = now.addingTimeInterval(3000)
        #expect(next(last: 0, limit: RateLimit(remaining: 10, resetAt: reset, cost: 1)) == 3000)
        #expect(next(last: 0, limit: RateLimit(remaining: 4000, resetAt: reset, cost: 1)) == 900)
    }
}

private actor Count {
    var value = 0
    func add() { value += 1 }
}

@Suite struct PollSchedulerTests {
    @Test func neverPollsWhileInhibited() async throws {
        let polls = Count()
        let scheduler = PollScheduler(interval: { 3600 }, poll: { _ in await polls.add(); return PollOutcome(failed: false) })
        await scheduler.set(.screenLocked, active: true)
        await scheduler.start()
        await scheduler.pollNow()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await polls.value == 0)
        #expect(await scheduler.current.nextPoll == nil)

        await scheduler.set(.asleep, active: true)
        await scheduler.set(.screenLocked, active: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await polls.value == 0)

        await scheduler.set(.asleep, active: false)
        // Not a fixed wait: with every suite running at once the poll can take longer than any short one to start.
        try await until { let status = await scheduler.current; return status.lastPoll != nil && !status.isPolling }
        #expect(await polls.value == 1)

        // Unlocking again within the interval waits for the scheduled time.
        await scheduler.set(.screenLocked, active: true)
        await scheduler.set(.screenLocked, active: false)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await polls.value == 1)
        #expect(await scheduler.current.nextPoll != nil)
        await scheduler.stop()
    }

    @Test func aScopedPollLeavesTheScheduleOfFullPollsAlone() async throws {
        let scopes = Scopes()
        let scheduler = PollScheduler(interval: { 3600 }, poll: { scope in await scopes.add(scope); return PollOutcome(failed: false) })
        await scheduler.start()
        try await until { let status = await scheduler.current; return status.lastPoll != nil && !status.isPolling }
        let full = await scheduler.current.lastPoll
        let next = await scheduler.current.nextPoll

        await scheduler.pollNow(repositories: ["a"])
        try await until { let polling = await scheduler.current.isPolling; return await scopes.value.count == 2 && !polling }
        #expect(await scopes.value == [.all, .repositories(["a"])])
        #expect(await scheduler.current.lastPoll == full)
        #expect(await scheduler.current.nextPoll == next)
        #expect(await scheduler.current.scope == nil)
        await scheduler.stop()
    }

    @Test func aScopedPollAskedForWhilePollingRunsAgainAfterward() async throws {
        let scopes = Scopes()
        let gate = Gate()
        let scheduler = PollScheduler(interval: { 3600 }, poll: { scope in
            await scopes.add(scope)
            if scope == .all { await gate.wait() }
            return PollOutcome(failed: false)
        })
        await scheduler.start()
        try await until { await scopes.value == [.all] }
        await scheduler.pollNow(repositories: ["a"])
        await scheduler.pollNow(repositories: ["b"])
        await gate.open()
        try await until { let polling = await scheduler.current.isPolling; return await scopes.value.count == 2 && !polling }
        #expect(await scopes.value == [.all, .repositories(["a", "b"])])
        await scheduler.stop()
    }

    @Test func aScopedPollAskedForWhileInhibitedWaitsForPollingToResume() async throws {
        let scopes = Scopes()
        let scheduler = PollScheduler(interval: { 3600 }, poll: { scope in await scopes.add(scope); return PollOutcome(failed: false) })
        await scheduler.start()
        try await until { let polling = await scheduler.current.isPolling; return await scopes.value == [.all] && !polling }
        await scheduler.set(.screenLocked, active: true)
        await scheduler.pollNow(repositories: ["a"])
        try await Task.sleep(for: .milliseconds(100))
        #expect(await scopes.value == [.all])

        await scheduler.set(.screenLocked, active: false)
        try await until { let polling = await scheduler.current.isPolling; return await scopes.value.count == 2 && !polling }
        #expect(await scopes.value == [.all, .repositories(["a"])])
        #expect(await scheduler.current.nextPoll != nil)
        await scheduler.stop()
    }
}

extension PollSchedulerTests {
    @Test func aRepositoryThatCouldNotBeReadBackIsPolledAgainUntilItIs() async throws {
        let scopes = Scopes()
        let delays = Delays()
        let scheduler = PollScheduler(
            interval: { 3600 },
            poll: { scope in
                await scopes.add(scope)
                // The first two reads of "a" fail.
                let polled = await scopes.value.count
                let failed = scope != .all && polled <= 3
                return PollOutcome(failed: failed, retry: failed ? ["a"] : [])
            },
            retryDelay: { attempt in delays.add(attempt); return 0.02 }
        )
        await scheduler.start()
        try await until { let polling = await scheduler.current.isPolling; return await scopes.value == [.all] && !polling }
        let next = await scheduler.current.nextPoll

        await scheduler.pollNow(repositories: ["a", "b"])
        try await until { let polling = await scheduler.current.isPolling; return await scopes.value.count == 4 && !polling }
        // Only the repository that failed is read again, and once it is read nothing more is asked for.
        try await Task.sleep(for: .milliseconds(100))
        #expect(await scopes.value == [.all, .repositories(["a", "b"]), .repositories(["a"]), .repositories(["a"])])
        #expect(delays.value == [1, 2])
        #expect(await scheduler.current.nextPoll == next)
        await scheduler.stop()
    }

    @Test func aRetryWaitsForPollingToResume() async throws {
        let scopes = Scopes()
        let scheduler = PollScheduler(
            interval: { 3600 },
            poll: { scope in
                await scopes.add(scope)
                let polled = await scopes.value.count
                let failed = scope != .all && polled == 2
                return PollOutcome(failed: failed, retry: failed ? ["a"] : [])
            },
            retryDelay: { _ in 0.05 }
        )
        await scheduler.start()
        try await until { let polling = await scheduler.current.isPolling; return await scopes.value == [.all] && !polling }
        await scheduler.pollNow(repositories: ["a"])
        try await until { let polling = await scheduler.current.isPolling; return await scopes.value.count == 2 && !polling }
        await scheduler.set(.screenLocked, active: true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(await scopes.value.count == 2)

        await scheduler.set(.screenLocked, active: false)
        try await until { let polling = await scheduler.current.isPolling; return await scopes.value.count == 3 && !polling }
        #expect(await scopes.value.last == .repositories(["a"]))
        await scheduler.stop()
    }
}

private final class Delays: @unchecked Sendable {
    // Guards `attempts`.
    private let lock = NSLock()
    private var attempts: [Int] = []
    func add(_ attempt: Int) { lock.withLock { attempts.append(attempt) } }
    var value: [Int] { lock.withLock { attempts } }
}

/// Waits for a condition, failing after a few seconds rather than hanging.
private func until(_ condition: () async -> Bool) async throws {
    for _ in 0..<500 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Timed out waiting.")
}

private actor Scopes {
    var value: [PollScope] = []
    func add(_ scope: PollScope) { value.append(scope) }
}

/// Holds a poll until opened.
private actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
