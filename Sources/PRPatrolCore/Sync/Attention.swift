import Foundation
import GRDB

/// Choices about one pull request that a poll must not overwrite.
public struct PRPreferences: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "prPreferences"
    public var prKey: String
    public var pinned = false
    /// Stays listed, with no badge and no notification.
    public var muted = false
    public var snoozeUntil: Date?
    /// Set to the head at the time, so that a push ends the snooze.
    public var snoozeSha: String?

    public init(prKey: String) { self.prKey = prKey }

    public var isDefault: Bool { !pinned && !muted && snoozeUntil == nil && snoozeSha == nil }

    /// Snoozed until the date has passed, or until the head differs from the one that was snoozed.
    public func isSnoozed(headSha: String, now: Date) -> Bool {
        if let snoozeUntil, now < snoozeUntil { return true }
        if let snoozeSha, snoozeSha == headSha { return true }
        return false
    }
}

public enum SnoozeKind: Sendable {
    case untilNextPush, untilTomorrow
}

public enum AttentionReason: Equatable, Sendable {
    /// Findings from a review wait to be posted or closed.
    case findingsWaiting
    /// A review autopilot or a sweep made was posted, and the user hasn't opened the pull request since. The worst severity
    /// and how many findings have it; none for a review with nothing to post.
    case autopilotPosted(worst: Severity?, count: Int)
    /// A review autopilot or a sweep made waits in Ready to Post.
    case readyToPost(worst: Severity?, count: Int)
    case failedRun
    /// The latest review was cut short by PR Patrol quitting.
    case interruptedRun
    case updatedSinceReview
    /// Updated since the review, and autopilot's re-check has already looked at the threads it left.
    case recheckedSinceReview(fixed: Int, present: Int)
    /// A thread I'm in whose latest comment is someone else's.
    case unansweredThread(count: Int)
    /// Threads of PR Patrol's whose author has had the rounds it answers, so the next word is the user's own.
    case talkToAuthor(threads: Int)
    /// Answers to authors' replies, and fix sessions' answers to threads, wait for a click.
    case answersReady(count: Int)
    /// Autopilot answered authors' replies on its own and posted, and the user hasn't opened the pull request since.
    case autopilotAnswered(count: Int)
    /// Eligible and not reviewed yet; the date is when PR Patrol first saw it.
    case notReviewed(seenSince: Date?)
    /// A fix that findings were posted as waiting for, in these pull requests higher in the stack, may be gone.
    case stackFixLost([Int])
    // On my own pull requests.
    case changesRequested
    case approved
    case newFeedback(count: Int)
    // Not mine to act on.
    case snoozed(until: Date?)
    case awaitingReply(count: Int)
    case awaitingReview

    /// A few words for a list row.
    public var title: String {
        switch self {
        case .findingsWaiting: "Findings waiting"
        case .autopilotPosted(let worst, let count):
            if let worst, count > 0 { "Autopilot posted \(count) \(worst.rawValue)" } else { "Autopilot: nothing found" }
        case .readyToPost(let worst, let count):
            if let worst, count > 0 { "\(count) \(worst.rawValue) ready to post" } else { "Ready to post" }
        case .failedRun: "Review failed"
        case .interruptedRun: "Review interrupted"
        case .updatedSinceReview: "Updated since your review"
        case .recheckedSinceReview(let fixed, let present):
            "Updated since your review · re-check: " + ([fixed > 0 ? "\(fixed) fixed" : nil, present > 0 ? "\(present) still present" : nil]
                .compactMap { $0 }.joined(separator: ", ").nilIfEmpty ?? "nothing to settle")
        case .unansweredThread(let count): count == 1 ? "1 reply to answer" : "\(count) replies to answer"
        case .talkToAuthor(let threads): "Talk to the author: \(threads) \(threads == 1 ? "thread" : "threads")"
        case .answersReady(let count): "\(count) \(count == 1 ? "answer" : "answers") ready to post"
        case .autopilotAnswered(let count): "Autopilot answered \(count) \(count == 1 ? "reply" : "replies")"
        case .notReviewed: "Not reviewed yet"
        case .stackFixLost(let numbers): "The fix in \(CommentRenderer.list(numbers)) may be gone"
        case .changesRequested: "Changes requested"
        case .approved: "Approved"
        case .newFeedback(let count): count == 1 ? "New feedback" : "\(count) new comments"
        case .snoozed(let until): until.map { "Snoozed until \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Snoozed until the next push"
        case .awaitingReply(let count): count == 1 ? "Waiting for a reply" : "Waiting for \(count) replies"
        case .awaitingReview: "Waiting for review"
        }
    }
}

public enum AttentionGroup: String, CaseIterable, Sendable {
    case yourMove = "Your move"
    case waitingOnOthers = "Waiting on others"
    case done = "Done"
}

/// Where a pull request needs me, worked out from what is stored. Every open, eligible pull request is in exactly one group.
public struct Attention: Equatable, Sendable {
    /// Nil for a pull request that isn't open and eligible, which is in none of the groups.
    public var group: AttentionGroup?
    public var reasons: [AttentionReason]

    /// The line a row shows.
    public var headline: String? { reasons.first?.title }

