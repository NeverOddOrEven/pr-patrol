import Foundation

/// Reasons not to poll. Any one of them is enough.
public enum PollInhibitor: String, Sendable, Hashable {
    case screenLocked, sessionInactive, asleep
}

public struct PollStatus: Equatable, Sendable {
    public var lastPoll: Date?
    public var nextPoll: Date?
    public var isPolling = false
    /// The repositories the poll under way is limited to, by key. Nil while every repository is polled, or none is.
    public var scope: Set<String>?
    public var inhibitors: Set<PollInhibitor> = []

    public init() {}
}

public struct PollOutcome: Sendable {
    public var failed: Bool
    public var rateLimit: RateLimit?
    /// Repositories, by key, that were changed from here and couldn't be read back, to poll again shortly.
    public var retry: Set<String>

    public init(failed: Bool, rateLimit: RateLimit? = nil, retry: Set<String> = []) {
        self.failed = failed
        self.rateLimit = rateLimit
        self.retry = retry
    }
}

public enum PollSchedule {
    static let lowBudget = 200

    /// When the next poll is due. A date in the past means now, which is also the catch-up rule
    /// after an unlock: poll at once if an interval has passed, otherwise keep the schedule.
    public static func next(
        lastPoll: Date?, interval: TimeInterval, failures: Int, rateLimit: RateLimit?,
        now: Date, jitter: Double
    ) -> Date {
        guard let lastPoll else { return now }
        var delay = interval
        if failures > 0 {
            // Back off, but never beyond four intervals.
            delay = interval * min(pow(2, Double(failures - 1)), 4) * (1 + jitter * 0.2)
        }
        var due = lastPoll.addingTimeInterval(delay)
        if let rateLimit, rateLimit.remaining < lowBudget, rateLimit.resetAt > due {
            due = rateLimit.resetAt.addingTimeInterval(jitter * 30)
        }
        return due
    }

    /// How long to wait before reading a repository back again, by how many reads in a row have failed: five seconds,
    /// then three times longer each time, up to five minutes.
    public static func retryDelay(attempt: Int) -> TimeInterval {
        min(5 * pow(3, Double(max(attempt, 1) - 1)), 300)
    }
}

/// What one poll covers.
public enum PollScope: Equatable, Sendable {
    case all
    /// Only these repositories, by key.
    case repositories(Set<String>)

    /// Nil for every repository.
    public var keys: Set<String>? {
        if case .repositories(let keys) = self { keys } else { nil }
    }

    func merged(with other: PollScope?) -> PollScope {
        guard let other else { return self }
        return switch (self, other) {
        case (.repositories(let mine), .repositories(let theirs)): .repositories(mine.union(theirs))
        default: .all
        }
    }
}

