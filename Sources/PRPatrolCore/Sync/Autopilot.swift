import Foundation

/// Queue Autopilot's policy (SPEC §7.4): which pull requests PR Patrol reviews on its own, and when. Pure, so that it
/// can be tested and so that the run engine stays an engine: the app's poll handler calls it and then starts the runs.
/// Closed-loop's follow-up runs merge with its re-check candidates, and use `attempts(in:matching:)` for their own bound.
public enum Autopilot {
    /// After this many automatic runs cut short by a quit or crash at one content, stop retrying it, so that a crash
    /// loop can't spend without end. Proposed for the owner to confirm (Phase 3's open question).
    public static let interruptedAttemptLimit = 2

    public enum Kind: String, Sendable {
        /// Never reviewed: a full review.
        case review
        /// Reviewed, then changed: the "Re-check earlier findings" harness, while it has open PR Patrol threads.
        case recheck
        /// A reply to one of PR Patrol's threads waits for an answer, and the content calls for no run of its own: the
        /// Re-check harness, which reads the threads and answers them.
        case followUp
    }

    /// Checks a sweep ignores, since the user is choosing: autopilot being on, the settle time and the daily limit.
    public struct Waivers: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let autopilotOff = Waivers(rawValue: 1)
        public static let settle = Waivers(rawValue: 2)
        public static let dailyLimit = Waivers(rawValue: 4)
        public static let sweep: Waivers = [.autopilotOff, .settle, .dailyLimit]
    }

    /// Why a pull request isn't a candidate.
    public enum Exclusion: Equatable, Sendable, Error {
        case notOpen, notEligible, mine, autopilotOff, muted, snoozed
        /// No poll has fingerprinted it yet, so its content, and how long it has been the same, isn't known.
        case noContentFingerprint
        case noSettleClock
        case reviewedAtThisContent
        /// Reviewed, changed since, but nothing of PR Patrol's is open to re-check.
        case nothingToRecheck
        /// No reply to one of PR Patrol's threads waits for an answer.
        case nothingToAnswer
        /// A session, or a run that is preparing, queued or running.
        case busy
        /// A run's findings wait for the user, or sit in Ready to Post.
        case findingsWaiting
        /// An automatic review has already been made at this content, whether it finished, failed, was cancelled or was
        /// set aside. This is what stops retry loops.
        case attemptedAtThisContent
        /// Automatic runs cut short by a quit or crash at this content reached `interruptedAttemptLimit`.
        case interruptedTooOften
        case approved
        case pendingReview
    }

    public enum Verdict: Equatable, Sendable {
        case candidate(Kind)
        /// Would be a candidate once its content has settled, at this time.
        case settling(Kind, until: Date)
        case excluded(Exclusion)
    }

    /// What the policy needs to know about one pull request. The caller gathers it from the store and the run engine.
    public struct PullRequest: Sendable {
        public var record: PRRecord
        public var preferences: PRPreferences?
        /// Every run of the pull request, any order.
        public var runs: [RunRecord]
        /// A session is open on it, or a review is preparing, queued or running.
        public var hasSession: Bool
        /// Runs of it that a review item in Ready to Post waits for. A stale one of PR Patrol's own doesn't block a fresh review.
        public var heldRunIDs: Set<String>
        /// PR Patrol's own threads on it that are still open.
        public var openThreads: Int
        /// The user has a pending review on it. Known only by asking GitHub, so a caller may fill it in for the few
        /// pull requests that would otherwise be candidates.
        public var hasPendingReview: Bool
        /// Replies to PR Patrol's threads that no run has been asked to answer, from the thread comments stored at the
        /// last poll (`waitingReplies(record:tracked:runs:viewer:limit:)`).
        public var waitingReplies: [WaitingReply]

        public init(
            record: PRRecord, preferences: PRPreferences? = nil, runs: [RunRecord] = [], hasSession: Bool = false,
            heldRunIDs: Set<String> = [], openThreads: Int = 0, hasPendingReview: Bool = false,
            waitingReplies: [WaitingReply] = []
        ) {
            self.record = record
            self.preferences = preferences
            self.runs = runs
            self.hasSession = hasSession
            self.heldRunIDs = heldRunIDs
            self.openThreads = openThreads
            self.hasPendingReview = hasPendingReview
            self.waitingReplies = waitingReplies
        }
    }

    /// A reply that waits for an answer: the thread, its newest comment and when it was written.
    public struct WaitingReply: Equatable, Sendable {
        public var threadId: String
        public var commentId: String
        public var at: Date

        public init(threadId: String, commentId: String, at: Date) {
            self.threadId = threadId
            self.commentId = commentId
            self.at = at
        }
    }

    public struct Input: Sendable {
        public var config: Config
        public var now: Date
        public var pullRequests: [PullRequest]
        public var waive: Waivers
        /// Which kinds count. A sweep takes only reviews of what was never reviewed.
        public var kinds: Set<Kind>

        public init(
            config: Config, now: Date, pullRequests: [PullRequest], waive: Waivers = [],
            kinds: Set<Kind> = [.review, .recheck, .followUp]
        ) {
            self.config = config
            self.now = now
            self.pullRequests = pullRequests
            self.waive = waive
            self.kinds = kinds
        }
    }

    /// A pull request to review now, in a form Closed-loop's follow-ups can merge with.
    public struct Candidate: Equatable, Sendable, Identifiable {
        public var prKey: String
        public var repoKey: String
        public var kind: Kind
        /// The content it would be reviewed at.
        public var fingerprint: String
        public var eligibleSince: Date?
        public var id: String { prKey }
    }

    /// A pull request that would be a candidate but for its settle time.
    public struct Upcoming: Equatable, Sendable, Identifiable {
        public var prKey: String
        public var repoKey: String
        public var kind: Kind
        public var settlesAt: Date
        public var id: String { prKey }
    }

    /// The replies of a pull request that wait for an answer: those in PR Patrol's own open threads on someone else's
    /// pull request that no run was asked about (`ThreadRounds.answeredUpTo`), under the round limit. Read from the
    /// comments stored at the last poll, so nothing about a thread is kept anywhere but the runs.
    public static func waitingReplies(
        record: PRRecord, tracked: [ThreadRecord], runs: [RunRecord], viewer: String?, limit: Int
    ) -> [WaitingReply] {
        guard !record.isMine, record.state == .open, let detail = record.detail, let viewer else { return [] }
        let answering = ThreadContext.Answering(
            answeredUpTo: ThreadRounds.answeredUpTo(runs: runs, threads: detail.threads), limit: limit
        )
        return ThreadContext.list(detail: detail, tracked: tracked, viewer: viewer, answering: answering).compactMap { thread in
            guard thread.awaitingAnswer, let id = thread.replyCommentId,
                  let comment = detail.threads.first(where: { $0.id == thread.threadId })?.comments.first(where: { $0.id == id })
            else { return nil }
            return WaitingReply(threadId: thread.threadId, commentId: id, at: comment.createdAt)
        }
    }

    // MARK: Candidates

    /// The pull requests to review now, oldest eligible first. The daily limit isn't applied: see `startable`.
    public static func candidates(_ input: Input) -> [Candidate] {
        var found: [Candidate] = []
        for pr in input.pullRequests {
            guard case .candidate(let kind) = verdict(for: pr, input), input.kinds.contains(kind),
                  let fingerprint = pr.record.diffFingerprint
            else { continue }
            found.append(Candidate(
                prKey: pr.record.key, repoKey: pr.record.repoKey, kind: kind, fingerprint: fingerprint,
                eligibleSince: pr.record.eligibleSince
            ))
        }
        return found.sorted { lhs, rhs in
            switch (lhs.eligibleSince, rhs.eligibleSince) {
            case (let left?, let right?) where left != right: left < right
            case (nil, _?): false
            case (_?, nil): true
            default: lhs.prKey < rhs.prKey
            }
        }
    }

    /// The pull requests that would be candidates but for the time their content needs to settle, soonest first.
    public static func upNext(_ input: Input) -> [Upcoming] {
        input.pullRequests.compactMap { pr -> Upcoming? in
            guard case .settling(let kind, let until) = verdict(for: pr, input), input.kinds.contains(kind) else { return nil }
            return Upcoming(prKey: pr.record.key, repoKey: pr.record.repoKey, kind: kind, settlesAt: until)
        }
        .sorted { ($0.settlesAt, $0.prKey) < ($1.settlesAt, $1.prKey) }
    }

    /// When the app should next poll to find a settled candidate: the earliest settle time among the pull requests that
    /// would otherwise be candidates. Nil when there are none.
    public static func nextSettle(_ input: Input) -> Date? {
        upNext(input).first?.settlesAt
    }

    /// What the rule says about one pull request: the review or re-check that its content calls for, or else the follow-up
    /// that answers a reply. A pull request is one candidate: when a review or re-check is due, that run reads the same
    /// threads and answers the replies too, so it stays what it is.
    public static func verdict(for pr: PullRequest, _ input: Input) -> Verdict {
        let content = contentVerdict(for: pr, input)
        if case .candidate = content { return content }
        let reply = followUpVerdict(for: pr, input)
        switch (content, reply) {
        case (_, .candidate): return reply
        case (.settling(_, let contentTime), .settling(_, let replyTime)): return contentTime <= replyTime ? content : reply
        case (.settling, _): return content
        case (_, .settling): return reply
        case (.excluded(let why), .excluded(let reason)):
            // Where the content has nothing to do, why a waiting reply isn't answered is the more useful thing to say.
            let idle: [Exclusion] = [.reviewedAtThisContent, .nothingToRecheck, .attemptedAtThisContent, .interruptedTooOften]
            return idle.contains(why) && reason != .nothingToAnswer ? reply : content
        default: return content
        }
    }

    /// The checks every kind of run shares, up to the content they work from.
    private struct Basis {
        var record: PRRecord
        var settings: EffectiveAutopilot
        var fingerprint: String
    }

    private static func shared(by pr: PullRequest, _ input: Input) -> Result<Basis, Exclusion> {
        let record = pr.record
        guard record.state == .open else { return .failure(.notOpen) }
        guard record.eligible else { return .failure(.notEligible) }
        guard !record.isMine else { return .failure(.mine) }
        guard let repository = input.config.repositories.first(where: { RepoRef($0).key == record.repoKey }) else {
            return .failure(.notEligible)
        }
        let settings = input.config.autopilot(for: repository)
        guard settings.enabled || input.waive.contains(.autopilotOff) else { return .failure(.autopilotOff) }
        guard !repository.muted, pr.preferences?.muted != true else { return .failure(.muted) }
        guard pr.preferences?.isSnoozed(headSha: record.headSha, now: input.now) != true else { return .failure(.snoozed) }
        guard let fingerprint = record.diffFingerprint else { return .failure(.noContentFingerprint) }
        return .success(Basis(record: record, settings: settings, fingerprint: fingerprint))
    }

    /// A session, a run, or findings that wait for the user, whatever the next run would be.
    private static func occupied(_ pr: PullRequest, _ basis: Basis) -> Exclusion? {
        guard !pr.hasSession else { return .busy }
        // Findings waiting for the user, or held for them, at this content. A review PR Patrol made at older content is
        // stale and doesn't stand in the way: the fresh review supersedes it. The user's own run never goes stale.
        let waiting = pr.runs.contains { run in
            run.isWaiting(atContent: basis.fingerprint, head: basis.record.headSha)
                || (pr.heldRunIDs.contains(run.id)
                    && (!run.trigger.isAutomatic || sameContent(run, as: basis.record, fingerprint: basis.fingerprint)))
        }
        return waiting ? .findingsWaiting : nil
    }

    /// Someone approved, or the user has a review pending: nothing more is said on the pull request on its own.
    private static func quietened(_ pr: PullRequest) -> Exclusion? {
        if isApproved(pr.record) { return .approved }
        return pr.hasPendingReview ? .pendingReview : nil
    }

    /// Everything the rule says about the content of one pull request, in the order the rule lists it.
    static func contentVerdict(for pr: PullRequest, _ input: Input) -> Verdict {
        let basis: Basis
        switch shared(by: pr, input) {
        case .failure(let exclusion): return .excluded(exclusion)
        case .success(let found): basis = found
        }
        let record = basis.record
        let kind: Kind
        if record.lastReviewedFingerprint == nil {
            kind = .review
        } else if record.lastReviewedFingerprint != basis.fingerprint {
            guard pr.openThreads > 0 else { return .excluded(.nothingToRecheck) }
            kind = .recheck
        } else {
            return .excluded(.reviewedAtThisContent)
        }

        if let exclusion = occupied(pr, basis) { return .excluded(exclusion) }
        let attempts = attempts(in: pr.runs) { sameContent($0, as: record, fingerprint: basis.fingerprint) }
        guard !attempts.made else { return .excluded(.attemptedAtThisContent) }
        guard !attempts.exhausted else { return .excluded(.interruptedTooOften) }
        if let exclusion = quietened(pr) { return .excluded(exclusion) }

        if input.waive.contains(.settle) { return .candidate(kind) }
        guard let changedAt = record.contentChangedAt else { return .excluded(.noSettleClock) }
        let settlesAt = changedAt.addingTimeInterval(basis.settings.settleInterval)
        return input.now >= settlesAt ? .candidate(kind) : .settling(kind, until: settlesAt)
    }

    /// A reply to one of PR Patrol's threads waits for an answer (`ThreadRounds`), and nothing else is going to answer
    /// it: a follow-up run, which is the Re-check harness. It waits for the reply to be `replySettleMinutes` old, so that
    /// an author who is still writing is read once, and, where the content has changed since the last review, for the
    /// content to settle as well.
    static func followUpVerdict(for pr: PullRequest, _ input: Input) -> Verdict {
        let basis: Basis
        switch shared(by: pr, input) {
        case .failure(let exclusion): return .excluded(exclusion)
        case .success(let found): basis = found
        }
        guard let newest = pr.waitingReplies.map(\.at).max() else { return .excluded(.nothingToAnswer) }
        let record = basis.record
        if let exclusion = occupied(pr, basis) { return .excluded(exclusion) }
        // The runs that were asked about the replies now waiting and were cut short by a quit or crash. Those that
        // weren't are already in `waitingReplies`, which leaves out what a run was asked.
        let asked = attempts(in: pr.runs) { run in
            pr.waitingReplies.contains { run.repliesAsked?[$0.threadId] == $0.commentId }
        }
        guard !asked.made else { return .excluded(.attemptedAtThisContent) }
        guard !asked.exhausted else { return .excluded(.interruptedTooOften) }
        if let exclusion = quietened(pr) { return .excluded(exclusion) }

        if input.waive.contains(.settle) { return .candidate(.followUp) }
        var settlesAt = newest.addingTimeInterval(basis.settings.replySettleInterval)
        if record.lastReviewedFingerprint != basis.fingerprint {
            guard let changedAt = record.contentChangedAt else { return .excluded(.noSettleClock) }
            settlesAt = max(settlesAt, changedAt.addingTimeInterval(basis.settings.settleInterval))
        }
        return input.now >= settlesAt ? .candidate(.followUp) : .settling(.followUp, until: settlesAt)
    }

    // MARK: Attempts

    /// What the runs of one pull request say about trying again at one content. Closed-loop's follow-ups ask the same
    /// of the runs that answered a reply, so what counts as the same content is the caller's.
    public struct Attempts: Equatable, Sendable {
        /// An automatic run was made and wasn't cut short, whatever became of it. No automatic retry follows.
        public var made: Bool
        /// Automatic runs a quit or crash cut short. They aren't attempts, but a crash loop must end.
        public var interrupted: Int
        public var exhausted: Bool { interrupted >= Autopilot.interruptedAttemptLimit }
    }

    /// - Parameter matches: Whether a run is about the content in question.
    public static func attempts(in runs: [RunRecord], matching matches: (RunRecord) -> Bool) -> Attempts {
        var result = Attempts(made: false, interrupted: 0)
        for run in runs where run.trigger.isAutomatic && matches(run) {
            if run.status == .interrupted {
                // One that was only waiting for a place spent nothing, so it can't be a crash loop that spends.
                if run.startedNothing != true { result.interrupted += 1 }
            } else if !run.status.isActive {
                // Finished, failed, cancelled or set aside all count: a cancelled review must not restart at the next
                // poll. A sweep's run counts too, so that a failed sweep isn't retried as if autopilot hadn't tried.
                result.made = true
            }
        }
        return result
    }

    /// A run is at a content when it recorded that fingerprint, or, if it never got as far as computing one, the head.
    static func sameContent(_ run: RunRecord, as record: PRRecord, fingerprint: String) -> Bool {
        if let recorded = run.fingerprint { return recorded == fingerprint }
        return run.headSha == record.headSha
    }

    /// Someone other than the author approved after the content last changed, so at this content: GitHub doesn't tell
    /// which commit a review was of, and a rebase leaves `contentChangedAt` as it was. The user's own approval counts.
    static func isApproved(_ record: PRRecord) -> Bool {
        let since = record.contentChangedAt ?? .distantPast
        var verdicts: [String: (state: String, at: Date)] = [:]
        let reviews = (record.detail?.reviews ?? []).sorted { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
        for review in reviews where review.author.caseInsensitiveCompare(record.author) != .orderedSame {
            switch review.state {
            case "APPROVED", "CHANGES_REQUESTED": verdicts[review.author.lowercased()] = (review.state, review.submittedAt ?? .distantPast)
            case "DISMISSED": verdicts[review.author.lowercased()] = nil
            default: break
            }
        }
        return verdicts.values.contains { $0.state == "APPROVED" && $0.at >= since }
    }

    // MARK: The daily limit

    /// Automatic reviews started in the local calendar day of `now`: autopilot's rows, so a restart doesn't reset it.
    /// A run a quit or crash cut short isn't counted. A sweep's runs aren't either: a sweep ignores the limit.
    public static func startedToday(_ runs: [RunRecord], now: Date, calendar: Calendar = .current) -> Int {
        runs.count {
            $0.trigger == .autopilot && $0.status != .interrupted && calendar.isDate($0.startedAt, inSameDayAs: now)
        }
    }

    /// The candidates the daily limit allows to start now, oldest first, and those left for the next poll.
    public static func startable(
        _ candidates: [Candidate], limit: Int?, startedToday: Int
    ) -> (start: [Candidate], deferred: [Candidate]) {
        guard let limit else { return (candidates, []) }
        let room = max(0, limit - startedToday)
        return (Array(candidates.prefix(room)), Array(candidates.dropFirst(room)))
    }
}

