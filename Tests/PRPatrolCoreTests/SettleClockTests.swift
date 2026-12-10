import Foundation
import GRDB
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

private struct World {
    let github = MockGitHub()
    let clock = TestClock()
    let fingerprints = Fingerprints()
    let store: StateStore
    let engine: SyncEngine
    var config = Config()
    let key = "github.com/org/repo#1"

    init() throws {
        store = try StateStore()
        engine = SyncEngine(
            store: store, clients: MockClients(mock: github), fingerprinter: fingerprints, now: { [clock] in clock.now }
        )
        config.repositories = [RepositoryConfig(name: "org/repo")]
    }

    func poll(after seconds: TimeInterval = 900) async {
        clock.advance(seconds)
        _ = await engine.poll(config: config)
    }

    func changedAt() async throws -> Date? { try await store.pr(key)?.contentChangedAt }

    func summary(head: String = "h1") -> PullRequestSummary {
        PullRequestSummary(number: 1, title: "PR", author: "other", labels: ["ready for review"], headOid: head)
    }
}

@Suite struct SettleClockTests {
    @Test func firstSightStartsTheClock() async throws {
        let world = try World()
        await world.fingerprints.set("a", for: "h1")
        await world.github.set(pullRequests: [world.summary()])
        #expect(try await world.changedAt() == nil)
        await world.poll()
        #expect(try await world.changedAt() == world.clock.now)
    }

    @Test func aNewFingerprintMovesTheClock() async throws {
        let world = try World()
        await world.fingerprints.set("a", for: "h1")
        await world.fingerprints.set("b", for: "h2")
        await world.github.set(pullRequests: [world.summary()])
        await world.poll()
        let first = try #require(try await world.changedAt())
        await world.github.set(pullRequests: [world.summary(head: "h2")])
        await world.poll(after: 3600)
        let second = try #require(try await world.changedAt())
        #expect(second == first.addingTimeInterval(3600 + 0))
        #expect(second == world.clock.now)
    }

    @Test func aRebaseLeavesTheFingerprintAndSoTheClock() async throws {
        let world = try World()
        await world.fingerprints.set("same", for: "h1")
        await world.fingerprints.set("same", for: "rebased")
        await world.github.set(pullRequests: [world.summary()])
        await world.poll()
        let first = try #require(try await world.changedAt())
        await world.github.set(pullRequests: [world.summary(head: "rebased")])
        await world.poll(after: 7200)
        #expect(try await world.store.pr(world.key)?.headSha == "rebased")
        #expect(try await world.changedAt() == first)
    }

    @Test func aCommentDoesNotMoveTheClock() async throws {
        let world = try World()
        await world.fingerprints.set("a", for: "h1")
        await world.github.set(pullRequests: [world.summary()])
        await world.poll()
        let first = try #require(try await world.changedAt())
        var talked = world.summary()
        talked.updatedAt = world.clock.now.addingTimeInterval(500)
        await world.github.set(pullRequests: [talked])
        await world.github.set(detail: PullRequestDetail(number: 1, comments: [ThreadComment(id: "c1", author: "x", body: "hello")]))
        await world.poll(after: 7200)
        #expect(try await world.changedAt() == first)
    }

    @Test func aPullRequestCarriedOverFromBeforeTheClockStartsItAtTheFirstPoll() async throws {
        let world = try World()
        let ref = PRRef(repo: RepoRef(host: "github.com", owner: "org", name: "repo"), number: 1)
        var old = PRRecord(ref: ref, summary: world.summary(), eligibility: Eligibility(isMine: false, exclusion: nil))
        old.diffFingerprint = "a"
        old.fingerprintedRevision = old.revision
        try await world.store.save(old)
        await world.github.set(pullRequests: [world.summary()])
        await world.poll()
        #expect(try await world.changedAt() == world.clock.now)
        // And a later poll, the content still the same, leaves it.
        let first = try await world.changedAt()
        await world.poll(after: 7200)
        #expect(try await world.changedAt() == first)
    }

    @Test func aFailedFingerprintLeavesNoClockAndSoNoCandidate() async throws {
        let world = try World()
        await world.github.set(pullRequests: [world.summary()])
        await world.poll()
        #expect(try await world.changedAt() == nil)
    }
}

@Suite struct AutopilotMigrationTests {
    @Test func v13IsRegisteredAfterV22AndAddsOnlyColumns() throws {
        let names = StateStore.migrator.migrations
        let index = try #require(names.firstIndex(of: "v13"))
        #expect(index == names.firstIndex(of: "v22")! + 1)
        // Closed-loop's v15 alters what v13 made, so it is registered right after.
        #expect(names.dropFirst(index + 1).elementsEqual(["v15"]))
    }