public actor PollScheduler {
    private let interval: @Sendable () async -> TimeInterval
    private let poll: @Sendable (PollScope) async -> PollOutcome
    private let now: @Sendable () -> Date
    private let retryDelay: @Sendable (Int) -> TimeInterval
    private var status = PollStatus()
    private var failures = 0
    private var rateLimit: RateLimit?
    private var timer: Task<Void, Never>?
    private var started = false
    /// Asked for while a poll was under way, or, for a scoped one, while polling was inhibited.
    private var requested: PollScope?
    /// Repositories whose last poll asked for another, which is on its way.
    private var retryKeys: Set<String> = []
    private var retries = 0
    private var retryTimer: Task<Void, Never>?
    private var subscribers: [UUID: AsyncStream<PollStatus>.Continuation] = [:]

    public init(
        interval: @escaping @Sendable () async -> TimeInterval,
        poll: @escaping @Sendable (PollScope) async -> PollOutcome,
        now: @escaping @Sendable () -> Date = { Date() },
        retryDelay: @escaping @Sendable (Int) -> TimeInterval = PollSchedule.retryDelay
    ) {
        self.interval = interval
        self.poll = poll
        self.now = now
        self.retryDelay = retryDelay
    }

    public var current: PollStatus { status }

    public func states() -> AsyncStream<PollStatus> {
        let (stream, continuation) = AsyncStream.makeStream(of: PollStatus.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        continuation.yield(status)
        return stream
    }

    public func start() async {
        started = true
        await reschedule()
    }

    public func stop() {
        started = false
        timer?.cancel()
        timer = nil
        retryTimer?.cancel()
        retryTimer = nil
        retryKeys = []
        retries = 0
        for continuation in subscribers.values { continuation.finish() }
        subscribers = [:]
    }

    public func set(_ inhibitor: PollInhibitor, active: Bool) async {
        let changed = active ? status.inhibitors.insert(inhibitor).inserted : status.inhibitors.remove(inhibitor) != nil
        guard changed else { return }
        if started, status.inhibitors.isEmpty, !status.isPolling, let requested {
            await fire(requested)
            return
        }
        await reschedule()
    }

    /// A poll of every repository, on demand. Refused while polling is inhibited.
    public func pollNow() async {
        guard status.inhibitors.isEmpty else { return }
        await request(.all)
    }

    /// Polls these repositories soon, to show what was just changed on GitHub. The schedule of full polls stays as it
    /// was. Asked for while polling is inhibited, it waits until polling resumes rather than being dropped.
    public func pollNow(repositories keys: Set<String>) async {
        guard !keys.isEmpty else { return }
        guard started, status.inhibitors.isEmpty else {
            requested = PollScope.repositories(keys).merged(with: requested)
            return
        }
        await request(.repositories(keys))
    }

    private func request(_ scope: PollScope) async {
        if status.isPolling {
            // The poll under way may have read these repositories before the change, so they are read again after it.
            requested = scope.merged(with: requested)
        } else {
            await fire(scope)
        }
    }

    /// Call after the interval changes.
    public func reschedule() async {
        timer?.cancel()
        timer = nil
        guard started, status.inhibitors.isEmpty else {
            status.nextPoll = nil
            publish()
            return
        }
        guard !status.isPolling else { return }
        let seconds = await interval()
        // The await above may have let something else change the picture.
        guard started, status.inhibitors.isEmpty, !status.isPolling else { return }
        timer?.cancel()
        let current = now()
        let due = PollSchedule.next(
            lastPoll: status.lastPoll, interval: seconds, failures: failures, rateLimit: rateLimit,
            now: current, jitter: Double.random(in: 0...1)
        )
        status.nextPoll = max(due, current)
        publish()
        let wait = max(0, due.timeIntervalSince(current))
        timer = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(wait), tolerance: .seconds(min(wait * 0.1, 30)))
            } catch {
                return
            }
            await self?.timerFired()
        }
    }

    private func timerFired() async {
        guard !Task.isCancelled, started, status.inhibitors.isEmpty, !status.isPolling else { return }
        // Detached from this timer task, which rescheduling cancels.
        Task { await self.fire(.all) }
    }

    private func fire(_ first: PollScope) async {
        guard !status.isPolling else { return }
        status.isPolling = true
        status.nextPoll = nil
        var scope: PollScope? = first.merged(with: requested)
        while let current = scope {
            requested = nil
            status.scope = current.keys
            publish()
            let outcome = await poll(current)
            if current == .all {
                failures = outcome.failed ? failures + 1 : 0
                rateLimit = outcome.rateLimit
                status.lastPoll = now()
            } else if let limit = outcome.rateLimit {
                rateLimit = limit
            }
            scheduleRetry(of: outcome.retry, after: current)
            scope = status.inhibitors.isEmpty ? requested : nil
        }
        status.isPolling = false
        status.scope = nil
        publish()
        await reschedule()
    }

    /// Polls the repositories a poll asked to have polled again, waiting longer after each one that asks again.
    private func scheduleRetry(of keys: Set<String>, after scope: PollScope) {
        // What the poll covered and didn't ask for again is read.
        if let covered = scope.keys { retryKeys.subtract(covered) } else { retryKeys = [] }
        retryKeys.formUnion(keys)
        guard !keys.isEmpty else {
            // A poll of other repositories leaves a retry that is waiting as it was.
            if retryKeys.isEmpty {
                retries = 0
                retryTimer?.cancel()
                retryTimer = nil
            }
            return
        }
        retries += 1
        var wait = retryDelay(retries)
        if let rateLimit, rateLimit.remaining < PollSchedule.lowBudget {
            wait = max(wait, rateLimit.resetAt.timeIntervalSince(now()))
        }
        retryTimer?.cancel()
        retryTimer = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(wait))
            } catch {
                return
            }
            await self?.retryFired()
        }
    }

    private func retryFired() async {
        guard !Task.isCancelled, started, !retryKeys.isEmpty else { return }
        let keys = retryKeys
        // Detached from this timer task, which the poll cancels when it ends. While polling is inhibited it waits
        // for it to resume, as any poll of a few repositories does.
        Task { await self.pollNow(repositories: keys) }
    }

    private func publish() {
        for continuation in subscribers.values { continuation.yield(status) }
    }

    private func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
    }
}
