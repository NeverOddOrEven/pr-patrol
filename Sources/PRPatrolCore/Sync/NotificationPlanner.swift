import Foundation

public struct NotificationPlan: Equatable, Sendable {
    public var title: String
    public var body: String
    /// Where a click goes.
    public var prKey: String
    /// Whether "Review with default harness" makes sense: it is about one open PR.
    public var offersReview: Bool
}

/// Turns events into pop-ups (SPEC §10): off unless asked for, and at most one per repository per poll.
public enum NotificationPlanner {
    public static func wants(_ type: EventType, _ events: NotificationEvents) -> Bool {
        switch type {
        case .newEligible: events.newPR
        case .updated: events.prUpdated
        case .threadReply, .newFeedback, .reviewSubmitted: events.threadReply
        case .threadResolved, .threadUnresolved: events.threadResolved
        case .mentioned: events.mentioned
        case .findingsReady: events.findingsReady
        case .reviewFinished: events.reviewFinished
        case .reviewFailed: events.reviewFailed
        case .closed, .merged: false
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
        case .reviewSubmitted, .closed, .merged: event.summary
        }
    }

    public static func plan(_ events: [PolledEvent], config: NotificationConfig) -> [NotificationPlan] {
        guard config.systemNotifications else { return [] }
        let wanted = events.filter { wants($0.event.type, config.events) }
        let byRepo = Dictionary(grouping: wanted, by: \.pr.repo.key)
        return byRepo.keys.sorted().compactMap { key -> NotificationPlan? in
            guard let group = byRepo[key], let first = group.first else { return nil }
            let numbers = Set(group.map(\.pr.number)).sorted()
            let single = numbers.count == 1
            let body = group.count == 1
                ? "\(headline(first.event))\n\(first.title)"
                : "\(group.count) updates on \(numbers.map { "#\($0)" }.joined(separator: ", "))"
                    + (single ? "\n\(first.title)" : "")
            return NotificationPlan(
                title: single ? first.pr.label : first.pr.repo.fullName, body: body, prKey: first.pr.key,
                offersReview: single
            )
        }
    }

    /// A repository's first sync shows what is there without interrupting.
    public static func plan(_ polls: [RepoPollResult], config: NotificationConfig) -> [NotificationPlan] {
        plan(polls.filter { !$0.isFirstSync }.flatMap(\.events), config: config)
    }
}
