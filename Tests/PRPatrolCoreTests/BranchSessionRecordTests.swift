import Foundation
import Testing
@testable import PRPatrolCore

@Suite(.serialized) struct BranchSessionRecordTests {
    private func world() async throws -> RunWorld {
        let world = try await RunWorld()
        var pr = try #require(try await world.state.pr(world.key()))
        pr.headRepository = world.remote.repo.fullName
        try await world.state.save(pr)
        return world
    }

    private func fixWorktree(_ world: RunWorld) -> URL {
        world.remote.paths.fixWorktree(for: PRRef(repo: world.remote.repo, number: 1))
    }

    @Test func aSessionIsKeptFromItsStartToItsEnd() async throws {
        let world = try await world()
        let launch = try await world.coordinator.startBlank(prKey: world.key())
        let running = try #require(try await world.state.branchSession(launch.runID))
        #expect(running.status == .running)
        #expect(running.kind == .blank)
        #expect(running.prKeys == [world.key()])
        #expect(running.worktrees == [fixWorktree(world).path])
        #expect(running.sessionId != nil && launch.arguments.contains(running.sessionId!))
        #expect(try await world.state.branchSessions(prKey: world.key()).map(\.id) == [launch.runID])

        await world.coordinator.terminalEnded(runID: launch.runID, exitStatus: 3)
        let ended = try #require(try await world.state.branchSession(launch.runID))
        #expect(ended.status == .ended)
        #expect(ended.exitStatus == 3)
        #expect(ended.endedAt != nil)
        // It isn't a review.
        #expect(try await world.state.runs(prKey: world.key()).isEmpty)
    }

    @Test func aSessionRunningWhenPRPatrolQuitIsInterruptedAndCanBeContinued() async throws {
        let world = try await world()
        let launch = try await world.coordinator.startBlank(prKey: world.key())
        let sessionID = try #require(try await world.state.branchSession(launch.runID)?.sessionId)
        // A crash: the terminal never reports in, and the next launch finds the record still running.
        let restarted = world.restarted()
        try await world.state.failInterruptedRuns(at: Date())
        #expect(try await world.state.branchSessions(status: .interrupted).map(\.id) == [launch.runID])

        let again = try await restarted.resumeBranchSession(launch.runID)
        #expect(again.runID == launch.runID)
        #expect(again.directory == fixWorktree(world))
        #expect(again.arguments.prefix(2) == ["--resume", sessionID])
        // Still the escape hatch.
        #expect(again.arguments.contains("--dangerously-skip-permissions"))
        #expect(again.transcript == launch.transcript)
        #expect(await restarted.openSessions().map(\.kind) == [SessionKind.blank])
        #expect(try await world.state.branchSession(launch.runID)?.status == .running)
        await #expect(throws: RunError.self) { try await restarted.resumeBranchSession(launch.runID) }

        await restarted.terminalEnded(runID: again.runID, exitStatus: 0)
        #expect(try await world.state.branchSession(launch.runID)?.status == .ended)
        #expect(await restarted.openSessions().isEmpty)
    }

    @Test func onlyTheNewestSessionOnABranchCanBeContinued() async throws {
        let world = try await world()
        let first = try await world.coordinator.startBlank(prKey: world.key())
        await world.coordinator.terminalEnded(runID: first.runID, exitStatus: 0)
        let second = try await world.coordinator.startBlank(prKey: world.key())
        await world.coordinator.terminalEnded(runID: second.runID, exitStatus: 0)
        await #expect {
            try await world.coordinator.resumeBranchSession(first.runID)
        } throws: { ($0 as? RunError)?.message.contains("later session") == true }
        #expect(await world.coordinator.openSessions().isEmpty)
        let again = try await world.coordinator.resumeBranchSession(second.runID)
        await world.coordinator.terminalEnded(runID: again.runID, exitStatus: 0)
    }

    @Test func sessionsFromBeforeTheyWereKeptAreFoundInTheirWorktrees() async throws {
        let world = try await world()
        let kept = try await world.coordinator.startBlank(prKey: world.key())
        await world.coordinator.terminalEnded(runID: kept.runID, exitStatus: 0)
        let old = "fix-20261201-090000-abcdef"
        let launch = LaunchRecord(
            agent: .claude, mode: .interactive, executable: "claude", arguments: ["go", "--session-id", "old-session", "--model", "opus"],
            model: "opus", effort: "high", context: "default", deniedCommands: [], extraArgs: [],
            workingDirectory: fixWorktree(world).path, worktreeFiles: []
        )
        try SafeDirectory(fixWorktree(world)).write(try JSONEncoder().encode(launch), to: ".prpatrol/sessions/\(old)/launch.json")

        #expect(await world.coordinator.recordLeftoverSessions() == 1)
        let found = try #require(try await world.state.branchSession(old))
        #expect(found.kind == .fix)
        #expect(found.sessionId == "old-session")
        #expect(found.model == "opus")
        #expect(found.status == .ended)
        #expect(found.worktrees == [fixWorktree(world).path])
        // Once is enough.
        #expect(await world.coordinator.recordLeftoverSessions() == 0)
    }
}