    @Test func aDatabaseAtV22MigratesWithItsRowsAndDefaults() throws {
        let queue = try DatabaseQueue()
        // Applied up to and including v22: everything but v13, which is registered after it.
        try StateStore.migrator.migrate(queue, upTo: "v22")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO runs (id, prKey, harnessId, harnessSha, agent, mode, effort, context, postMode, status, startedAt, headSha)
                VALUES ('r1', 'github.com/o/r#1', 'h', '', 'claude', 'headless', 'high', 'default', 'comment', 'posted', ?, 'h1')
                """, arguments: [Date()])
            try db.execute(sql: """
                INSERT INTO heldPosts (prKey, kind, reason, headSha, status, createdAt)
                VALUES ('github.com/o/r#1', 'splitProposal', 'askFirst', 'h1', 'waiting', ?)
                """, arguments: [Date()])
        }
        try StateStore.migrator.migrate(queue)
        try queue.read { db in
            let run = try #require(try RunRecord.fetchOne(db, key: "r1"))
            #expect(run.trigger == .manual)
            #expect(run.startedNothing == nil)
            let held = try #require(try HeldPostRecord.fetchOne(db))
            #expect(held.detail == nil && held.retryUntil == nil && held.lastTriedAt == nil)
        }
    }
}

@Suite struct ClosedLoopMigrationTests {
    @Test func v15IsRegisteredLastAfterV13() throws {
        let names = StateStore.migrator.migrations
        #expect(names.last == "v15")
        let v15 = try #require(names.firstIndex(of: "v15"))
        let v13 = try #require(names.firstIndex(of: "v13"))
        #expect(v15 == v13 + 1)
    }

    @Test func aDatabaseAtV13MigratesWithItsRowsAndKeepsWhatItWritesAfter() throws {
        let queue = try DatabaseQueue()
        try StateStore.migrator.migrate(queue, upTo: "v13")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO runs (id, prKey, harnessId, harnessSha, agent, mode, effort, context, postMode, status, startedAt, headSha)
                VALUES ('r1', 'github.com/o/r#1', 'h', '', 'claude', 'headless', 'high', 'default', 'comment', 'posted', ?, 'h1')
                """, arguments: [Date()])
            try db.execute(sql: """
                INSERT INTO heldPosts (prKey, kind, reason, headSha, status, createdAt)
                VALUES ('github.com/o/r#1', 'splitProposal', 'askFirst', 'h1', 'waiting', ?)
                """, arguments: [Date()])
        }
        try StateStore.migrator.migrate(queue)
        try queue.write { db in
            var run = try #require(try RunRecord.fetchOne(db, key: "r1"))
            #expect(run.repliesAsked == nil)
            var held = try #require(try HeldPostRecord.fetchOne(db))
            #expect(held.threadId == nil && held.payload == nil && held.editedBody == nil)
            run.repliesAsked = ["T1": "c2", "T2": "c9"]
            try run.update(db)
            held.threadId = "T1"
            held.payload = #"{"verdict":"counter"}"#
            held.editedBody = "Edited."
            try held.update(db)
        }
        try queue.read { db in
            #expect(try RunRecord.fetchOne(db, key: "r1")?.repliesAsked == ["T1": "c2", "T2": "c9"])
            let held = try #require(try HeldPostRecord.fetchOne(db))
            #expect(held.threadId == "T1" && held.editedBody == "Edited." && held.payload == #"{"verdict":"counter"}"#)
        }
    }
}

@Suite struct InterruptedRunFactTests {
    private func run(_ id: String, _ status: RunStatus, mode: SessionMode = .headless) -> RunRecord {
        RunRecord(
            id: id, prKey: "github.com/o/r#1", harnessId: "h", agent: .claude, mode: mode, effort: "high", context: "default",
            postMode: .comment, status: status, startedAt: Date(), headSha: "h1"
        )
    }

    @Test func aRunThatWasWaitingOrPreparingIsKnownAfterwardsToHaveStartedNothing() async throws {
        let store = try StateStore()
        for (id, status) in [("queued", RunStatus.queued), ("preparing", .preparing), ("running", .running), ("done", .posted)] {
            try await store.save(run(id, status))
        }
        try await store.failInterruptedRuns(at: Date())
        #expect(try await store.run("queued")?.status == .interrupted)
        #expect(try await store.run("queued")?.startedNothing == true)
        #expect(try await store.run("preparing")?.startedNothing == true)
        // A run that was running spent tokens, and what it found is kept.
        #expect(try await store.run("running")?.status == .interrupted)
        #expect(try await store.run("running")?.startedNothing == false)
        #expect(try await store.run("done")?.status == .posted)
        #expect(try await store.run("done")?.startedNothing == nil)
    }

    @Test func theTriggerOfARunSurvivesTheStore() async throws {
        let store = try StateStore()
        var sweep = run("s", .posted)
        sweep.trigger = .sweep
        try await store.save(sweep)
        #expect(try await store.run("s")?.trigger == .sweep)
        #expect(try await store.run("s")?.trigger.priority == 1)
    }

    @Test func aRequestKeptBeforeTheTriggerExistedIsStillReadAsTheUsers() throws {
        let old = #"{"prKey":"github.com/o/r#1","overrides":{},"excludedInstructions":[],"attended":true}"#
        let request = try JSONDecoder().decode(RunRequest.self, from: Data(old.utf8))
        #expect(request.trigger == .manual && request.attended)
        var automatic = RunRequest(prKey: "github.com/o/r#1", attended: false, trigger: .autopilot)
        automatic.excludedInstructions = ["a"]
        let again = try JSONDecoder().decode(RunRequest.self, from: JSONEncoder().encode(automatic))
        #expect(again.trigger == .autopilot && !again.attended)
    }
}
