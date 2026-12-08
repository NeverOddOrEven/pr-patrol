import PRPatrolCore

/// What would be typed into a session to get its findings file fixed, shown before it is.
struct FixItRequest: Identifiable {
    var runID: String
    var prKey: String
    var text: String
    var file = AgentFile.findings
    var id: String { runID }
}

/// Pull requests picked for a batch review.
struct BatchRequest: Identifiable {
    var prKeys: [String]
    /// For Review Stack: whether each of `prKeys` is chosen to start with, and what to say beside it. A batch of
    /// selected pull requests reviews them all.
    var choices: [StackPlan.Choice] = []
    /// For Review Stack: the stack's other members, and why each isn't reviewed.
    var skipped: [StackPlan.Skipped] = []
    var isStack = false
    var id: String { prKeys.joined(separator: ",") }
}

/// The members of a stack offered to Fix Stack.
struct StackFixRequest: Identifiable {
    var plan: StackPlan
    var id: String { plan.choices.map(\.key).joined(separator: ",") }
}

extension AppModel {
    /// The end of what a run wrote to its error output and its transcript, with secrets removed.
    func runLogs(_ run: RunRecord) -> (errors: String?, transcript: String?) {
        guard let directory = runDirectory(run) else { return (nil, nil) }
        let artifacts = RunArtifacts(directory)
        return (
            LogTail.read(artifacts.errorOutput, redactor: Redactor()),
            LogTail.read(artifacts.transcript, redactor: Redactor())
        )
    }

    /// Fills Run Options in from a run, so a failed review can be changed and tried again.
    func retryWithOptions(_ run: RunRecord) {
        showMainWindow?()
        runOptions = RunOptionsRequest(prKey: run.prKey, seed: RunRequest(repeating: run))
    }

    /// Shows what would be sent to the agent. Nothing is typed until it is confirmed.
    func askToFix(_ snapshot: FindingsSnapshot) {
        guard let problem = snapshot.problem else { return }
        fixItRequest = FixItRequest(runID: snapshot.runID, prKey: snapshot.prKey, text: FixRequest.message(problem: problem))
    }

    func askToFix(_ snapshot: BriefSnapshot) {
        guard let problem = snapshot.problem else { return }
        fixItRequest = FixItRequest(
            runID: snapshot.runID, prKey: snapshot.prKey, text: FixRequest.message(problem: problem, file: .brief), file: .brief
        )
    }

    func hasLiveSession(runID: String) -> Bool {
        terminals.byPR.values.contains { $0.runID == runID && $0.isRunning }
    }

    /// Types the confirmed text into the run's own session.
    func sendFix(_ request: FixItRequest) {
        guard let session = terminals.byPR[request.prKey], session.runID == request.runID, session.isRunning else {
            Task { await fail("That session has ended. Continue it in a terminal first.") }
            return
        }
        session.type(line: request.text)
        detailTab = .terminal
    }

    /// Looks for a pending review of mine after a review has started, and never holds the start up.
    func checkPendingReview(_ prKey: String) {
        Task {
            let pending = await services?.posting.hasPendingReview(prKey: prKey) ?? false
            if pending { pendingReviewWarnings.insert(prKey) } else { pendingReviewWarnings.remove(prKey) }
        }
    }

    func toggleSelected(_ keys: Set<String>) {
        multiSelection = keys.count > 1 ? keys : []
    }

    /// The selected pull requests that a review can be started on.
    var batchCandidates: [PROverview] {
        overviews.filter { multiSelection.contains($0.id) && $0.pr.state == .open && repository(for: $0.pr) != nil }
    }

    func repository(for pr: PRRecord) -> RepositoryConfig? {
        config.repositories.first { RepoRef($0).key == pr.repoKey }
    }

    func showBatch() {
        let keys = batchCandidates.map(\.id)
        guard keys.count > 1 else { return }
        showMainWindow?()
        batchRequest = BatchRequest(prKeys: keys)
    }

    /// Offers a review of each eligible pull request in a stack, the approved ones not chosen to start with, saying
    /// which are left out and why.
    func showStackReview(_ stack: PRStack) {
        let plan = stack.reviewPlan(among: overviews)
        guard !plan.choices.isEmpty else {
            Task { await fail("No pull request in this stack is eligible for review.") }
            return
        }
        showMainWindow?()
        batchRequest = BatchRequest(prKeys: plan.choices.map(\.key), choices: plan.choices, skipped: plan.skipped, isStack: true)
    }

    /// Starts each in the background. A pull request that already has a session is left alone.
    func reviewBatch(_ batch: BatchReview) {
        guard let runs = services?.runs else { return }
        selectedPR = nil
        detailTab = .terminal
        Task {
            var skipped = 0
            var failed: String?
            for request in batch.requests {
                preparing.insert(request.prKey)
                defer { preparing.remove(request.prKey) }
                do {
                    _ = try await runs.start(request)
                    checkPendingReview(request.prKey)
                } catch let error as RunError where error.activeRunID != nil {
                    skipped += 1
                } catch is CancellationError {
                    return
                } catch {
                    failed = error.localizedDescription
                }
            }
            multiSelection = []
            sidebar = .sessions
            if skipped > 0 || failed != nil {
                let note = [skipped > 0 ? "\(skipped) already had a session and were left alone." : nil, failed.map { "A review couldn't start: \($0)" }]
                await fail(note.compactMap { $0 }.joined(separator: " "))
            }
        }
    }

    func cancelQueued(_ run: QueuedRun) {
        Task { await services?.runs.cancel(runID: run.runID) }
    }
}
