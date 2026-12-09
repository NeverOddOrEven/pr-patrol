import Foundation

public enum PRFilter: Hashable, Sendable {
    case needsAttention, myPRs, allEligible, readyToApprove, sessions, history
    case yourMove, waitingOnOthers, done
    case repository(key: String)
    /// A set of PRs picked out by a notification.
    case keys(Set<String>)

    public func includes(_ overview: PROverview, hasSession: Bool, now: Date = Date()) -> Bool {
        let pr = overview.pr
        switch self {
        case .yourMove: return Attention.of(overview, now: now).group == .yourMove
        case .waitingOnOthers: return Attention.of(overview, now: now).group == .waitingOnOthers
        case .done: return Attention.of(overview, now: now).group == .done
        case .needsAttention: return !overview.unseen.isEmpty
        case .myPRs: return pr.isMine && pr.state == .open && pr.eligible
        case .allEligible: return pr.state == .open && pr.eligible
        case .readyToApprove: return Approval.isReady(overview)
        case .sessions: return hasSession
        case .history: return pr.state != .open || overview.latestRun != nil
        case .repository(let key): return pr.repoKey == key && pr.state == .open && pr.eligible
        case .keys(let keys): return keys.contains(pr.key) && pr.state == .open
        }
    }
}

/// Where I stand on approving someone else's pull request.
public enum Approval {
    /// My latest verdict on the pull request, "APPROVED" or "CHANGES_REQUESTED", and whether I have submitted any
    /// review of it on GitHub. Unknown without the discussion or my login.
    static func mine(_ overview: PROverview) -> (verdict: String?, reviewed: Bool) {
        guard let viewer = overview.viewer, let detail = overview.pr.detail else { return (nil, false) }
        let mine = detail.reviews
            .filter { $0.author.caseInsensitiveCompare(viewer) == .orderedSame && $0.state != "PENDING" }
            .sorted { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
        var verdict: String?
        for review in mine {
            switch review.state {
            case "APPROVED", "CHANGES_REQUESTED": verdict = review.state
            case "DISMISSED": verdict = nil
            default: break
            }
        }
        return (verdict, !mine.isEmpty)
    }

    public static func isApprovedByMe(_ overview: PROverview) -> Bool { mine(overview).verdict == "APPROVED" }

    /// The approval to show on an open pull request: mine on someone else's, its reviewers' on my own. Nil without one.
    public static func mark(_ overview: PROverview) -> ApprovalMark? {
        let pr = overview.pr
        guard pr.state == .open else { return nil }
        let standing = ReviewStanding(pr)
        guard pr.isMine else {
            guard isApprovedByMe(overview), let viewer = overview.viewer else { return nil }
            return ApprovalMark(byMe: true, others: standing.approvals.filter { $0.caseInsensitiveCompare(viewer) != .orderedSame })
        }
        // GitHub decides where the branch requires reviews, which one approval may not satisfy. Elsewhere it is
        // approved once someone has approved it and nobody asks for changes.
        let approved = pr.reviewDecision.map { $0 == "APPROVED" } ?? (!standing.approvals.isEmpty && standing.changesRequested.isEmpty)
        return approved ? ApprovalMark(byMe: false, others: standing.approvals) : nil
    }

    /// Whether I could approve it at all: open, someone else's, and not approved by me already.
    public static func isPossible(_ overview: PROverview) -> Bool {
        overview.pr.state == .open && !overview.pr.isMine && !isApprovedByMe(overview)
    }

    /// What is still open on a pull request I could approve, for saying so before I do. Empty when nothing is.
    public static func reservations(_ overview: PROverview) -> [String] {
        var reservations: [String] = []
        let waiting = waitingForTheStack(overview)
        let open = overview.pr.detail?.threads.count { !$0.isResolved && !waiting.contains($0.id) } ?? 0
        if open > 0 { reservations.append(open == 1 ? "1 review thread is unresolved" : "\(open) review threads are unresolved") }
        let lost = Set(overview.deferrals.filter { $0.status == .lost }.map(\.laterNumber)).sorted()
        if !lost.isEmpty { reservations.append("the fix in \(CommentRenderer.list(lost)) may be gone") }
        if overview.pendingRun != nil { reservations.append("findings of yours wait to be posted or closed") }
        if overview.latestRun?.status.isActive == true { reservations.append("a review is still running") }
        if overview.pr.lastReviewedSha == nil, !mine(overview).reviewed { reservations.append("you haven't reviewed it") }
        return reservations
    }

    /// Open threads about findings below high that a pull request stacked above deals with. They don't hold back an
    /// approval, since the fix comes with the stack.
    static func waitingForTheStack(_ overview: PROverview) -> Set<String> {
        let open = Set(overview.pr.detail?.threads.filter { !$0.isResolved }.map(\.id) ?? [])
        return Set(overview.deferrals.filter(\.waitsForTheStack).compactMap(\.threadId)).intersection(open)
    }

    /// What an approval leaves waiting for later in the stack, for saying so before it is given. Nil when nothing is.
    public static func stackNote(_ overview: PROverview) -> String? {
        let waiting = waitingForTheStack(overview)
        guard !waiting.isEmpty else { return nil }
        let numbers = Set(overview.deferrals.filter { $0.threadId.map(waiting.contains) == true }.map(\.laterNumber)).sorted()
        let one = waiting.count == 1
        return (one ? "1 open thread is" : "\(waiting.count) open threads are")
            + " fixed later in the stack, in \(CommentRenderer.list(numbers)), and \(one ? "matters" : "matter") if this merges without it"
    }

    /// Someone else's pull request that I have reviewed and that has no finding left open, mine or anyone's: what is
    /// left is to approve it.
    public static func isReady(_ overview: PROverview) -> Bool {
        // Without the discussion there is no telling what is open.
        overview.pr.eligible && overview.pr.detail != nil && isPossible(overview) && reservations(overview).isEmpty
    }
}

/// An approval a pull request has, for showing wherever the pull request is.
public struct ApprovalMark: Equatable, Sendable {
    /// Mine, on someone else's pull request. Otherwise the pull request is mine and its reviewers approved it.
    public var byMe: Bool
    /// The logins of everyone else whose latest verdict is an approval.
    public var others: [String]
}

public enum PRChip: Equatable, Sendable {
    case eligible, notEligible(String)
    case sessionOpen
    case reviewing(since: Date)
    case findingsReady
    case reviewed(sha: String)
    /// Reviewed, with a run that came back with nothing to say.
    case reviewedWithoutFindings(sha: String)
    case updatedSinceReview
    case failed
    /// The review was cut short by PR Patrol quitting.
    case interrupted
    case closed, merged

