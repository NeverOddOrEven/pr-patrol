import AppKit
import PRPatrolCore

/// A session refused because its PR already has one.
struct SessionConflict: Identifiable {
    enum Start {
        case review(RunRequest)
        /// A session on the branch, and for a stacked rebase what to rebase onto.
        case onBranch(SessionKind, SettingsOverride, RebaseOnto?)
    }

    var prKey: String
    var start: Start
    var activeRunID: String
    var id: String { activeRunID }
}

/// A fix worktree someone has asked to discard, as it stood when they asked.
struct FixDiscard: Identifiable {
    var pr: PRRecord
    var state: FixWorktreeState
    var id: String { pr.key }
}

/// A session whose PR has been closed or merged under it.
struct ClosedSession: Identifiable {
    var runID: String
    var prKey: String
    var title: String
    var kind: SessionKind
    var id: String { runID }
}

extension AppModel {
    func hasSession(_ prKey: String) -> Bool {
        activeSessions.contains { $0.prKey == prKey }
    }

    func activeSession(_ prKey: String) -> SessionInfo? {
        activeSessions.first { $0.prKey == prKey }
    }

    /// Sessions running, counting a Fix Stack or Review Stack session once however many pull requests it holds.
    var sessionCount: Int { activeSessions.filter { $0.heldBy == nil }.count }

    func follow(_ runs: RunCoordinator) async {
        let updates = await runs.updates()
        subscribe(Task { [weak self] in
            for await update in updates {
                guard let self else { return }
                switch update {
                case .changed:
                    let before = activeSessions
                    activeSessions = await runs.openSessions()
                    // A session on the branch may have pushed to it.
                    let ended = before.filter { session in
                        session.kind != .review && !activeSessions.contains { $0.runID == session.runID }
                    }
                    if !ended.isEmpty { syncAfterChange(ended.map(\.prKey)) }
                    for session in ended where session.kind.carriesTheStack { followUpTheStack(after: session) }
                    for session in ended where session.kind == .split { splitEnded(session) }
                    queuedRuns = await runs.queue()
                    placesInUse = await runs.placesInUse()
                    startQueuedReviews()
                    await loadInterruptedSessions()
                    applySleepPolicy()
                    runsRevision += 1
                    await reload()
                case .findings(let snapshot):
                    received(snapshot)
                case .brief(let snapshot):
                    briefs[snapshot.runID] = snapshot
                    runsRevision += 1
                case .event(let prKey, let event):
                    notify(event, prKey: prKey)
                case .output(let runID, let text):
                    appendOutput(text, runID: runID)
                case .answers(_, _, let notice):
                    sessionNotice = notice
                    await loadHeldPosts()
                }
            }
        })
    }

