import AppKit
import PRPatrolCore
import UserNotifications

/// System pop-ups and what happens when one is clicked.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    enum Choice: Sendable { case open, review, recheck, web, sweep }

    private static let list = "prpatrol.list"
    private static let digest = "prpatrol.digest"
    private static let sweepAction = "prpatrol.sweep"

    private static let reviewable = "prpatrol.reviewable"
    private static let updatedCategory = "prpatrol.updated"
    private static let plain = "prpatrol.plain"
    private static let reviewAction = "prpatrol.review"
    private static let recheckAction = "prpatrol.recheck"
    private static let webAction = "prpatrol.web"
    private nonisolated static let prKey = "pr"
    private nonisolated static let prKeys = "prs"

    var onChoice: (([String], Choice) -> Void)?
    private var asked = false

    // The notification center exists only for a bundled app.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" ? .current() : nil
    }

    func listen() {
        guard let center else { return }
        center.delegate = self
        let web = UNNotificationAction(identifier: Self.webAction, title: "Open on GitHub", options: [.foreground])
        let review = UNNotificationAction(identifier: Self.reviewAction, title: "Review with default harness", options: [.foreground])
        let recheck = UNNotificationAction(identifier: Self.recheckAction, title: "Re-check earlier findings", options: [.foreground])
        let sweep = UNNotificationAction(identifier: Self.sweepAction, title: "Review the unreviewed", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.digest, actions: [sweep], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.updatedCategory, actions: [recheck, review, web], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.reviewable, actions: [review, web], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.plain, actions: [web], intentIdentifiers: []),
            UNNotificationCategory(identifier: Self.list, actions: [], intentIdentifiers: []),
        ])
    }

    /// Asks permission the first time pop-ups are on. Returns false if the system refuses them.
    func authorize() async -> Bool {
        guard let center, !asked else { return true }
        asked = true
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func post(_ plans: [NotificationPlan]) {
        guard let center else { return }
        for plan in plans {
            let content = UNMutableNotificationContent()
            content.title = plan.title
            content.body = plan.body
            content.userInfo = [Self.prKey: plan.prKey, Self.prKeys: plan.prKeys]
            content.categoryIdentifier = plan.sweepCount > 0 ? Self.digest : plan.prKeys.count > 1
                ? Self.list : plan.offersRecheck ? Self.updatedCategory : plan.offersReview ? Self.reviewable : Self.plain
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        // Notifications delivered before PR lists existed carry only the one key.
        guard let keys = info[Self.prKeys] as? [String] ?? (info[Self.prKey] as? String).map({ [$0] }), !keys.isEmpty
        else { return }
        let action = response.actionIdentifier
        await chose(action, keys: keys)
    }

    private func chose(_ action: String, keys: [String]) {
        switch action {
        case Self.reviewAction: onChoice?(keys, .review)
        case Self.recheckAction: onChoice?(keys, .recheck)
        case Self.webAction: onChoice?(keys, .web)
        case Self.sweepAction: onChoice?(keys, .sweep)
        case UNNotificationDefaultActionIdentifier: onChoice?(keys, .open)
        default: break
        }
    }
}

extension AppModel {
    func listenForNotifications() {
        notifier.onChoice = { [weak self] keys, choice in
            guard let self, let first = keys.first else { return }
            Task {
                // A click can be what launched the app.
                for _ in 0..<100 where overviews.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
                switch choice {
                case .open:
                    switch NotificationLanding.resolve(keys, in: overviews) {
                    case .list(let live): openList(live)
                    case .pr(let key): open(key)
                    case nil: open(first)
                    }
                case .review:
                    open(first)
                    review(first)
                case .recheck:
                    open(first)
                    recheck(first)
                case .sweep:
                    showMainWindow?()
                    NSApp.activate()
                    await refreshAutopilot()
                    showSweep()
                case .web:
                    if let url = overviews.first(where: { $0.id == first })?.pr.url { openWeb(url) }
                }
            }
        }
        notifier.listen()
    }

    func prepareNotifications() {
        guard config.notifications.systemNotifications else { return }
        Task {
            if await !notifier.authorize() {
                await fail("macOS isn't allowing PR Patrol's notifications. Turn them on in System Settings → Notifications.")
            }
        }
    }

    func notify(_ event: PatrolEvent, prKey: String) {
        guard let overview = overviews.first(where: { $0.id == prKey }) else { return }
        notifier.post(NotificationPlanner.plan(
            [PolledEvent(pr: overview.pr.ref, title: overview.pr.title, event: event)], config: config.notifications,
            muted: mutedKeys
        ))
    }

    /// Lists the PRs a notification was about, leaving every one unseen until it is selected.
    func openList(_ keys: [String]) {
        showMainWindow?()
        NSApp.activate()
        notificationKeys = keys
        sidebar = .fromNotification(keys: keys)
        selectedPR = nil
        detailTab = .overview
    }

    func dismissNotificationList() {
        notificationKeys = []
        if case .fromNotification = sidebar { showList(.needsAttention) }
    }

    /// Brings a pull request up in the main window.
    func open(_ prKey: String) {
        showMainWindow?()
        NSApp.activate()
        if let overview = overviews.first(where: { $0.id == prKey }) {
            sidebar = overview.unseen.isEmpty ? .allEligible : .needsAttention
        }
        selectedPR = prKey
        detailTab = .overview
        markSeen(prKey)
    }
}
