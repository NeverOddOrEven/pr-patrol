import Foundation
import Testing
@testable import PRPatrolCore

/// What a session on the branch pushed before PR Patrol quit, and the stack above it.
@Suite(.serialized) struct StackFollowUpTests {
    private func record(_ world: RunWorld, id: String = "rebase-x", prKey: String, kind: SessionKind = .rebase, startHeads: [String: String], status: BranchSessionStatus = .interrupted, endedAt: Date = Date()) async throws {
        var session = BranchSessionRecord(
            id: id, prKey: prKey, prKeys: Array(startHeads.keys.sorted()), kind: kind, agent: .claude, sessionId: "s", model: nil,
            effort: "high", context: "default", worktrees: [], status: status, startedAt: endedAt.addingTimeInterval(-100),
            startHeads: startHeads
        )
        session.endedAt = endedAt
        try await world.state.save(session)
    }

    /// #1 rebased onto a newer main and pushed, as a session's rebase would.
    private func pushOneForward(_ world: RunWorld) async throws -> String {
        try await world.remote.write(["other.txt": "newer\n"])
        try await world.remote.commit("more on main")
        try await world.remote.run("checkout", "--quiet", "pr-1")
        try await world.remote.run("rebase", "--quiet", "main")
        try await world.remote.publish(1)
        let moved = try await world.remote.run("rev-parse", "HEAD")
        try await world.remote.run("checkout", "--quiet", "main")
        return moved
    }

    @Test func aSessionKeepsTheHeadsItStartedFromAcrossARestartAndAContinue() async throws {
        let world = try await RunWorld()
        var pr = try #require(try await world.state.pr(world.key()))
        pr.headRepository = world.remote.repo.fullName
        try await world.state.save(pr)
        let launch = try await world.coordinator.startBlank(prKey: world.key())
        let started = pr.headSha
        #expect(try await world.state.branchSession(launch.runID)?.startHeads == [world.key(): started])

        try await world.state.failInterruptedRuns(at: Date())
        // The branch moves while PR Patrol is away; what the session started from is not forgotten.
        try await world.state.modifyPR(world.key()) { $0.headSha = "moved-on" }
        let restarted = world.restarted()
        let again = try await restarted.resumeBranchSession(launch.runID)
        #expect(try await world.state.branchSession(launch.runID)?.startHeads == [world.key(): started])
        #expect(await restarted.openSessions().first?.startHeads == [world.key(): started])
        await restarted.terminalEnded(runID: again.runID, exitStatus: 0)
    }

    @Test func headsThatWereFollowedUpAreTakenAfreshOnContinue() async throws {
        let world = try await RunWorld()
        var pr = try #require(try await world.state.pr(world.key()))
        pr.headRepository = world.remote.repo.fullName
        try await world.state.save(pr)
        let launch = try await world.coordinator.startBlank(prKey: world.key())
        try await world.state.failInterruptedRuns(at: Date())
        try await world.state.settleStartHeads(launch.runID)
        #expect(try await world.state.branchSession(launch.runID)?.startHeads == [:])
        try await world.state.modifyPR(world.key()) { $0.headSha = "moved-on" }
        _ = try await world.restarted().resumeBranchSession(launch.runID)
        #expect(try await world.state.branchSession(launch.runID)?.startHeads == [world.key(): "moved-on"])
    }

    @Test func recordsFromBeforeHeadsWereKeptHaveNone() async throws {
        let store = try StateStore()
        // A row as the version before this one wrote it: without the column.
        try await store.database.write { db in
            try db.execute(sql: """
                INSERT INTO branchSessions (id, prKey, prKeys, kind, agent, effort, context, worktrees, status, startedAt)
                VALUES ('old', 'github.com/o/r#1', '["github.com/o/r#1"]', 'rebase', 'claude', 'high', 'default', '[]', 'interrupted', ?)
                """, arguments: [Date()])
        }
        #expect(try await store.branchSession("old")?.startHeads == [:])
        #expect(try await store.unsettledStackSessions().isEmpty)
    }

    @Test func aPushBeforeAQuitIsOfferedTheStacksRebaseAndNothingIsRebasedUntilAsked() async throws {
        let (world, one, _) = try await stackWorld()
        try await record(world, prKey: world.key(1), startHeads: [world.key(1): one])
        let newOne = try await pushOneForward(world)

        let offers = await world.coordinator.unsettledFollowUps()
        #expect(offers.map(\.id) == ["rebase-x"])
        #expect(offers.first?.moved == [world.key(1)])
        // Looking is not doing: #2 still stands on the old #1.
        #expect(try await world.remote.run("rev-parse", "pr-2^") == one)
        #expect(await world.coordinator.unsettledFollowUps().count == 1)

        let (moved, steps) = await world.coordinator.followUp(sessionID: "rebase-x")
        #expect(moved == [world.key(1)])
        #expect(steps.map(\.outcome) == [.rebased(changed: nil)])
        #expect(try await world.remote.run("rev-parse", "pr-2^") == newOne)
        #expect(try await world.state.branchSession("rebase-x")?.startHeads == [:])
        #expect(await world.coordinator.unsettledFollowUps().isEmpty)
        #expect(await world.coordinator.followUp(sessionID: "rebase-x").steps.isEmpty)
    }