    public static func of(_ overview: PROverview, sessionOpen: Bool = false) -> PRChip {
        let pr = overview.pr
        if pr.state == .merged { return .merged }
        if pr.state == .closed { return .closed }
        let run = overview.latestRun
        if let run, run.status.isActive, run.mode == .headless, !run.isResumed { return .reviewing(since: run.startedAt) }
        // Findings stay waiting until they are posted or closed, whatever a later run did.
        if overview.pendingRun != nil { return .findingsReady }
        if sessionOpen { return .sessionOpen }
        if run?.status == .failed { return .failed }
        if run?.status == .interrupted { return .interrupted }
        if let reviewed = pr.lastReviewedSha {
            let short = shortSHA(reviewed)
            let done: PRChip = overview.latestClosure == .noFindings ? .reviewedWithoutFindings(sha: short) : .reviewed(sha: short)
            if let last = pr.lastReviewedFingerprint, let current = pr.diffFingerprint {
                return last == current ? done : .updatedSinceReview
            }
            return reviewed == pr.headSha ? done : .updatedSinceReview
        }
        return pr.eligible ? .eligible : .notEligible(pr.exclusion ?? "not eligible")
    }

    /// An agent is at work on the pull request, or a session is open for it to work in.
    public var isInProgress: Bool {
        switch self {
        case .reviewing, .sessionOpen: true
        default: false
        }
    }

    public var title: String {
        switch self {
        case .eligible: "Eligible"
        case .notEligible(let why): "Not eligible: \(why)"
        case .sessionOpen: "Session open"
        case .reviewing: "Reviewing"
        case .findingsReady: "Findings ready"
        case .reviewed(let sha): "Reviewed @\(sha)"
        case .reviewedWithoutFindings(let sha): "Reviewed @\(sha), no findings"
        case .updatedSinceReview: "Updated since review"
        case .failed: "Failed"
        case .interrupted: "Interrupted"
        case .closed: "Closed"
        case .merged: "Merged"
        }
    }
}

public func shortSHA(_ sha: String) -> String {
    String(sha.prefix(7))
}

public struct ThreadActivity: Equatable, Sendable {
    public var newReplies: Int
    public var mentions: Int
    public var resolved: Int
    public var tracked: Int

    public init(_ overview: PROverview) {
        newReplies = overview.unseen.count { $0.type == .threadReply || $0.type == .newFeedback }
        mentions = overview.unseen.count { $0.type == .mentioned }
        resolved = overview.trackedThreads.count(where: \.isResolved)
        tracked = overview.trackedThreads.count
    }
}

/// Where a PR's reviews stand, for the author.
public struct ReviewStanding: Equatable, Sendable {
    public var approvals: [String]
    public var changesRequested: [String]
    public var openThreads: Int

    public init(_ pr: PRRecord) {
        var verdicts: [String: String] = [:]
        let reviews = (pr.detail?.reviews ?? []).sorted { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
        for review in reviews where review.author.caseInsensitiveCompare(pr.author) != .orderedSame {
            switch review.state {
            case "APPROVED", "CHANGES_REQUESTED": verdicts[review.author] = review.state
            case "DISMISSED": verdicts[review.author] = nil
            default: break
            }
        }
        approvals = verdicts.filter { $0.value == "APPROVED" }.keys.sorted()
        changesRequested = verdicts.filter { $0.value == "CHANGES_REQUESTED" }.keys.sorted()
        openThreads = pr.detail?.threads.count { !$0.isResolved } ?? 0
    }
}
