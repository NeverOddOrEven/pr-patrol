import Foundation

public struct NotificationPlan: Equatable, Sendable {
    public var title: String
    public var body: String
    /// Where a click goes when the notification is about one PR.
    public var prKey: String
    /// Every PR the notification covers, so a click can show all of them.
    public var prKeys: [String]
    /// Whether "Review with default harness" makes sense: it is about one open PR.
    public var offersReview: Bool
    /// Whether "Re-check earlier findings" makes sense: one pull request, and all that happened is a push.
    public var offersRecheck: Bool
    /// For the notification that follows an unlock or wake: how many pull requests a sweep would review, which it offers
    /// to do. Zero offers nothing.
    public var sweepCount = 0

    public init(title: String, body: String, prKey: String, prKeys: [String]? = nil, offersReview: Bool, offersRecheck: Bool = false) {
        self.offersRecheck = offersRecheck
        self.title = title
        self.body = body
        self.prKey = prKey
        self.prKeys = prKeys ?? [prKey]
        self.offersReview = offersReview
    }
}

/// Where a notification click lands.
public enum NotificationLanding: Equatable, Sendable {
    case pr(String)
    /// Several PRs, listed together. Nothing in the list is marked seen until it is selected.
    case list([String])

    /// The PRs a click can still show. Closed or vanished ones are left out.
    public static func resolve(_ keys: [String], in overviews: [PROverview]) -> NotificationLanding? {
        let open = Set(overviews.filter { $0.pr.state == .open }.map(\.id))
        let live = keys.filter { open.contains($0) }
        switch live.count {
        case 0: return nil
        case 1: return .pr(live[0])
        default: return .list(live)
        }
    }
}

/// Turns events into pop-ups (SPEC §10): off unless asked for, and at most one per repository per poll.
public enum NotificationPlanner {
    public static func wants(_ type: EventType, _ events: NotificationEvents) -> Bool {
        switch type {
        case .newEligible: events.newPR
        case .updated: events.prUpdated
        case .threadReply: events.threadReply
        case .newFeedback: events.notifiesOnNewFeedback
        case .reviewSubmitted: events.notifiesOnReviewSubmitted
        case .threadResolved, .threadUnresolved: events.threadResolved
        case .mentioned: events.mentioned
        case .findingsReady: events.findingsReady
        case .reviewFinished: events.reviewFinished
        case .reviewFailed: events.reviewFailed
        case .stackFixLost: events.stackFixLost
        case .autopilotPosted: events.autopilotPosted
        case .autopilotHeld: events.autopilotHeld
        case .closed, .merged, .stackRebased: false
        }
    }

    private static func headline(_ event: PatrolEvent) -> String {
        let actor = event.actor ?? "Someone"
        return switch event.type {
        case .newEligible: "Ready for review"
        case .updated: "New changes pushed"
        case .threadReply: "\(actor) replied: \(event.summary)"
        case .newFeedback: "\(actor): \(event.summary)"
        case .mentioned: "\(actor) mentioned you: \(event.summary)"
        case .threadResolved: "\(actor) resolved a thread"
        case .threadUnresolved: "A thread was reopened"
        case .findingsReady: "Findings are ready"
        case .reviewFinished: "The review finished"
        case .reviewFailed: "The review failed"
        case .autopilotPosted: "Posted a review: \(event.summary)"
        case .autopilotHeld: "A review waits for you: \(event.summary)"
        case .reviewSubmitted, .closed, .merged, .stackFixLost, .stackRebased: event.summary
        }
    }

    /// - Parameter muted: Keys of pull requests and repositories that stay listed but make no notification.
    public static func plan(_ events: [PolledEvent], config: NotificationConfig, muted: Set<String> = []) -> [NotificationPlan] {
        guard config.systemNotifications else { return [] }
        let wanted = events.filter {
            wants($0.event.type, config.events) && !muted.contains($0.pr.key) && !muted.contains($0.pr.repo.key)
        }
        let byRepo = Dictionary(grouping: wanted, by: \.pr.repo.key)
        return byRepo.keys.sorted().compactMap { key -> NotificationPlan? in
            guard let group = byRepo[key], let first = group.first else { return nil }
            let numbers = Set(group.map(\.pr.number)).sorted()
            let keys = numbers.compactMap { number in group.first { $0.pr.number == number }?.pr.key }
            let single = numbers.count == 1
            let body = group.count == 1
                ? "\(headline(first.event))\n\(first.title)"
                : "\(group.count) updates on \(numbers.map { "#\($0)" }.joined(separator: ", "))"
                    + (single ? "\n\(first.title)" : "")
            return NotificationPlan(
                title: single ? first.pr.label : first.pr.repo.fullName, body: body, prKey: keys.first ?? first.pr.key,
                prKeys: keys, offersReview: single, offersRecheck: single && group.allSatisfy { $0.event.type == .updated }
            )
        }
    }

    /// One notification for several repositories' worth, for when the Mac wakes to a lot at once.
    public static func digest(_ plans: [NotificationPlan]) -> NotificationPlan? {
        guard plans.count > 1 else { return plans.first }
        var keys: [String] = []
        for key in plans.flatMap(\.prKeys) where !keys.contains(key) { keys.append(key) }
        return NotificationPlan(
            title: "PR Patrol",
            body: "News on \(keys.count) pull requests in \(plans.count) repositories",
            prKey: keys[0], prKeys: keys, offersReview: false
        )
    }

    /// A repository's first sync shows what is there without interrupting.
    /// - Parameter digest: Whether this poll follows an unlock or wake, where one notification beats one per repository.
    /// - Parameter unreviewed: How many pull requests a sweep would review. The notification that follows an unlock or
    ///   wake carries it, with the offer to sweep, when it is more than none.
    public static func plan(
        _ polls: [RepoPollResult], config: NotificationConfig, digest: Bool = false, muted: Set<String> = [], unreviewed: Int = 0
    ) -> [NotificationPlan] {
        let plans = plan(polls.filter { !$0.isFirstSync }.flatMap(\.events), config: config, muted: muted)
        guard digest, var one = Self.digest(plans) else { return digest ? [] : plans }
        if unreviewed > 0 {
            one.sweepCount = unreviewed
            one.body += " · \(unreviewed) not reviewed yet"
        }
        return [one]
    }
}