/// What a sweep's sheet says before the user starts it (SPEC §11): the pull requests by repository, and what happens to
/// each repository's findings.
public struct SweepPlan: Equatable, Sendable {
    public enum Findings: Equatable, Sendable {
        /// Posted as soon as the review validates.
        case posted
        /// Held in Ready to Post, by the repository's gate or the global one.
        case readyToPost
    }

    public struct Group: Equatable, Sendable, Identifiable {
        public var repoKey: String
        public var repoName: String
        public var prKeys: [String]
        public var findings: Findings
        public var id: String { repoKey }
    }

    public var groups: [Group]
    public var count: Int { groups.reduce(0) { $0 + $1.prKeys.count } }

    /// Groups in the order the repositories are listed in the settings, pull requests as given.
    public static func of(_ candidates: [Autopilot.Candidate], config: Config) -> SweepPlan {
        var groups: [Group] = []
        for repository in config.repositories {
            let key = RepoRef(repository).key
            let own = candidates.filter { $0.repoKey == key }.map(\.prKey)
            guard !own.isEmpty else { continue }
            let gated = config.autopilot(for: repository).gate
            groups.append(Group(repoKey: key, repoName: repository.name, prKeys: own, findings: gated ? .readyToPost : .posted))
        }
        return SweepPlan(groups: groups)
    }

    /// The sentence the sheet puts by a repository.
    public func summary(of group: Group) -> String {
        switch group.findings {
        case .posted: "Findings are posted when each review finishes."
        case .readyToPost: "Findings wait in Ready to Post."
        }
    }
}
