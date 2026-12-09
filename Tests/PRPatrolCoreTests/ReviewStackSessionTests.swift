import Foundation
import Testing
@testable import PRPatrolCore

private func read(_ worktree: URL, _ path: String) -> String? {
    try? String(contentsOf: worktree.appending(path: path), encoding: .utf8)
}

@Suite struct StackReviewPromptTests {
    @Test func itSendsTheAgentThroughEachPullRequestsOwnPromptFromTheBottomUp() {
        let prompt = StackReviewPrompt.render(
            repository: "org/repo",
            members: [.init(number: 12, worktree: "/w/pr-12", brief: true), .init(number: 13, worktree: "/w/pr-13", brief: false)],
            others: [14]
        )
        #expect(prompt.contains("1. #12: worktree `/w/pr-12`. Its instructions are `/w/pr-12/.prpatrol/prompt.md`, and it writes `findings.json` and `brief.json` in `/w/pr-12/.prpatrol/`."))
        #expect(prompt.contains("2. #13: worktree `/w/pr-13`. Its instructions are `/w/pr-13/.prpatrol/prompt.md`, and it writes `findings.json` in `/w/pr-13/.prpatrol/`."))
        #expect(prompt.contains("not reviewed in this session: #14."))
        #expect(prompt.contains("only then start the next"))
        #expect(prompt.contains("version \(StackReviewPrompt.version)"))
    }
}

@Suite(.serialized) struct ReviewStackSessionTests {
    private func worktree(_ world: RunWorld, _ number: Int) -> URL {
        world.remote.paths.worktree(for: PRRef(repo: world.remote.repo, number: number))
    }

    private func start(_ world: RunWorld) async throws -> (TerminalLaunch, one: RunRecord, two: RunRecord) {
        let launch = try await world.coordinator.startReviewStack([RunRequest(prKey: world.key(1)), RunRequest(prKey: world.key(2))])
        let one = try #require(try await world.state.runs(prKey: world.key(1)).first)
        let two = try #require(try await world.state.runs(prKey: world.key(2)).first)
        return (launch, one, two)
    }

    @Test func oneSessionReviewsEachChosenPullRequestWithARunOfItsOwn() async throws {
        let (world, _, _) = try await stackWorld()
        let (launch, one, two) = try await start(world)
        let first = worktree(world, 1)
        let second = worktree(world, 2)
        #expect(launch.directory == first)
        #expect(launch.prKey == world.key(1))
        #expect(launch.arguments.first == StackReviewPrompt.initialPrompt)
        #expect(launch.arguments.contains(second.path))

        #expect(one.id == launch.runID)
        #expect(two.id != launch.runID)
        #expect(one.sessionGroup == launch.runID && two.sessionGroup == launch.runID)
        #expect(one.sessionId != nil && one.sessionId == two.sessionId)
        #expect([one.mode, two.mode] == [.interactive, .interactive])
        #expect([one.stackAware, two.stackAware] == [true, true])

        let open = await world.coordinator.openSessions().sorted { $0.prKey < $1.prKey }
        #expect(open.map(\.kind) == [.review, .review])
        #expect(open.map(\.heldBy) == [nil, world.key(1)])
        #expect(open.map(\.runID) == [one.id, two.id])

        let prompt = read(first, StackReviewPrompt.path) ?? ""
        #expect(prompt.contains("1. #1: worktree `\(first.path)`"))
        #expect(prompt.contains("2. #2: worktree `\(second.path)`"))
        #expect(read(second, ".prpatrol/prompt.md")?.contains("pull request #2.") == true)
        #expect(read(second, ".prpatrol/context/stack.json")?.contains("\"relation\" : \"below\"") == true)

        // Nothing else starts on either while it runs.
        await #expect {
            try await world.coordinator.start(RunRequest(prKey: world.key(2)))
        } throws: { ($0 as? RunError)?.activeRunID == two.id }

        // Findings written in the second's worktree are the second's.
        try SafeDirectory(second).write(
            Data(#"{"schemaVersion":1,"summary":"Nothing to report.","findings":[],"resolutions":[]}"#.utf8),
            to: RunArtifacts.findingsPath
        )
        _ = try await world.wait(two.id) { $0.status == .findingsReady }
        #expect(try await world.state.run(one.id)?.status == .running)

        // Ending it ends it for both.
        await world.coordinator.terminalEnded(runID: launch.runID, exitStatus: 0)
        #expect(await world.coordinator.openSessions().isEmpty)
        // The second came back with nothing to say, so it closes as such; the first wrote nothing.
        #expect(try await world.state.run(one.id)?.closedAs == nil)
        #expect(try await world.state.run(one.id)?.status == .finished)
        #expect(try await world.state.run(two.id)?.closedAs == .noFindings)
    }

    @Test func aPullRequestWithASessionStopsTheWholeStart() async throws {
        let (world, _, _) = try await stackWorld()
        guard case .terminal(let single) = try await world.coordinator.start(RunRequest(prKey: world.key(2))) else {
            Issue.record("expected a terminal launch")
            return
        }
        await #expect {
            try await world.coordinator.startReviewStack([RunRequest(prKey: world.key(1)), RunRequest(prKey: world.key(2))])
        } throws: { ($0 as? RunError)?.activeRunID == single.runID }
        #expect(await world.coordinator.openSessions().map(\.prKey) == [world.key(2)])
        #expect(try await world.state.runs(prKey: world.key(1)).isEmpty)
        await world.coordinator.terminalEnded(runID: single.runID, exitStatus: 0)
    }

    @Test func cancellingOnePullRequestCancelsTheSessionAndContinuingOneContinuesItAll() async throws {
        let (world, _, _) = try await stackWorld()
        let (launch, one, two) = try await start(world)
        await world.coordinator.cancel(runID: two.id)
        await world.coordinator.terminalEnded(runID: launch.runID, exitStatus: 143)
        #expect(try await world.state.run(one.id)?.status == .cancelled)
        #expect(try await world.state.run(two.id)?.status == .cancelled)

        let again = try await world.coordinator.resume(runID: two.id)
        #expect(again.runID == launch.runID)
        #expect(again.prKey == world.key(1))
        #expect(again.directory == worktree(world, 1))
        #expect(again.arguments.prefix(2) == ["--resume", try #require(one.sessionId)])
        #expect(again.arguments.contains(worktree(world, 2).path))
        let open = await world.coordinator.openSessions().sorted { $0.prKey < $1.prKey }
        #expect(open.map(\.heldBy) == [nil, world.key(1)])
        #expect(try await world.state.run(two.id)?.status == .running)

        await world.coordinator.terminalEnded(runID: again.runID, exitStatus: 0)
        #expect(await world.coordinator.openSessions().isEmpty)
        #expect(try await world.state.run(one.id)?.status == .cancelled)
        #expect(try await world.state.run(two.id)?.status == .cancelled)
    }
}
