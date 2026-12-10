import Foundation
import Testing
@testable import PRPatrolCore

/// The run queue with a real coordinator and the fake agent: who goes first, and what a quit leaves to be put back.
@Suite struct AutopilotQueueTests {
    private func request(_ world: RunWorld, _ number: Int, trigger: RunTrigger) -> RunRequest {
        RunRequest(
            prKey: world.key(number), overrides: SettingsOverride(mode: .headless, postMode: .comment), attended: false,
            trigger: trigger
        )
    }

    /// One place, taken by a run that is going, with more waiting behind it.
    private func busy(_ world: RunWorld) async throws -> String {
        try await world.config.update { $0.review.maxConcurrent = 1 }
        try await world.fake("slow")
        let running = try await world.coordinator.start(request(world, 1, trigger: .autopilot)).runID
        _ = try await world.wait(running) { $0.status == .running }
        return running
    }

    private func waitForQueue(_ world: RunWorld, count: Int) async throws {
        for _ in 0..<400 {
            if await world.coordinator.queue().count == count { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw RunError("The queue never reached \(count).")
    }

    @Test func aRunTheUserStartsOvertakesWaitingAutomaticOnesAndARunningOneIsNotTouched() async throws {
        let world = try await RunWorld(prs: [1, 2, 3, 4])
        let running = try await busy(world)
        let first = try await world.coordinator.start(request(world, 2, trigger: .autopilot)).runID
        try await waitForQueue(world, count: 1)
        let sweep = try await world.coordinator.start(request(world, 3, trigger: .sweep)).runID
        try await waitForQueue(world, count: 2)
        let manual = try await world.coordinator.start(request(world, 4, trigger: .manual)).runID
        try await waitForQueue(world, count: 3)

        // Next first: the user's, then a sweep's, then autopilot's.
        let queue = await world.coordinator.queue()
        #expect(queue.map(\.runID) == [manual, sweep, first])
        #expect(queue.map(\.position) == [1, 2, 3])
        #expect(queue.map(\.trigger) == [.manual, .sweep, .autopilot])
        #expect(try await world.state.run(running)?.status == .running)

        await world.coordinator.cancelAll()
        try await world.idle()
    }

    @Test func aRunStartedByAnAutomaticTriggerIsRecordedAsSuch() async throws {
        let world = try await RunWorld()
        try await world.fake("clean")
        let id = try await world.coordinator.start(request(world, 1, trigger: .sweep)).runID
        let run = try await world.wait(id)
        #expect(run.trigger == .sweep)
        // A retry is the user's own, and attended.
        let retry = RunRequest(repeating: run)
        #expect(retry.trigger == .manual && retry.attended)
        await world.coordinator.cancelAll()
        try await world.idle()
    }

    @Test func runsAQuitFoundWaitingComeBackInOrderManualFirstAndARunningOneDoesNot() async throws {
        let world = try await RunWorld(prs: [1, 2, 3, 4, 5])
        let running = try await busy(world)
        let automatic = try await world.coordinator.start(request(world, 2, trigger: .autopilot)).runID
        try await waitForQueue(world, count: 1)
        let sweep = try await world.coordinator.start(request(world, 3, trigger: .sweep)).runID
        try await waitForQueue(world, count: 2)
        let manual = try await world.coordinator.start(request(world, 4, trigger: .manual)).runID
        try await waitForQueue(world, count: 3)

        // What the next launch does.
        try await world.state.failInterruptedRuns(at: Date())
        let waited = try #require(try await world.state.run(automatic))
        #expect(waited.status == .interrupted && waited.startedNothing == true)
        #expect(try await world.state.run(running)?.startedNothing == false)

        let restarted = world.restarted()
        let driver = AutopilotDriver(state: world.state, config: world.config, starter: restarted)
        let report = await driver.afterPoll()
        #expect(report.putBack.map(\.prKey) == [world.key(4), world.key(3), world.key(2)])
        #expect(report.putBack.map(\.trigger) == [.manual, .sweep, .autopilot])
        // Each started again unattended, by its own trigger, in the order of the queue; the one that was going isn't back.
        let replacements = try await world.state.allRuns().filter { [manual, sweep, automatic].contains($0.id) == false && $0.id != running }
        #expect(Set(replacements.map(\.prKey)) == [world.key(2), world.key(3), world.key(4)])
        #expect(Set(replacements.map(\.trigger)) == [.manual, .sweep, .autopilot])
        #expect(replacements.allSatisfy { $0.mode == .headless })
        #expect(try await world.state.run(automatic)?.replacedBy != nil)
        #expect(try await world.state.run(running)?.replacedBy == nil)
        #expect(await restarted.queue().count == 2, "one place, one running, two waiting")

        // Nothing comes back twice: the originals are marked, and what replaced them is going or waiting, not interrupted.
        let again = await AutopilotDriver(state: world.state, config: world.config, starter: world.restarted()).afterPoll()
        #expect(again.putBack.isEmpty)
        await restarted.cancelAll()
        await world.coordinator.cancelAll()
        try await world.idle()
    }

    @Test func aRunPutBackIsNotAttendedSoNoTerminalOpens() async throws {
        let world = try await RunWorld()
        try await world.fake("clean")
        var waiting = RunRecord(
            id: "queued", prKey: world.key(1), harnessId: "deep-review", agent: .claude, mode: .headless,
            status: .interrupted, startedAt: Date(), headSha: "x"
        )
        waiting.trigger = .autopilot
        waiting.startedNothing = true
        waiting.endedAt = Date()
        try await world.state.save(waiting)
        let request = RunRequest(puttingBack: waiting)
        #expect(!request.attended && request.trigger == .autopilot && request.overrides.mode == .headless)
        // By itself `repeating` would be attended, which opens a terminal.
        #expect(RunRequest(repeating: waiting).attended)
        await world.coordinator.cancelAll()
    }

    @Test func aRunOlderThanADayIsNotPutBack() async throws {
        let world = try await RunWorld()
        var stale = RunRecord(
            id: "stale", prKey: world.key(1), harnessId: "deep-review", agent: .claude, mode: .headless,
            status: .interrupted, startedAt: Date().addingTimeInterval(-3 * 24 * 3600), headSha: "x"
        )
        stale.startedNothing = true
        stale.endedAt = Date().addingTimeInterval(-2 * 24 * 3600)
        try await world.state.save(stale)
        let report = await AutopilotDriver(state: world.state, config: world.config, starter: world.coordinator).afterPoll()
        #expect(report.putBack.isEmpty)
    }

    @Test func ofSeveralRunsForOnePullRequestOnlyTheNewestIsStartedAndAllAreMarkedReplaced() async throws {
        let world = try await RunWorld()
        try await world.fake("clean")
        for (id, ago) in [("older", 120.0), ("newer", 60.0)] {
            var run = RunRecord(
                id: id, prKey: world.key(1), harnessId: "deep-review", agent: .claude, mode: .headless,
                status: .interrupted, startedAt: Date().addingTimeInterval(-ago), headSha: "x"
            )
            run.trigger = .sweep
            run.startedNothing = true
            run.endedAt = Date().addingTimeInterval(-ago)
            try await world.state.save(run)
        }
        let report = await AutopilotDriver(state: world.state, config: world.config, starter: world.coordinator).afterPoll()
        #expect(report.putBack.count == 1)
        let new = try #require(report.putBack.first?.runID)
        #expect(try await world.state.run("older")?.replacedBy == new)
        #expect(try await world.state.run("newer")?.replacedBy == new)
        _ = try await world.wait(new)
        await world.coordinator.cancelAll()
        try await world.idle()
    }
}
