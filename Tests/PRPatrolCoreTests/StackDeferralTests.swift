import Foundation
import Testing
@testable import PRPatrolCore

private actor Digests: StackFixChecking {
    var byHead: [String: String] = [:]
    var asked = 0
    func set(_ digest: String, for head: String) { byHead[head] = digest }
    func pathDigest(for pr: PRRef, host: GitHubHost, baseRef: String, baseSha: String, headSha: String, path: String) throws -> String {
        asked += 1
        guard let digest = byHead[headSha] else { throw ProcessFailure(message: "fetch failed") }
        return digest
    }
}

private let lowerKey = "github.com/org/repo#1"
private let holderKey = "github.com/org/repo#2"

private func summary(_ number: Int, head: String) -> PullRequestSummary {
    PullRequestSummary(number: number, title: "PR \(number)", author: "other", labels: ["ready for review"], headOid: head)
}

private func deferral(
    severity: Severity = .medium, thread: String? = "T", head: String? = "h2", digest: String? = "d", createdAt: Date = .distantPast
) -> StackDeferralRecord {
    StackDeferralRecord(
        prKey: lowerKey, repoKey: "github.com/org/repo", fingerprint: "f", path: "a.swift", severity: severity, runId: "r",
        findingId: "F1", threadId: thread, laterKey: holderKey, laterNumber: 2, laterHeadSha: head, laterDigest: digest,
        createdAt: createdAt
    )
}

private struct World {
    let github = MockGitHub()
    let clock = TestClock()
    let digests = Digests()
    let store: StateStore
    let engine: SyncEngine
    var config = Config()

    init() async throws {
        store = try StateStore()
        engine = SyncEngine(store: store, clients: MockClients(mock: github), stackFixChecker: digests, now: { [clock] in clock.now })
        config.repositories = [RepositoryConfig(name: "org/repo")]
        await github.set(pullRequests: [summary(1, head: "h1"), summary(2, head: "h2")])
        await github.set(detail: PullRequestDetail(number: 1, threads: [ReviewThread(id: "T", path: "a.swift", comments: [])]))
        await poll()
    }

    @discardableResult
    func poll() async -> RepoPollResult {
        clock.advance(900)
        return await engine.poll(config: config)[0]
    }