    private func received(_ snapshot: FindingsSnapshot) {
        findings[snapshot.runID] = snapshot
        runsRevision += 1
        if snapshot.document != nil { loadPreview(snapshot.runID) }
        // Attended sessions get the Dock rather than a pop-up (SPEC §10).
        if snapshot.document != nil, config.notifications.dockBounce {
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    private func appendOutput(_ text: String, runID: String) {
        if let output = headlessOutput[runID] {
            output.append(text)
        } else {
            let output = RunOutput()
            output.append(text)
            headlessOutput[runID] = output
        }
    }

    func review(
        _ prKey: String, harness: String? = nil, overrides: SettingsOverride = SettingsOverride(), excluding excluded: Set<String> = [],
        stackAware: Bool? = nil, brief: Bool? = nil
    ) {
        start(RunRequest(
            prKey: prKey, harnessID: harness, overrides: overrides, excludedInstructions: excluded.sorted(), stackAware: stackAware,
            brief: brief
        ))
    }

    /// Reviews the same pull request again, with the settings that run had.
    func reviewAgain(_ runID: String) {
        Task {
            guard let run = try? await services?.state.run(runID) else {
                await fail("That run is no longer known.")
                return
            }
            start(RunRequest(repeating: run))
        }
    }

    private func start(_ request: RunRequest) {
        guard let runs = services?.runs else { return }
        selectedPR = request.prKey
        showPullRequests()
        detailTab = .terminal
        preparing.insert(request.prKey)
        Task {
            defer { preparing.remove(request.prKey) }
            do {
                switch try await runs.start(request) {
                case .terminal(let launch):
                    await host(launch)
                case .background:
                    terminals.close(request.prKey)
                }
                checkPendingReview(request.prKey)
            } catch let error as RunError where error.activeRunID != nil {
                sessionConflict = SessionConflict(prKey: request.prKey, start: .review(request), activeRunID: error.activeRunID ?? "")
            } catch is CancellationError {
            } catch {
                await fail("Couldn't start the review: \(error.localizedDescription)")
            }
        }
    }

    func host(_ launch: TerminalLaunch) async {
        guard let runs = services?.runs else { return }
        do {
            terminals.close(launch.prKey)
            try terminals.start(launch) { status in
                Task { await runs.terminalEnded(runID: launch.runID, exitStatus: status) }
            }
        } catch {
            await runs.terminalEnded(runID: launch.runID, exitStatus: 126)
            await fail(error.localizedDescription)
            return
        }
        let interactive = terminals.running.count
        if interactive > config.review.maxConcurrent {
            sessionNotice = "\(interactive) interactive sessions are open, more than maxConcurrent (\(config.review.maxConcurrent))."
        }
    }

    /// Opens a session that grills the user about the PR's open review feedback, then fixes it (SPEC §7.4).
    func fixFeedback(_ prKey: String, overrides: SettingsOverride = SettingsOverride()) {
        startOnBranch(prKey, kind: .fix, overrides: overrides)
    }

    /// Opens a session on the PR's branch with no task, for the user to direct.
    func openSession(_ prKey: String, overrides: SettingsOverride = SettingsOverride()) {
        startOnBranch(prKey, kind: .blank, overrides: overrides)
    }

    /// Has GitHub rebase the PR's branch onto its base branch, so approvals stay. When GitHub refuses (a conflict, for
    /// one), it opens the session that does it with an agent and the user. In a stack, the PRs stacked on it follow.
    func rebase(_ prKey: String) {
        guard let runs = services?.runs, let pr = overviews.first(where: { $0.id == prKey })?.pr,
              rebasing.insert(prKey).inserted
        else { return }
        let name = "\(pr.repo)#\(pr.number)"
        Task {
            defer {
                rebasing.remove(prKey)
                runsRevision += 1
            }
            do {
                switch try await runs.rebase(prKey: prKey) {
                case .rebased(let from, let to, let changed):
                    var notice = "GitHub rebased \(name) onto \(pr.baseRef): @\(shortSHA(from)) → "
                        + (to.map { "@\(shortSHA($0))." } ?? "a new head that hadn't shown yet when PR Patrol last looked.")
                    if let changed { notice += " Check it: \(changed)." }
                    sessionNotice = notice
                    // Shown as updating at once: the stack above takes a while.
                    syncAfterChange([prKey])
                    guard let stack = stacks[prKey], !stack.children(of: prKey).isEmpty else { break }
                    guard let to else {
                        sessionNotice = notice + " The pull requests stacked on it were left as they were: rebase them once it shows."
                        break
                    }
                    sessionNotice = notice + " Rebasing the pull requests stacked on it…"
                    let steps = await runs.rebaseAbove(prKey: prKey, from: from, to: to)
                    sessionNotice = [notice, StackRebaseStep.summary(steps)].filter { !$0.isEmpty }.joined(separator: " ")
                    syncAfterChange(stack.members.map(\.key))
                    openRebaseSessions(for: steps)
                case .upToDate:
                    syncAfterChange([prKey])
                case .needsSession(let why):
                    // GitHub's rebase needs nowhere to push to, but the session it hands over to does.
                    if let problem = PushTarget.make(for: pr).problem {
                        sessionNotice = "\(name) wasn't rebased: \(why). Nothing was changed, and a session can't do it "
                            + "either, as it would have to push: \(problem)"
                        break
                    }
                    sessionNotice = "\(name) wasn't rebased: \(why). Nothing was changed, and a session is doing it with you."
                    startOnBranch(prKey, kind: .rebase)
                }
            } catch let error as RunError where error.activeRunID != nil {
                await fail("\(name) already has a session. End it before rebasing.")
            } catch {
                await fail("Couldn't rebase \(name): \(error.localizedDescription)")
            }
        }
    }

    /// A rebase session for each stacked PR GitHub couldn't rebase, moving only its own commits.
    private func openRebaseSessions(for steps: [StackRebaseStep]) {
        for step in StackRebaseStep.forSessions(steps) {
            startOnBranch(step.key, kind: .rebase, onto: step.onto)
        }
    }

    /// Once a session that may have moved branches in a stack ends, the PRs stacked on each moved one are rebased onto it.
    private func followUpTheStack(after session: SessionInfo) {
        guard session.startHeads.keys.contains(where: { stacks[$0] != nil }) else { return }
        Task { await followUp(sessionID: session.runID) }
    }

    /// Rebases what stands on the branches a session pushed to, settles it, and says what became of them: on screen,
    /// and kept as an event on the first pull request it moved, as nobody need be looking.
    func followUp(sessionID: String) async {
        guard let runs = services?.runs else { return }
        let (moved, steps) = await runs.followUp(sessionID: sessionID)
        guard !steps.isEmpty else { return }
        let numbers = moved.compactMap { key in overviews.first { $0.id == key }?.pr.number }
        let notice = "The session pushed \(CommentRenderer.list(numbers)). " + StackRebaseStep.summary(steps)
        sessionNotice = notice
        if let key = moved.first {
            try? await services?.state.addSeen([PatrolEvent(.stackRebased, summary: notice)], prKey: key, at: Date())
        }
        if let stack = moved.first.flatMap({ stacks[$0] }) { syncAfterChange(stack.members.map(\.key)) }
        openRebaseSessions(for: steps)
    }

    /// Finds the sessions whose pushes the stack was never rebased for, because PR Patrol quit first, and offers to.
    func loadFollowUps() async {
        guard let runs = services?.runs else { return }
        stackFollowUps = await runs.unsettledFollowUps()
    }

    /// The pull requests a session pushed to that others are stacked on, by number.
    func followUpNumbers(_ followUp: RunCoordinator.StackFollowUp) -> String {
        CommentRenderer.list(followUp.moved.compactMap { key in overviews.first { $0.id == key }?.pr.number })
    }

    func rebaseStack(after followUp: RunCoordinator.StackFollowUp) {
        stackFollowUps.removeAll { $0.id == followUp.id }
        Task { await self.followUp(sessionID: followUp.id) }
    }

    func dismissFollowUp(_ followUp: RunCoordinator.StackFollowUp) {
        stackFollowUps.removeAll { $0.id == followUp.id }
        Task { await services?.runs.settleFollowUp(sessionID: followUp.id) }
    }

    /// Offers to fix a stack in one session, each member with open feedback chosen to start with.
    func showStackFix(_ stack: PRStack) {
        let plan = stack.fixPlan(among: overviews)
        guard !plan.choices.isEmpty else {
            Task { await fail("No pull request in this stack is open.") }
            return
        }
        showMainWindow?()
        stackFixRequest = StackFixRequest(plan: plan)
    }

    /// Opens one session that reviews the chosen members of a stack from the bottom up, shown on the lowest.
    func reviewStack(_ prKeys: [String], harness: String?, agent: AgentKind?, postMode: PostMode) {
        guard let runs = services?.runs, let anchor = prKeys.first else { return }
        selectedPR = anchor
        showPullRequests()
        detailTab = .terminal
        preparing.formUnion(prKeys)
        let requests = prKeys.map {
            // Review Stack says each review is shown the stack, whatever the repository's own setting.
            RunRequest(prKey: $0, harnessID: harness, overrides: SettingsOverride(agent: agent, postMode: postMode), stackAware: true)
        }
        Task {
            defer {
                preparing.subtract(prKeys)
                runsRevision += 1
            }
            do {
                await host(try await runs.startReviewStack(requests))
                for key in prKeys { checkPendingReview(key) }
            } catch is CancellationError {
            } catch {
                await fail("Couldn't start the Review Stack session: \(error.localizedDescription)")
            }
        }
    }

    /// Opens one session that fixes the open feedback on the chosen members of a stack, shown on the lowest.
    func fixStack(_ prKeys: [String], overrides: SettingsOverride = SettingsOverride()) {
        guard let runs = services?.runs, let anchor = prKeys.first else { return }
        selectedPR = anchor
        showPullRequests()
        detailTab = .terminal
        preparing.formUnion(prKeys)
        Task {
            defer {
                preparing.subtract(prKeys)
                runsRevision += 1
            }
            do {
                await host(try await runs.startFixStack(prKeys: prKeys, overrides: overrides))
            } catch is CancellationError {
            } catch {
                await fail("Couldn't start the Fix Stack session: \(error.localizedDescription)")
            }
        }
    }

    func startOnBranch(
        _ prKey: String, kind: SessionKind, overrides: SettingsOverride = SettingsOverride(), onto: RebaseOnto? = nil
    ) {
        guard let runs = services?.runs else { return }
        selectedPR = prKey
        showPullRequests()
        detailTab = .terminal
        preparing.insert(prKey)
        Task {
            defer {
                preparing.remove(prKey)
                runsRevision += 1
            }
            do {
                let launch = switch kind {
                case .fix: try await runs.startFix(prKey: prKey, overrides: overrides)
                case .fixStack: try await runs.startFixStack(prKeys: [prKey], overrides: overrides)
                case .rebase: try await runs.startRebase(prKey: prKey, overrides: overrides, onto: onto)
                case .split: try await runs.startSplit(prKey: prKey, overrides: overrides)
                case .blank, .review: try await runs.startBlank(prKey: prKey, overrides: overrides)
                }
                await host(launch)
            } catch let error as RunError where error.activeRunID != nil {
                sessionConflict = SessionConflict(prKey: prKey, start: .onBranch(kind, overrides, onto), activeRunID: error.activeRunID ?? "")
            } catch is CancellationError {
            } catch {
                let what = switch kind {
                case .fix, .fixStack: "fix session"
                case .rebase: "rebase session"
                case .split: "Split into Stack session"
                case .blank, .review: "session"
                }
                await fail("Couldn't start the \(what): \(error.localizedDescription)")
            }
        }
    }

    /// The PR's fix worktree, as it stands now.
    func fixWorktree(_ pr: PRRecord) async -> FixWorktreeState? {
        try? await services?.worktrees.fixState(pr.ref, headSha: pr.headSha, branch: pr.headRef)
    }

    /// Asks first, showing what would be lost.
    func askToDiscardFix(_ pr: PRRecord) {
        Task {
            guard let state = await fixWorktree(pr) else { return }
            discardingFix = FixDiscard(pr: pr, state: state)
        }
    }

    func discardFix(_ pr: PRRecord) {
        guard let worktrees = services?.worktrees, let runs = services?.runs else { return }
        Task {
            guard !hasSession(pr.key) else {
                await fail("A session is open on this pull request. End it before discarding the branch worktree.")
                return
            }
            do {
                // Asked again once the mirror is held, in case a session starts meanwhile.
                try await worktrees.removeFix(
                    pr.ref, headSha: pr.headSha, branch: pr.headRef, onlyIfSettled: false, unless: { await runs.busyPRs().contains(pr.key) }
                )
            } catch {
                await fail("Couldn't discard the branch worktree: \(error.localizedDescription)")
            }
            runsRevision += 1
        }
    }

    func continueInTerminal(runID: String, prKey: String) {
        guard let runs = services?.runs else { return }
        selectedPR = prKey
        showPullRequests()
        detailTab = .terminal
        preparing.insert(prKey)
        Task {
            defer { preparing.remove(prKey) }
            do {
                let launch = try await runs.resume(runID: runID)
                await host(launch)
                // A run of a Review Stack session continues in the terminal of the one it ran in.
                selectedPR = launch.prKey
            } catch {
                await fail("Couldn't continue the session: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Sessions on the branch, kept

    func branchSessions(prKey: String) async -> [BranchSessionRecord] {
        (try? await services?.state.branchSessions(prKey: prKey)) ?? []
    }

    func loadInterruptedSessions() async {
        guard let state = services?.state else { return }
        let running = Set(activeSessions.map(\.runID))
        interruptedSessions = ((try? await state.branchSessions(status: .interrupted)) ?? []).filter { !running.contains($0.id) }
    }

    /// Whether a kept session can be continued: the newest on its pull request, from a tool that gave it an id, while
    /// its pull request is open and nothing runs on it.
    func canContinue(_ session: BranchSessionRecord, newest: Bool) -> Bool {
        newest && session.sessionId != nil && session.status != .running && !hasSession(session.prKey)
            && overviews.first { $0.id == session.prKey }?.pr.state == .open
    }

    func continueBranchSession(_ session: BranchSessionRecord) {
        guard let runs = services?.runs else { return }
        selectedPR = session.prKey
        showPullRequests()
        detailTab = .terminal
        preparing.insert(session.prKey)
        stackFollowUps.removeAll { $0.id == session.id }
        Task {
            defer {
                preparing.remove(session.prKey)
                runsRevision += 1
            }
            do {
                await host(try await runs.resumeBranchSession(session.id))
            } catch let error as RunError where error.activeRunID != nil {
                await fail(error.localizedDescription)
            } catch {
                await fail("Couldn't continue the session: \(error.localizedDescription)")
            }
            await loadInterruptedSessions()
        }
    }

    /// Takes an interrupted session off the list. It stays among the pull request's sessions.
    func dismissInterrupted(_ session: BranchSessionRecord) {
        Task {
            try? await services?.state.endBranchSession(session.id, at: session.endedAt ?? Date(), exitStatus: nil)
            await loadInterruptedSessions()
            runsRevision += 1
        }
    }

    func endSession(_ prKey: String) {
        guard let session = activeSession(prKey) else { return }
        Task {
            await services?.runs.cancel(runID: session.runID)
            terminals.byPR[session.shownOn]?.end()
        }
    }

    /// Ends the current session and starts the one that was refused.
    func replaceSession(_ conflict: SessionConflict) {
        let prKey = conflict.prKey
        endSession(prKey)
        Task {
            for _ in 0..<150 where hasSession(prKey) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !hasSession(prKey) else {
                await fail("The earlier session hasn't ended yet. Try again in a moment.")
                return
            }
            terminals.close(prKey)
            switch conflict.start {
            case .review(let request): start(request)
            case .onBranch(let kind, let overrides, let onto): startOnBranch(prKey, kind: kind, overrides: overrides, onto: onto)
            }
        }
    }

    /// The next session to ask about, its PR having been closed or merged under it (SPEC §6).
    /// The window asks: a modal alert from here would hold up the poll that found it.
    var closedSession: ClosedSession? {
        // A pull request a Fix Stack session holds, closing, doesn't end the session fixing the others.
        for session in activeSessions where session.heldBy == nil && !answeredAboutClosed.contains(session.runID) {
            guard let pr = overviews.first(where: { $0.id == session.prKey })?.pr, pr.state != .open else { continue }
            return ClosedSession(
                runID: session.runID, prKey: session.prKey,
                title: "\(pr.repo)#\(pr.number) was \(pr.state == .merged ? "merged" : "closed")", kind: session.kind
            )
        }
        return nil
    }

    func answer(_ closed: ClosedSession, ending: Bool) {
        answeredAboutClosed.insert(closed.runID)
        if ending { endSession(closed.prKey) }
    }

    /// Ends every session, for quitting. Returns once they have gone or the patience runs out.
    func endAllSessions() async {
        guard let runs = services?.runs else { return }
        let grace = Duration.seconds(3)
        let headless = await runs.cancelAll(grace: grace)
        let interactive = terminals.running.compactMap { $0.end(grace: grace) }
        // The app mustn't go while anything an agent started might still be running.
        for ending in headless + interactive { await ending.value }
        for _ in 0..<60 {
            if terminals.running.isEmpty, await runs.openSessions().isEmpty { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // MARK: Runs

    func runs(prKey: String) async -> [RunRecord] {
        (try? await services?.state.runs(prKey: prKey)) ?? []
    }

    func deleteRun(_ run: RunRecord) {
        Task {
            var problem: String?
            do {
                try await services?.runs.delete(runID: run.id)
            } catch {
                problem = error.localizedDescription
            }
            // The record goes before the worktree does, so a failure can still leave the run deleted.
            let remains = (try? await services?.state.run(run.id)) != nil
            if !remains {
                findings[run.id] = nil
                headlessOutput[run.id] = nil
                posts[run.id] = nil
                dismissedFindingsBanners[run.id] = nil
                if let terminal = terminals.byPR[run.prKey], terminal.runID == run.id, !terminal.isRunning {
                    terminals.close(run.prKey)
                }
            }
            if let problem { await fail(remains ? "Couldn't delete the run: \(problem)" : problem) }
        }
    }

    func cancelRun(_ run: RunRecord) {
        // Asked of the session: a headless run continued in a terminal is in one too.
        if activeSession(run.prKey)?.mode == .interactive {
            endSession(run.prKey)
        } else {
            Task { await services?.runs.cancel(runID: run.id) }
        }
    }

    /// What a review of this PR would be told, from what the last poll saw of it.
    func briefing(
        prKey: String, harness: Harness, settings: ResolvedSettings, excluded: Set<String> = [], stackAware: Bool? = nil,
        brief: Bool? = nil
    ) async -> ReviewBriefing? {
        guard let services, let overview = overviews.first(where: { $0.id == prKey }) else { return nil }
        let pr = overview.pr
        let globs = repository(for: pr)?.instructionExcludes ?? []
        let aware = stackAware ?? repository(for: pr)?.stackAware ?? true
        let runs = (try? await services.state.runs(prKey: prKey)) ?? []
        let waiting = Autopilot.waitingReplies(
            record: pr, tracked: overview.trackedThreads, runs: runs, viewer: overview.viewer, limit: overview.talkToAuthorAfter
        ).count
        return await BriefingBuilder.make(
            pr: pr, harness: harness, settings: settings, config: config, paths: paths, mirrors: services.mirrors,
            listedModels: detectedAgents[settings.agent.value]?.capabilities.models ?? [],
            excluding: .init(paths: excluded, globs: globs), stack: aware ? stackRequest(for: pr)?.preview : nil, brief: brief,
            waitingReplies: waiting
        )
    }

    /// The stack a review of the pull request would be told about, as the last poll saw it.
    func stackRequest(for pr: PRRecord) -> StackRequest? {
        StackRequest.make(for: pr, among: overviews.map(\.pr))
    }

    /// The briefing for a review started with no changes to the defaults.
    func defaultBriefing(prKey: String) async -> ReviewBriefing? {
        guard let pr = overviews.first(where: { $0.id == prKey })?.pr,
              let repository = config.repositories.first(where: { RepoRef($0).key == pr.repoKey }),
              let harness = library.entries.compactMap(\.harness).first(where: { $0.id == config.defaultHarness(for: repository) })
        else { return nil }
        let settings = SettingsResolver.resolve(
            config: config, harness: harness.defaults.override, repository: repository.agentOverrides, run: SettingsOverride()
        )
        return await briefing(prKey: prKey, harness: harness, settings: settings)
    }

    /// Whether the harness a run used has been edited since.
    func harnessChanged(since run: RunRecord) -> Bool {
        guard !run.harnessSha.isEmpty, let current = try? HarnessStore(paths: paths).sha256(of: run.harnessId) else { return false }
        return current != run.harnessSha
    }

    /// What a finished run was given, as saved with it.
    func runRecord(_ run: RunRecord) -> (launch: LaunchRecord?, instructions: InstructionsRecord?) {
        guard let directory = runDirectory(run) else { return (nil, nil) }
        let artifacts = RunArtifacts(directory)
        return (artifacts.launch, artifacts.instructions)
    }

    func runDirectory(_ run: RunRecord) -> URL? {
        guard let ref = overviews.first(where: { $0.id == run.prKey })?.pr.ref else { return nil }
        return paths.runDirectory(for: ref, runID: run.id)
    }

    func loadFindings(runID: String) async {
        guard findings[runID] == nil, let snapshot = await services?.runs.findings(runID: runID) else { return }
        findings[runID] = snapshot
        await restoreKept(runID: runID)
    }
}

/// What discarding a branch worktree would cost, in a sentence or two.
enum FixDiscardText {
    static func message(_ state: FixWorktreeState) -> String {
        func count(_ n: Int, _ noun: String) -> String { n == 1 ? "1 \(noun)" : "\(n) \(noun)s" }
        var held: [String] = []
        if !state.uncommitted.isEmpty { held.append(count(state.uncommitted.count, "file") + " with changes not committed") }
        switch state.unpushed {
        case nil: held.append("perhaps commits that aren't pushed (PR Patrol can't tell)")
        case 0?: break
        case let commits?: held.append((commits == 1 ? "1 commit" : "\(commits) commits") + " not pushed")
        }
        guard !held.isEmpty else { return "Everything in it is committed and pushed, so nothing is lost." }
        return "It holds \(held.joined(separator: " and ")). Changes not committed are lost. Commits not pushed are kept in "
            + "PR Patrol's copy of the repository, under refs/prpatrol/kept."
    }
}
