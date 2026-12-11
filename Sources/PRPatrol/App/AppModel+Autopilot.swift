import AppKit
import PRPatrolCore

/// A sweep waiting for the user to start it.
struct SweepRequest: Identifiable {
    let id = UUID()
    var plan: SweepPlan
}

extension AppModel {
    /// Automatic reviews running in the background now: autopilot's and a sweep's, not one the user took over.
    var automaticRuns: [PROverview] {
        overviews.filter { overview in
            guard let run = overview.latestRun else { return false }
            return run.status.isActive && run.mode == .headless && run.trigger.isAutomatic && !run.isResumed
        }
    }

    /// What autopilot waits on and what a sweep would review, read after every reload, and the timer for the next settle.
    func refreshAutopilot() async {
        guard let services else { return }
        let standing = await services.autopilot.standing()
        if standing != autopilotStanding { autopilotStanding = standing }
        let candidates = await services.autopilot.sweepCandidates()
        if candidates != sweepCandidates { sweepCandidates = candidates }
        armSettleTimer()
    }

    /// Polls a repository just when its first pull request's content has settled, so that the review starts then and not
    /// at the next full poll. Nothing starts while polling is paused: the scheduler holds the poll back (SPEC §9).
    private func armSettleTimer() {
        settleTimer?.cancel()
        guard let next = autopilotStanding.upNext.first else { return }
        let delay = max(next.settlesAt.timeIntervalSinceNow, 0) + 1
        let repository = next.repoKey
        settleTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            // In a task of its own: the poll reloads, which arms this timer again and so cancels this task, and a
            // cancelled poll skips its fingerprinting.
            Task { await self.scheduler?.pollNow(repositories: [repository]) }
        }
    }

    // MARK: Sweep

    func showSweep() {
        guard !sweepCandidates.isEmpty else { return }
        sweepRequest = SweepRequest(plan: SweepPlan.of(sweepCandidates, config: config))
    }

    func startSweep(_ keys: [String]) {
        guard let services else { return }
        Task {
            let report = await services.autopilot.sweep(keys)
            for start in report.started {
                await services.logger.log(.info, "A sweep started a review of \(start.prKey) (\(start.runID)).")
            }
            for (key, message) in report.failures {
                await services.logger.log(.warning, "A sweep couldn't start a review of \(key): \(message)")
            }
            var problems = report.failures.map { "\(title(of: $0.key)): \($0.value)" }.sorted()
            if !report.heldByPendingReview.isEmpty {
                problems.append("\(report.heldByPendingReview.count) left alone: you have a pending review on \(report.heldByPendingReview.count == 1 ? "it" : "them").")
            }
            if !problems.isEmpty { await fail(problems.joined(separator: "\n")) }
            await reload()
        }
    }

    private func title(of prKey: String) -> String {
        overviews.first { $0.id == prKey }.map { "\($0.pr.repo)#\($0.pr.number)" } ?? prKey
    }

    // MARK: Take Over

    /// Stops a running background review and continues its conversation in a terminal. The run counts as attended from then.
    func takeOver(_ run: RunRecord) {
        guard let runs = services?.runs else { return }
        selectedPR = run.prKey
        showPullRequests()
        detailTab = .terminal
        preparing.insert(run.prKey)
        Task {
            defer { preparing.remove(run.prKey) }
            do {
                await host(try await runs.takeOver(runID: run.id))
            } catch {
                await fail("Couldn't take over the review: \(error.localizedDescription)")
            }
        }
    }

    /// Why Take Over can't be used on a review yet, or nil when it can.
    func takeOverProblem(_ run: RunRecord) -> String? {
        run.sessionId == nil ? "\(toolLabel(run.agent)) hasn't given this review a session to continue yet." : nil
    }
}
