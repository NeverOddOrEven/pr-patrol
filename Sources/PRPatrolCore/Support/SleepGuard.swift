/// The system facility behind `caffeinate -i`.
public protocol IdleSleepAsserting {
    /// Returns nil if the system refused.
    func begin(reason: String) -> UInt32?
    func end(_ id: UInt32)
}

/// Holds the Mac awake as `power.preventIdleSleep` asks (SPEC §9).
public final class SleepGuard {
    private let system: any IdleSleepAsserting
    private var held: UInt32?

    public init(system: any IdleSleepAsserting) {
        self.system = system
    }

    public var isActive: Bool { held != nil }

    public func apply(_ policy: SleepPolicy, activeSessions: Int) {
        let wanted = switch policy {
        case .whileRunning: true
        case .whileReviewing: activeSessions > 0
        case .never: false
        }
        if !wanted {
            release()
        } else if held == nil {
            held = system.begin(reason: "PR Patrol is watching pull requests")
        }
    }

    public func release() {
        if let held { system.end(held) }
        held = nil
    }
}
