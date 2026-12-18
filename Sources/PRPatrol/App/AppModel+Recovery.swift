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
        runOptions = RunOptionsRequest(prKey: run.prKey, seed: RunRequest(repeating: run), retrying: run.trigger)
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

    /// Queues each for a terminal of its own, and starts as many as `maxConcurrent` allows. A pull request that already
    /// has a session or a review waiting is left alone.
    func reviewBatch(_ batch: BatchReview) {
        selectedPR = nil
        detailTab = .terminal
        var skipped = 0
        for request in batch.requests {
            if hasSession(request.prKey) || preparing.contains(request.prKey) || isQueued(request.prKey) {
                skipped += 1
            } else {
                reviewQueue.append(request)
            }
        }
        persistQueue()
        multiSelection = []
        sidebar = .sessions
        if skipped > 0 {
            Task { await fail(skipped == 1 ? "1 already had a session and was left alone." : "\(skipped) already had a session and were left alone.") }
        }
        startQueuedReviews()
    }

    /// Starts waiting reviews while fewer than `maxConcurrent` reviews are open in a terminal or on their way to one.
    /// Each opens in its own tab without taking the window away from what is on screen.
    func startQueuedReviews() {
        guard let runs = services?.runs else { return }
        var open = Set(activeSessions.filter { $0.kind == .review && $0.heldBy == nil }.map(\.prKey)).union(startingQueued)
        let before = reviewQueue.count
        defer { if reviewQueue.count != before { persistQueue() } }
        while open.count < config.review.maxConcurrent, !reviewQueue.isEmpty {
            let request = reviewQueue.removeFirst()
            guard !hasSession(request.prKey), !preparing.contains(request.prKey) else { continue }
            open.insert(request.prKey)
            startingQueued.insert(request.prKey)
            startingRequests.append(request)
            preparing.insert(request.prKey)
            Task {
                defer {
                    preparing.remove(request.prKey)
                    startingQueued.remove(request.prKey)
                    startingRequests.removeAll { $0.prKey == request.prKey }
                    persistQueue()
                    startQueuedReviews()
                }
                do {
                    if case .terminal(let launch) = try await runs.start(request) { await host(launch) }
                    checkPendingReview(request.prKey)
                } catch let error as RunError where error.activeRunID != nil {
                } catch is CancellationError {
                } catch {
                    let name = overviews.first { $0.id == request.prKey }.map { "\($0.pr.repo)#\($0.pr.number)" } ?? "a pull request"
                    await fail("Couldn't start the review of \(name): \(error.localizedDescription)")
                }
            }
        }
    }

    func cancelQueuedReview(_ prKey: String) {
        reviewQueue.removeAll { $0.prKey == prKey }
        pausedQueue.removeAll { $0.prKey == prKey }
        persistQueue()
    }

    var isQueueKept: Bool { !reviewQueue.isEmpty || !pausedQueue.isEmpty }

    func isQueued(_ prKey: String) -> Bool {
        reviewQueue.contains { $0.prKey == prKey } || pausedQueue.contains { $0.prKey == prKey }
    }

    /// Keeps the queue, paused and waiting both, as it is now. Saves go one after another so the last change wins.
    func persistQueue() {
        guard let state = services?.state else { return }
        let snapshot = pausedQueue + startingRequests + reviewQueue
        let previous = queueSaving
        queueSaving = Task {
            await previous?.value
            try? await state.saveReviewQueue(snapshot)
        }
    }

    /// Picks up the reviews that were waiting when PR Patrol last quit, paused.
    func restoreQueue() async {
        guard let state = services?.state, let saved = try? await state.reviewQueue() else { return }
        let waiting = saved.filter { request in !reviewQueue.contains { $0.prKey == request.prKey } }
        guard !waiting.isEmpty else { return }
        pausedQueue = waiting
    }

    /// Lets the reviews from before the quit take their turn, leaving out any whose pull request is closed or already
    /// has a session.
    func resumeQueue() {
        let resumed = pausedQueue
        pausedQueue = []
        var dropped = 0
        for request in resumed {
            let open = overviews.first { $0.id == request.prKey }?.pr.state == .open
            if open, !hasSession(request.prKey), !preparing.contains(request.prKey), !reviewQueue.contains(where: { $0.prKey == request.prKey }) {
                reviewQueue.append(request)
            } else {
                dropped += 1
            }
        }
        persistQueue()
        if dropped > 0 {
            Task { await fail(dropped == 1 ? "1 review was left out: its pull request is closed or already has a session." : "\(dropped) reviews were left out: their pull requests are closed or already have a session.") }
        }
        startQueuedReviews()
    }

    func discardQueue() {
        pausedQueue = []
        persistQueue()
    }

    func cancelQueued(_ run: QueuedRun) {
        Task { await services?.runs.cancel(runID: run.runID) }
    }
}