    public static func of(_ overview: PROverview, now: Date) -> Attention {
        let pr = overview.pr
        guard pr.state == .open, pr.eligible else { return Attention(group: nil, reasons: []) }

        if overview.preferences.isSnoozed(headSha: pr.headSha, now: now) {
            return Attention(group: .waitingOnOthers, reasons: [.snoozed(until: overview.preferences.snoozeUntil.flatMap { now < $0 ? $0 : nil })])
        }

        var move: [AttentionReason] = []
        var waiting: [AttentionReason] = []

        // What an automatic review did stays news until the pull request is opened; after that the rules below say it.
        if !pr.isMine, overview.unseen.contains(where: { $0.type == .autopilotPosted }),
           let run = overview.latestAutomaticReview, run.marksReviewed {
            move.append(.autopilotPosted(worst: run.worstSeverity, count: run.worstCount ?? 0))
        }
        if let pending = overview.pendingRun {
            move.append(overview.heldReview != nil ? .readyToPost(worst: pending.worstSeverity, count: pending.worstCount ?? 0) : .findingsWaiting)
        } else if overview.latestRun?.status == .failed {
            move.append(.failedRun)
        } else if overview.latestRun?.status == .interrupted {
            move.append(.interruptedRun)
        }

        if overview.heldAnswers > 0 { move.append(.answersReady(count: overview.heldAnswers)) }
        if !pr.isMine, overview.unseen.contains(where: { $0.type == .autopilotPosted }),
           let run = overview.latestAutomaticReview, !run.marksReviewed, let answered = run.answeredCount, answered > 0 {
            move.append(.autopilotAnswered(count: answered))
        }

        let threads = threadsAwaiting(overview)
        if threads.stopped > 0 { move.append(.talkToAuthor(threads: threads.stopped)) }
        if threads.mine > 0 { move.append(.unansweredThread(count: threads.mine)) }
        let lost = Set(overview.deferrals.filter { $0.status == .lost }.map(\.laterNumber)).sorted()
        if !lost.isEmpty { move.append(.stackFixLost(lost)) }

        if pr.isMine {
            switch pr.reviewDecision {
            case "CHANGES_REQUESTED": move.append(.changesRequested)
            case "APPROVED": move.append(.approved)
            default: break
            }
            let feedback = overview.unseen.count { [.newFeedback, .threadReply, .mentioned, .reviewSubmitted].contains($0.type) }
            if feedback > 0 { move.append(.newFeedback(count: feedback)) }
            if move.isEmpty {
                waiting.append(threads.theirs > 0 ? .awaitingReply(count: threads.theirs) : .awaitingReview)
            }
        } else {
            switch PRChip.of(overview) {
            case .updatedSinceReview:
                if let run = overview.latestRun, run.trigger.isAutomatic, !run.marksReviewed, run.status == .posted || run.closedAs != nil,
                   run.isCurrent(for: pr), let fixed = run.fixedCount, let present = run.stillPresentCount {
                    move.append(.recheckedSinceReview(fixed: fixed, present: present))
                } else {
                    move.append(.updatedSinceReview)
                }
            case .eligible: move.append(.notReviewed(seenSince: pr.eligibleSince))
            default: break
            }
            if move.isEmpty, threads.theirs > 0 { waiting.append(.awaitingReply(count: threads.theirs)) }
        }

        if !move.isEmpty { return Attention(group: .yourMove, reasons: move) }
        if !waiting.isEmpty { return Attention(group: .waitingOnOthers, reasons: waiting) }
        return Attention(group: .done, reasons: [])
    }

    /// Unresolved threads I'm in, split by whose comment came last. Unknown when the discussion hasn't been fetched.
    /// `stopped` are PR Patrol's threads on someone else's pull request whose author has had `talkToAuthorAfter` rounds and
    /// has the last word: they are not in `mine`, since another answer is no longer PR Patrol's to draft.
    static func threadsAwaiting(_ overview: PROverview) -> (mine: Int, theirs: Int, stopped: Int) {
        guard let viewer = overview.viewer, let threads = overview.pr.detail?.threads else { return (0, 0, 0) }
        let tracked = Dictionary(
            overview.trackedThreads.filter { !$0.isResolved }.map { ($0.threadId, $0.origin) }, uniquingKeysWith: { first, _ in first }
        )
        var mine = 0, theirs = 0, stopped = 0
        for thread in threads where !thread.isResolved && tracked[thread.id] != nil {
            guard let last = thread.comments.last else { continue }
            if last.author.caseInsensitiveCompare(viewer) == .orderedSame {
                theirs += 1
            } else if !overview.pr.isMine, tracked[thread.id] == .prpatrol,
                      ThreadRounds.standing(of: thread.comments, viewer: viewer, answeredUpTo: nil, limit: overview.talkToAuthorAfter).talkToAuthor {
                stopped += 1
            } else {
                mine += 1
            }
        }
        return (mine, theirs, stopped)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// When "until tomorrow" ends: the next local 08:00.
public enum Snooze {
    public static func tomorrow(from now: Date, calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return calendar.date(byAdding: .hour, value: 8, to: tomorrow) ?? tomorrow.addingTimeInterval(8 * 3_600)
    }
}

public enum DockBadge {
    /// What the badge counts. Muted pull requests and repositories stay out of it.
    public static func count(
        _ overviews: [PROverview], mode: DockBadgeCounts, mutedRepositories: Set<String> = [], now: Date
    ) -> Int {
        overviews.count { overview in
            guard !overview.preferences.muted, !mutedRepositories.contains(overview.pr.repoKey) else { return false }
            switch mode {
            case .yourMove: return Attention.of(overview, now: now).group == .yourMove
            case .unseen: return !overview.unseen.isEmpty
            }
        }
    }
}
