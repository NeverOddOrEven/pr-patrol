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
    /// What GitHub last said about the user's pending review on a pull request that is due, for `standing`: the app
    /// reads that at every reload, which mustn't wait on GitHub each time.
    private var pendingReviewAnswers: [String: (asked: Date, pending: Bool)] = [:]
    static let pendingReviewFreshness: TimeInterval = 60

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

    /// What the rule works from: the pull requests of the repositories it covers, with which have a session.
    private func input(
        _ config: Config, repositories: [RepositoryConfig], waive: Autopilot.Waivers = [],
        kinds: Set<Autopilot.Kind> = [.review, .recheck, .followUp]
    ) async -> Autopilot.Input? {
        guard !repositories.isEmpty,
              var pulls = try? await state.autopilotPullRequests(
                  repoKeys: Set(repositories.map { RepoRef($0).key }), replyLimit: { config.talkToAuthorAfter(forRepositoryKey: $0) }
              )
        else { return nil }
        let busy = await starter.busyPRs()
        for index in pulls.indices { pulls[index].hasSession = busy.contains(pulls[index].record.key) }
        return Autopilot.Input(config: config, now: now(), pullRequests: pulls, waive: waive, kinds: kinds)
    }

    private func startCandidates(into report: inout Report) async {
        let config = await config.current.config
        guard let input = await input(config, repositories: config.repositories.filter { config.autopilot(for: $0).enabled }) else { return }
        let at = input.now
        let candidates = Autopilot.candidates(input)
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
    /// is, so that what it finds posts as soon as it validates; the gate holds it where it is on (SPEC §8.1). A follow-up
    /// is the Re-check harness as a re-check is, since it reads the same threads and answers the replies in them.
    static func request(for candidate: Autopilot.Candidate, settings: EffectiveAutopilot, trigger: RunTrigger = .autopilot) -> RunRequest {
        var overrides = SettingsOverride()
        overrides.agent = settings.agent
        overrides.mode = .headless
        overrides.postMode = .comment
        return RunRequest(
            prKey: candidate.prKey, harnessID: candidate.kind == .review ? settings.harness : HarnessTemplate.recheckID,
            overrides: overrides, attended: false, trigger: trigger
        )
    }

    // MARK: Sweep

    /// The pull requests a sweep would review now (SPEC §11): those the rule picks in every watched repository, whether
    /// or not autopilot is on there, ignoring the settle time and the daily limit. Reviews only: a sweep makes the first
    /// review of what has none.
    public func sweepCandidates() async -> [Autopilot.Candidate] {
        let config = await config.current.config
        guard let input = await input(config, repositories: config.repositories.filter(\.enabled), waive: .sweep, kinds: [.review])
        else { return [] }
        return Autopilot.candidates(input)
    }

    /// Starts a sweep's reviews, headless, through the path autopilot's take, each with its repository's autopilot
    /// harness, agent and permissions or the global ones. Of the pull requests given, only those that are still candidates
    /// start: a poll may have changed one since the sheet was shown.
    @discardableResult
    public func sweep(_ chosen: [String]? = nil) async -> Report {
        var report = Report()
        let config = await config.current.config
        let allowed = Set(chosen ?? [])
        for candidate in await sweepCandidates() where chosen == nil || allowed.contains(candidate.prKey) {
            if await hasPendingReview(candidate.prKey) {
                report.heldByPendingReview.append(candidate.prKey)
                continue
            }
            guard let settings = config.autopilot(forRepositoryKey: candidate.repoKey) else { continue }
            do {
                let start = try await starter.start(Self.request(for: candidate, settings: settings, trigger: .sweep))
                report.started.append(Started(prKey: candidate.prKey, runID: start.runID, kind: candidate.kind, trigger: .sweep))
            } catch {
                report.failures[candidate.prKey] = error.localizedDescription
            }
        }
        return report
    }

    /// How many pull requests turning autopilot on for a repository would review at once: its settled backlog, which the
    /// rule then makes candidates together (SPEC §7.4). The daily limit, if there is one, spreads them over days.
    public func backlog(inRepository key: String) async -> Int {
        var config = await config.current.config
        guard let index = config.repositories.firstIndex(where: { RepoRef($0).key == key }) else { return 0 }
        config.repositories[index].autopilot.enabled = true
        guard let input = await input(config, repositories: [config.repositories[index]]) else { return 0 }
        return Autopilot.candidates(input).count
    }

    // MARK: What it is doing

    /// What the Autopilot list shows besides the runs: what waits for its settle time, and what is past it and why it
    /// hasn't started.
    public struct Standing: Equatable, Sendable {
        public struct Waiting: Equatable, Sendable, Identifiable {
            public var prKey: String
            public var repoKey: String
            public var kind: Autopilot.Kind
            /// When its content will have settled.
            public var settlesAt: Date
            public var id: String { prKey }
        }

        /// Candidates but for the settle time, soonest first.
        public var upNext: [Waiting] = []
        /// Past its settle time and not started: the daily limit, or the user's pending review.
        public var due: [Autopilot.Candidate] = []
        public var dueByLimit: [String] = []
        public var dueByPendingReview: [String] = []
        /// How many automatic reviews started today, and the limit.
        public var startedToday = 0
        public var dailyLimit: Int?

        public init(dailyLimit: Int? = nil) { self.dailyLimit = dailyLimit }

        /// Why a pull request that has settled isn't being reviewed yet, for the Autopilot entry.
        /// - Parameters:
        ///   - pollingPaused: The Mac is locked, inactive or asleep.
        ///   - placesInUse: Headless runs holding a place, whoever started them: the user's own take places too.
        ///   - places: How many a run can hold at once (`review.maxConcurrent`).
        ///   - ahead: Runs waiting for a place.
        public func whyNotStarted(_ prKey: String, pollingPaused: Bool, placesInUse: Int, places: Int, ahead: Int) -> String {
            if dueByLimit.contains(prKey) {
                return "The daily limit is reached: \(startedToday) of \(dailyLimit ?? 0) started today."
            }
            if dueByPendingReview.contains(prKey) { return "Waiting for your pending review on it." }
            if pollingPaused { return "Polling is paused while the Mac is locked, inactive or asleep." }
            if placesInUse >= places {
                return "No free place: \(ahead == 0 ? "all \(places) are in use" : "\(ahead) \(ahead == 1 ? "review is" : "reviews are") ahead")."
            }
            return "Starts after the next poll."
        }
    }

    public func standing() async -> Standing {
        let config = await config.current.config
        var standing = Standing(dailyLimit: config.autopilot.dailyLimit)
        guard let input = await input(config, repositories: config.repositories.filter { config.autopilot(for: $0).enabled }) else {
            return standing
        }
        standing.startedToday = await startedToday(at: input.now)
        standing.upNext = Autopilot.upNext(input).map { Standing.Waiting(prKey: $0.prKey, repoKey: $0.repoKey, kind: $0.kind, settlesAt: $0.settlesAt) }
        standing.due = Autopilot.candidates(input)
        let due = Set(standing.due.map(\.prKey))
        pendingReviewAnswers = pendingReviewAnswers.filter { due.contains($0.key) }
        for candidate in standing.due {
            if let limit = standing.dailyLimit, standing.startedToday >= limit {
                standing.dueByLimit.append(candidate.prKey)
            } else if await recentPendingReview(candidate.prKey, at: input.now) {
                standing.dueByPendingReview.append(candidate.prKey)
            }
        }
        return standing
    }

    private func recentPendingReview(_ prKey: String, at date: Date) async -> Bool {
        if let known = pendingReviewAnswers[prKey], date.timeIntervalSince(known.asked) < Self.pendingReviewFreshness {
            return known.pending
        }
        let pending = await hasPendingReview(prKey)
        pendingReviewAnswers[prKey] = (date, pending)
        return pending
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