    @Test func anOfferIsKeptWhileGitHubCannotBeAsked() async throws {
        let (world, one, _) = try await stackWorld()
        let remote = world.remote
        try await record(world, prKey: world.key(1), startHeads: [world.key(1): one])
        _ = try await pushOneForward(world)
        await world.github.set(headReader: { _ in throw GitHubError.invalidResponse("offline") })

        #expect(await world.coordinator.unsettledFollowUps().isEmpty)
        #expect(await world.coordinator.followUp(sessionID: "rebase-x").steps.isEmpty)
        #expect(try await world.state.branchSession("rebase-x")?.startHeads == [world.key(1): one])

        await world.github.set(headReader: { pr in try await remote.run("rev-parse", "pr-\(pr.number)") })
        #expect(await world.coordinator.unsettledFollowUps().map(\.id) == ["rebase-x"])
    }

    @Test func anOfferThatCouldNotBeAskedAboutForAWeekIsDropped() async throws {
        let (world, one, _) = try await stackWorld()
        let ended = Date().addingTimeInterval(-RunCoordinator.followUpLimit - 60)
        try await record(world, prKey: world.key(1), startHeads: [world.key(1): one], endedAt: ended)
        _ = try await pushOneForward(world)
        await world.github.set(headReader: { _ in throw GitHubError.invalidResponse("no access") })

        #expect(await world.coordinator.unsettledFollowUps().isEmpty)
        #expect(try await world.state.branchSession("rebase-x")?.startHeads == [:])
    }

    @Test func anOfferIsKeptWhileItsRepositoryIsOutOfTheConfig() async throws {
        let (world, one, _) = try await stackWorld()
        try await record(world, prKey: world.key(1), startHeads: [world.key(1): one])
        _ = try await pushOneForward(world)
        let repositories = await world.config.current.config.repositories
        try await world.config.update { $0.repositories = [] }

        #expect(await world.coordinator.unsettledFollowUps().isEmpty)
        #expect(try await world.state.branchSession("rebase-x")?.startHeads == [world.key(1): one])

        try await world.config.update { $0.repositories = repositories }
        #expect(await world.coordinator.unsettledFollowUps().map(\.id) == ["rebase-x"])
    }

    @Test func leavingThemAsTheyAreSettlesTheOffer() async throws {
        let (world, one, _) = try await stackWorld()
        try await record(world, prKey: world.key(1), startHeads: [world.key(1): one])
        _ = try await pushOneForward(world)
        await world.coordinator.settleFollowUp(sessionID: "rebase-x")
        #expect(await world.coordinator.unsettledFollowUps().isEmpty)
        #expect(try await world.remote.run("rev-parse", "pr-2^") == one)
    }

    @Test func aSessionThatMovedNothingIsSettledWithoutAnOffer() async throws {
        let (world, one, _) = try await stackWorld()
        try await record(world, prKey: world.key(1), startHeads: [world.key(1): one])
        #expect(await world.coordinator.unsettledFollowUps().isEmpty)
        #expect(try await world.state.branchSession("rebase-x")?.startHeads == [:])
    }

    @Test func aBranchWithNothingStackedOnItIsSettledWithoutAnOffer() async throws {
        let (world, _, two) = try await stackWorld()
        try await record(world, prKey: world.key(2), startHeads: [world.key(2): two])
        try await world.remote.run("checkout", "--quiet", "pr-2")
        try await world.remote.write(["c.txt": "c again\n"])
        try await world.remote.commit("more on 2")
        try await world.remote.publish(2)
        try await world.remote.run("checkout", "--quiet", "main")
        #expect(await world.coordinator.unsettledFollowUps().isEmpty)
        #expect(try await world.state.branchSession("rebase-x")?.startHeads == [:])
    }

    @Test func aSessionThatEndedCleanlyBeforeTheQuitIsOfferedToo() async throws {
        let (world, one, _) = try await stackWorld()
        try await record(world, prKey: world.key(1), kind: .fixStack, startHeads: [world.key(1): one], status: .ended)
        _ = try await pushOneForward(world)
        #expect(await world.coordinator.unsettledFollowUps().map(\.kind) == [.fixStack])
    }

    @Test func otherSessionsAreNotOfferedAStackRebase() async throws {
        let (world, one, _) = try await stackWorld()
        try await record(world, prKey: world.key(1), kind: .blank, startHeads: [world.key(1): one])
        _ = try await pushOneForward(world)
        #expect(await world.coordinator.unsettledFollowUps().isEmpty)
    }

    @Test func aRebaseNoticeIsKeptAsAnEventThatIsAlreadySeen() async throws {
        let store = try StateStore()
        let date = Date(timeIntervalSince1970: 500)
        try await store.addSeen([PatrolEvent(.stackRebased, summary: "The session pushed #1. #2 was rebased.")], prKey: "github.com/o/r#1", at: date)
        let events = try await store.events(prKey: "github.com/o/r#1")
        #expect(events.map(\.type) == [.stackRebased])
        #expect(events.first?.seenAt == date)
        #expect(NotificationPlanner.wants(.stackRebased, NotificationEvents()) == false)
    }
}
