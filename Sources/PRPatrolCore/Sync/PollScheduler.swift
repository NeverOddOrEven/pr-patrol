import Foundation

/// Reasons not to poll. Any one of them is enough.
public enum PollInhibitor: String, Sendable, Hashable {
    case screenLocked, sessionInactive, asleep
}

public struct PollStatus: Equatable, Sendable {
    public var lastPoll: Date?
    public var nextPoll: Date?
    public var isPolling = false
    public var inhibitors: Set<PollInhibitor> = []

    public init() {}
}

public struct PollOutcome: Sendable {
    public var failed: Bool
    public var rateLimit: RateLimit?

    public init(failed: Bool, rateLimit: RateLimit? = nil) {
        self.failed = failed
        self.rateLimit = rateLimit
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
}

public actor PollScheduler {
    private let interval: @Sendable () async -> TimeInterval
    private let poll: @Sendable () async -> PollOutcome
    private let now: @Sendable () -> Date
    private var status = PollStatus()
    private var failures = 0
    private var rateLimit: RateLimit?
    private var timer: Task<Void, Never>?
    private var started = false
    private var requested = false
    private var subscribers: [UUID: AsyncStream<PollStatus>.Continuation] = [:]

    public init(
        interval: @escaping @Sendable () async -> TimeInterval,
        poll: @escaping @Sendable () async -> PollOutcome,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.interval = interval
        self.poll = poll
        self.now = now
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
        for continuation in subscribers.values { continuation.finish() }
        subscribers = [:]
    }

    public func set(_ inhibitor: PollInhibitor, active: Bool) async {
        let changed = active ? status.inhibitors.insert(inhibitor).inserted : status.inhibitors.remove(inhibitor) != nil
        guard changed else { return }
        await reschedule()
    }

    /// A poll on demand. Refused while polling is inhibited.
    public func pollNow() async {
        guard status.inhibitors.isEmpty else { return }
        if status.isPolling {
            requested = true
        } else {
            await fire()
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
        Task { await self.fire() }
    }

    private func fire() async {
        guard !status.isPolling else { return }
        status.isPolling = true
        status.nextPoll = nil
        publish()
        repeat {
            requested = false
            let outcome = await poll()
            failures = outcome.failed ? failures + 1 : 0
            rateLimit = outcome.rateLimit
            status.lastPoll = now()
        } while requested && status.inhibitors.isEmpty
        status.isPolling = false
        publish()
        await reschedule()
    }

    private func publish() {
        for continuation in subscribers.values { continuation.yield(status) }
    }

    private func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
    }
}
