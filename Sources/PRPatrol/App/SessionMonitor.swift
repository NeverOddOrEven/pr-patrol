import AppKit
import PRPatrolCore

/// Turns lock, session, and sleep notifications into polling inhibitors (SPEC §9).
final class SessionMonitor {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var distributed: [NSObjectProtocol] = []

    init(onChange: @escaping @Sendable (PollInhibitor, Bool) -> Void) {
        let workspace = NSWorkspace.shared.notificationCenter
        let observations: [(Notification.Name, PollInhibitor, Bool)] = [
            (NSWorkspace.sessionDidResignActiveNotification, .sessionInactive, true),
            (NSWorkspace.sessionDidBecomeActiveNotification, .sessionInactive, false),
            (NSWorkspace.willSleepNotification, .asleep, true),
            (NSWorkspace.didWakeNotification, .asleep, false),
        ]
        for (name, inhibitor, active) in observations {
            let token = workspace.addObserver(forName: name, object: nil, queue: nil) { @Sendable _ in
                onChange(inhibitor, active)
            }
            tokens.append((workspace, token))
        }
        for (name, active) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            distributed.append(DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name(name), object: nil, queue: nil
            ) { @Sendable _ in
                onChange(.screenLocked, active)
            })
        }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if session?["CGSSessionScreenIsLocked"] as? Bool == true { onChange(.screenLocked, true) }
    }

    func stop() {
        for (center, token) in tokens { center.removeObserver(token) }
        for token in distributed { DistributedNotificationCenter.default().removeObserver(token) }
        tokens = []
        distributed = []
    }
}
