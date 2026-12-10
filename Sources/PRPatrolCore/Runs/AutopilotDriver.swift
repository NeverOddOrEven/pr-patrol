import Foundation

/// What Queue Autopilot needs of the run engine: to start a run, and to say which pull requests have a session.
public protocol RunStarting: Sendable {
    func start(_ request: RunRequest) async throws -> RunStart
    func busyPRs() async -> Set<String>
}

extension RunCoordinator: RunStarting {}

/// Starts automatic reviews after each poll, and puts back the ones a quit found waiting (SPEC §7.4). The policy is
/// `Autopilot`'s and is pure; this only gathers what it needs from the database, applies the daily limit, and starts runs
/// through the same path as any headless review. The run engine starts nothing itself.
///
/// Nothing here lives only in memory that a quit would lose: what is a candidate, what has run today and what waits to
/// be put back are all worked out from the database.
public actor AutopilotDriver {
    public struct Started: Equatable, Sendable {
        public var prKey: String
        public var runID: String
        public var kind: Autopilot.Kind
        public var trigger: RunTrigger
    }

    public struct Report: Equatable, Sendable {
        /// The runs started, in order.
        public var started: [Started] = []
        /// Candidates the daily limit left for the next poll.
        public var heldByLimit: [Autopilot.Candidate] = []
        /// Candidates the user's own pending review stopped.
        public var heldByPendingReview: [String] = []
        /// Starts that failed before a run existed, with why. A run that failed after it existed shows as a failed run.
        public var failures: [String: String] = [:]
        /// Waiting runs a quit interrupted that were started again, by their pull request.
        public var putBack: [Started] = []
    }

    /// A run a quit interrupted is put back only if it was interrupted within this long. Later than that the pull
    /// request has probably moved on, and the candidate rule finds it again anyway.
    public static let putBackWindow: TimeInterval = 24 * 3600

    private let state: StateStore
    private let config: ConfigStore
    private let starter: any RunStarting
    private let hasPendingReview: @Sendable (String) async -> Bool
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private var putBackDone = false
    private var working = false
    private var again = false

    public init(
        state: StateStore, config: ConfigStore, starter: any RunStarting,
        hasPendingReview: @escaping @Sendable (String) async -> Bool = { _ in false },
        calendar: Calendar = .current, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.state = state
        self.config = config
        self.starter = starter
        self.hasPendingReview = hasPendingReview
        self.calendar = calendar
        self.now = now
    }

    /// Works out candidates and starts them. Called at the end of every poll, so it never runs while polling is paused:
    /// a locked screen, then, starts nothing (SPEC §5, §9). The first call puts back what a quit left waiting, before
    /// any candidate is worked out.
    @discardableResult
    public func afterPoll() async -> Report {
        var report = Report()
        // A second call while one is still starting runs is folded into it.
        guard !working else {
            again = true
            return report
        }
        working = true
        defer { working = false }
        repeat {
            again = false
            if !putBackDone {
                putBackDone = true
                report.putBack = await putBack()
            }
            await startCandidates(into: &report)
        } while again
        return report
    }

    // MARK: Candidates

    private func startCandidates(into report: inout Report) async {
        let config = await config.current.config
        let enabled = config.repositories.filter { config.autopilot(for: $0).enabled }
        guard !enabled.isEmpty else { return }
        guard var pulls = try? await state.autopilotPullRequests(repoKeys: Set(enabled.map { RepoRef($0).key })) else { return }
        let busy = await starter.busyPRs()
        for index in pulls.indices { pulls[index].hasSession = busy.contains(pulls[index].record.key) }
        let at = now()
        let candidates = Autopilot.candidates(Autopilot.Input(config: config, now: at, pullRequests: pulls))
        guard !candidates.isEmpty else { return }

        let limit = config.autopilot.dailyLimit
        var startedToday = await startedToday(at: at)
        for candidate in candidates {
            if let limit, startedToday >= limit {
                report.heldByLimit.append(candidate)
                continue
            }
            // Asked of GitHub only for one that would otherwise start. The pull request stays a candidate at the next poll.
            if await hasPendingReview(candidate.prKey) {
                report.heldByPendingReview.append(candidate.prKey)
                continue
            }
            guard let settings = config.autopilot(forRepositoryKey: candidate.repoKey) else { continue }
            do {
                let start = try await starter.start(Self.request(for: candidate, settings: settings))
                report.started.append(Started(prKey: candidate.prKey, runID: start.runID, kind: candidate.kind, trigger: .autopilot))
                startedToday += 1
            } catch {
                report.failures[candidate.prKey] = error.localizedDescription
            }
        }
    }

    /// The run for a candidate. Always headless and unattended, and in `comment` post mode whatever the repository's own
    /// is, so that what it finds posts as soon as it validates; the gate holds it where it is on (SPEC §8.1).
    static func request(for candidate: Autopilot.Candidate, settings: EffectiveAutopilot) -> RunRequest {
        var overrides = SettingsOverride()
        overrides.agent = settings.agent
        overrides.mode = .headless
        overrides.postMode = .comment
        return RunRequest(
            prKey: candidate.prKey, harnessID: candidate.kind == .recheck ? HarnessTemplate.recheckID : settings.harness,
            overrides: overrides, attended: false, trigger: .autopilot
        )
    }

    private func startedToday(at date: Date) async -> Int {
        let runs = (try? await state.runs(startedSince: calendar.startOfDay(for: date))) ?? []
        return Autopilot.startedToday(runs, now: date, calendar: calendar)
    }

    // MARK: Putting runs back

    /// Starts again the headless runs that a quit found waiting for a place or being prepared: the user's first, then
    /// a sweep's, then autopilot's, each in the order they were started, before the first candidates are worked out.
    /// Autopilot's don't pass the daily limit. A run that was running isn't among them. Of several for one pull request
    /// only the newest is started, and each of them is marked as replaced, so that none comes back twice.
    func putBack() async -> [Started] {
        let at = now()
        guard let runs = try? await state.runsToPutBack(endedSince: at.addingTimeInterval(-Self.putBackWindow)), !runs.isEmpty else {
            return []
        }
        var newest: [String: [RunRecord]] = [:]
        for run in runs { newest[run.prKey, default: []].append(run) }
        let order = newest.values.compactMap(\.last).sorted {
            ($0.trigger.priority, $0.startedAt, $0.id) < ($1.trigger.priority, $1.startedAt, $1.id)
        }
        let limit = await config.current.config.autopilot.dailyLimit
        var startedToday = await startedToday(at: at)
        var put: [Started] = []
        for run in order {
            if run.trigger == .autopilot, let limit, startedToday >= limit { continue }
            guard let start = try? await starter.start(RunRequest(puttingBack: run)) else { continue }
            put.append(Started(
                prKey: run.prKey, runID: start.runID, kind: run.harnessId == HarnessTemplate.recheckID ? .recheck : .review,
                trigger: run.trigger
            ))
            if run.trigger == .autopilot { startedToday += 1 }
            try? await state.markReplaced((newest[run.prKey] ?? []).map(\.id), by: start.runID)
        }
        return put
    }
}