    func stored() async throws -> StackDeferralRecord { try #require(try await store.deferrals(prKey: lowerKey).first) }

    func overview() async throws -> PROverview { try #require(try await store.overviews().first { $0.id == lowerKey }) }
}

@Suite struct StackDeferralStoreTests {
    @Test func recordingAgainRevivesTheSameDeferral() async throws {
        let store = try StateStore()
        let first = try await store.record(deferral(thread: nil))
        var lost = first
        lost.status = .lost
        lost.lostAt = Date()
        try await store.update([lost], events: [:], at: Date())
        let again = try await store.record(deferral(thread: "T", digest: "e"))
        #expect(again.id == first.id)
        #expect(again.status == .active)
        #expect(again.threadId == "T")
        #expect(again.laterDigest == "e")
        #expect(try await store.deferrals(prKey: lowerKey).count == 1)
    }

    @Test func aReviewStartedAfterALossSettlesIt() async throws {
        let store = try StateStore()
        let ref = PRRef(repo: RepoRef(host: "github.com", owner: "org", name: "repo"), number: 1)
        try await store.save(PRRecord(ref: ref, summary: summary(1, head: "h1"), eligibility: Eligibility(isMine: false, exclusion: nil)))
        var record = try await store.record(deferral())
        record.status = .lost
        record.lostAt = Date(timeIntervalSince1970: 100)
        try await store.update([record], events: [:], at: Date())
        let before = RunRecord(id: "old", prKey: lowerKey, harnessId: "h", agent: .claude, mode: .headless, startedAt: Date(timeIntervalSince1970: 50), headSha: "h1")
        try await store.save(before)
        try await store.markReviewed(runID: "old", closedAs: .posted)
        #expect(try await store.deferrals(prKey: lowerKey).first?.status == .lost)
        let after = RunRecord(id: "new", prKey: lowerKey, harnessId: "h", agent: .claude, mode: .headless, startedAt: Date(timeIntervalSince1970: 200), headSha: "h1")
        try await store.save(after)
        try await store.markReviewed(runID: "new", closedAs: .nothingToPost)
        #expect(try await store.deferrals(prKey: lowerKey).first?.status == .settled)
    }
}

@Suite struct StackFixLostTests {
    @Test func aPushThatKeepsTheFixIsQuietAndOneThatChangesItIsNews() async throws {
        let world = try await World()
        try await world.store.record(deferral())
        #expect(await world.poll().events.isEmpty)
        #expect(await world.digests.asked == 0)

        // Rebased, but it does the same to the file.
        await world.digests.set("d", for: "h3")
        await world.github.set(pullRequests: [summary(1, head: "h1"), summary(2, head: "h3")])
        #expect(await world.poll().events.isEmpty)
        #expect(try await world.stored().laterHeadSha == "h3")
        #expect(try await world.stored().status == .active)

        await world.digests.set("changed", for: "h4")
        await world.github.set(pullRequests: [summary(1, head: "h1"), summary(2, head: "h4")])
        let events = await world.poll().events
        #expect(events.map(\.event.type) == [.stackFixLost])
        #expect(events.first?.pr.number == 1)
        #expect(events.first?.event.summary == "The fix in #2 may be gone: #2 was pushed to, and what it changes in a.swift is different now.")
        #expect(try await world.stored().status == .lost)
        let attention = Attention.of(try await world.overview(), now: world.clock.now)
        #expect(attention.group == .yourMove)
        #expect(attention.reasons.contains(.stackFixLost([2])))
        #expect(attention.reasons.first { $0 == .stackFixLost([2]) }?.title == "The fix in #2 may be gone")
        // Said once.
        #expect(await world.poll().events.isEmpty)
    }

    @Test func aCheckThatFailsIsTriedAgainRatherThanTakenForALoss() async throws {
        let world = try await World()
        try await world.store.record(deferral())
        await world.github.set(pullRequests: [summary(1, head: "h1"), summary(2, head: "h9")])
        #expect(await world.poll().events.isEmpty)
        #expect(try await world.stored().status == .active)
    }

    @Test func closingWithoutMergingLosesTheFixAndMergingSettlesIt() async throws {
        let world = try await World()
        try await world.store.record(deferral())
        await world.github.set(pullRequests: [summary(1, head: "h1")])
        await world.github.set(detail: PullRequestDetail(number: 2, state: .closed))
        let events = await world.poll().events.filter { $0.event.type == .stackFixLost }
        #expect(events.map(\.event.summary) == ["The fix in #2 may be gone: #2 closed without merging."])

        let merged = try await World()
        try await merged.store.record(deferral())
        await merged.github.set(pullRequests: [summary(1, head: "h1")])
        await merged.github.set(detail: PullRequestDetail(number: 2, state: .merged))
        #expect(await merged.poll().events.allSatisfy { $0.event.type != .stackFixLost })
        #expect(try await merged.stored().status == .settled)
    }

    @Test func aResolvedThreadNeedsNoWatching() async throws {
        let world = try await World()
        try await world.store.record(deferral())
        await world.github.set(detail: PullRequestDetail(number: 1, threads: [ReviewThread(id: "T", isResolved: true, path: "a.swift", comments: [])]))
        await world.poll()
        #expect(try await world.stored().status == .settled)
    }
}

@Suite struct StackApprovalTests {
    private func overview(_ deferrals: [StackDeferralRecord]) -> PROverview {
        let ref = PRRef(repo: RepoRef(host: "github.com", owner: "org", name: "repo"), number: 1)
        var pr = PRRecord(ref: ref, summary: summary(1, head: "h1"), eligibility: Eligibility(isMine: false, exclusion: nil))
        pr.detail = PullRequestDetail(number: 1, threads: [ReviewThread(id: "T", path: "a.swift", comments: [])])
        pr.lastReviewedSha = "h1"
        var overview = PROverview(pr: pr, unseen: [], latestRun: nil, trackedThreads: [], viewer: "me")
        overview.deferrals = deferrals
        return overview
    }

    @Test func anOpenThreadFixedLaterBlocksApprovalOnlyWhenSerious() {
        #expect(!Approval.isReady(overview([])))
        let medium = overview([deferral(severity: .medium)])
        #expect(Approval.isReady(medium))
        #expect(Approval.stackNote(medium) == "1 open thread is fixed later in the stack, in #2, and matters if this merges without it")
        #expect(!Approval.isReady(overview([deferral(severity: .high)])))
        #expect(!Approval.isReady(overview([deferral(severity: .critical)])))
        #expect(Approval.stackNote(overview([deferral(severity: .high)])) == nil)
    }

    @Test func aLostFixHoldsBackApproval() {
        var lost = deferral(severity: .low, thread: nil)
        lost.status = .lost
        let reservations = Approval.reservations(overview([deferral(severity: .low), lost]))
        #expect(reservations == ["the fix in #2 may be gone"])
    }
}

@Suite struct StackFixDigestTests {
    @Test func aRebaseKeepsTheDigestAndAChangedFixDoesNot() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["f.txt": "a\nb\nc\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["f.txt": "a\nB\nc\n"])
        func stackSecond(_ text: String) async throws {
            try await remote.run("checkout", "--quiet", "-B", "pr-2", "pr-1")
            try await remote.write(["f.txt": text])
            try await remote.commit("PR 2")
            try await remote.publish(2)
            try await remote.run("checkout", "--quiet", "main")
        }
        let unknown = String(repeating: "0", count: 40)
        func digest() async throws -> String {
            try await remote.mirrors.pathDigest(
                for: PRRef(repo: remote.repo, number: 2), host: remote.host, baseRef: "pr-1",
                baseSha: unknown, headSha: unknown, path: "f.txt"
            )
        }
        try await stackSecond("a\nB\nc\nd\n")
        let first = try await digest()

        // #1 changes a line near the fix, and #2 is rebased onto it: its context moves, its change doesn't.
        try await remote.run("checkout", "--quiet", "pr-1")
        try await remote.write(["f.txt": "A\nB\nc\n"])
        try await remote.commit("PR 1 again")
        try await remote.publish(1)
        try await remote.run("checkout", "--quiet", "main")
        try await stackSecond("A\nB\nc\nd\n")
        #expect(try await digest() == first)

        try await stackSecond("A\nB\nc\ne\n")
        #expect(try await digest() != first)
    }

    @Test func aChangedLineThatLooksLikeAFileHeaderCounts() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["q.sql": "select 1;\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["q.sql": "select 1;\n-- one\n-- two\n"])
        func digest(removing text: String) async throws -> String {
            try await remote.run("checkout", "--quiet", "-B", "pr-2", "pr-1")
            try await remote.write(["q.sql": text])
            try await remote.commit("PR 2")
            try await remote.publish(2)
            try await remote.run("checkout", "--quiet", "main")
            let unknown = String(repeating: "0", count: 40)
            return try await remote.mirrors.pathDigest(
                for: PRRef(repo: remote.repo, number: 2), host: remote.host, baseRef: "pr-1",
                baseSha: unknown, headSha: unknown, path: "q.sql"
            )
        }
        // Removed, each shows in the diff as a line of three dashes and its text.
        let one = try await digest(removing: "select 1;\n-- two\n")
        #expect(try await digest(removing: "select 1;\n-- one\n") != one)
    }
}
