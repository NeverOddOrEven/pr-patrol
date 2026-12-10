import Foundation
import GRDB

public struct RepoRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "repos"
    public var key: String
    public var host: String
    public var name: String
    public var lastPollAt: Date?
    public var lastError: String?
    public var viewerLogin: String?
    public var viewerPermission: String?
}

public struct PRRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord, Identifiable {
    public static let databaseTableName = "prs"
    public var key: String
    public var repoKey: String
    public var host: String
    public var repo: String
    public var number: Int
    public var title: String
    public var url: String
    public var author: String
    public var isMine: Bool
    public var headSha: String
    public var headRef: String
    public var baseRef: String
    public var baseSha: String
    public var headRepository: String?
    public var isDraft: Bool
    public var labels: [String]
    public var state: PullRequestState
    /// When a poll first found it closed or merged.
    public var closedAt: Date?
    public var eligible: Bool
    public var exclusion: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var reviewDecision: String?
    /// The latest discussion fetched, if any.
    public var detail: PullRequestDetail?
    public var diffFingerprint: String?
    /// How big the change is and which sensitive files it touches, from the same pass as the fingerprint.
    public var diffSummary: DiffSummary?
    public var lastSeenFingerprint: String?
    public var lastReviewedFingerprint: String?
    public var lastReviewedSha: String?
    /// The head and base the fingerprint was computed for.
    public var fingerprintedRevision: String?
    /// When a poll first saw it eligible. Set once.
    public var eligibleSince: Date?
    /// How the branch stands against its base, for the head and base it names.
    public var branchStatus: BranchStatus?
    /// When a poll last found the change content (the diff fingerprint) different from before, which is what Queue
    /// Autopilot's settle time counts from. A rebase leaves the fingerprint, and so this, as it was. Nil until the
    /// first poll that fingerprints it: commit dates can be anything, so the real last push isn't trusted.
    public var contentChangedAt: Date?

    public var id: String { key }

    public var ref: PRRef {
        let parts = repo.split(separator: "/", maxSplits: 1).map(String.init)
        return PRRef(repo: RepoRef(host: host, owner: parts[0], name: parts.count > 1 ? parts[1] : ""), number: number)
    }

    public init(ref: PRRef, summary: PullRequestSummary, eligibility: Eligibility) {
        key = ref.key
        repoKey = ref.repo.key
        host = ref.repo.host
        repo = ref.repo.fullName
        number = ref.number
        title = summary.title
        url = summary.url
        author = summary.author
        isMine = eligibility.isMine
        headSha = summary.headOid
        headRef = summary.headRefName
        baseRef = summary.baseRefName
        baseSha = summary.baseOid
        headRepository = summary.headRepository
        isDraft = summary.isDraft
        labels = summary.labels
        state = .open
        eligible = eligibility.isEligible
        exclusion = eligibility.exclusion
        createdAt = summary.createdAt
        updatedAt = summary.updatedAt
        reviewDecision = summary.reviewDecision
    }

    public var revision: String { "\(headSha) \(baseRef)" }
}

public struct ThreadRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "threads"
    public var threadId: String
    public var prKey: String
    public var origin: ThreadOrigin
    public var isResolved: Bool
    public var lastCommentId: String?
    public var resolvedByPRPatrol: Bool
    /// Set once the quoted code of a PR Patrol finding has changed, after which a match is a new problem.
    public var quoteChanged: Bool

    public init(
        threadId: String, prKey: String, origin: ThreadOrigin, isResolved: Bool,
        lastCommentId: String? = nil, resolvedByPRPatrol: Bool = false, quoteChanged: Bool = false
    ) {
        self.threadId = threadId
        self.prKey = prKey
        self.origin = origin
        self.isResolved = isResolved
        self.lastCommentId = lastCommentId
        self.resolvedByPRPatrol = resolvedByPRPatrol
        self.quoteChanged = quoteChanged
    }
}

public struct EventRecord: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord, Identifiable {
    public static let databaseTableName = "events"
    public var id: Int64?
    public var prKey: String
    public var type: EventType
    public var actor: String?
    public var summary: String
    public var threadId: String?
    public var createdAt: Date
    public var seenAt: Date?

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public enum RunStatus: String, Codable, Sendable {
    case preparing, queued, running, findingsReady, posted, finished, failed, cancelled
    /// PR Patrol quit or crashed while it was going. Not a failure of the review, so it doesn't count as an attempt.
    case interrupted

    public var isActive: Bool { self == .preparing || self == .queued || self == .running }
}

/// Who started a run, in the order a queue serves them: the user's own first, then a sweep the user asked for, then
/// autopilot's. Closed-loop's follow-up runs are autopilot's; House Standards' metrics filter by it.
public enum RunTrigger: String, Codable, Sendable, CaseIterable {
    case manual, sweep, autopilot

    /// Smaller goes first when a place frees up.
    public var priority: Int {
        switch self {
        case .manual: 0
        case .sweep: 1
        case .autopilot: 2
        }
    }

    /// Started by PR Patrol itself, or by a click that runs autopilot's reviews early.
    public var isAutomatic: Bool { self != .manual }

    /// Who started a run, as History and the Findings header say it.
    public var title: String {
        switch self {
        case .manual: "You"
        case .sweep: "Sweep"
        case .autopilot: "Autopilot"
        }
    }
}

/// How a run's findings were dealt with, other than by being posted by someone's own hand elsewhere.
public enum RunClosure: String, Codable, Sendable {
    /// The findings went to GitHub, or a pending review holds them.
    case posted
    /// Someone looked at the findings and chose to send none.
    case nothingToPost
    /// The run ended with a valid findings file that had no findings and no resolutions.
    case noFindings
    /// A later automatic review of the pull request posted or was held, so these findings were set aside. Not
    /// dismissed: they can be raised again.
    case superseded
}

public struct RunRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord, Identifiable {
    public static let databaseTableName = "runs"
    public var id: String
    public var prKey: String
    public var harnessId: String
    public var harnessSha: String
    public var agent: AgentKind
    public var mode: SessionMode
    public var sessionId: String?
    public var modelRequested: String?
    public var modelReported: String?
    public var effort: String
    public var context: String
    public var postMode: PostMode
    public var status: RunStatus
    public var startedAt: Date
    public var endedAt: Date?
    public var headSha: String
    public var reviewId: Int?
    public var error: String?
    /// What was chosen for this run in particular.
    public var overrides: SettingsOverride?
    /// How the run stood before it was last continued in a terminal, which is where it returns if
    /// nothing new comes of that session. Kept afterwards as the sign that someone was present
    /// for what the run wrote last.
    public var beforeResume: Standing?
    /// The change fingerprint of the head this run reviewed, kept so that marking the PR reviewed
    /// later (when posting) records what the run saw and not what the PR has become.
    public var fingerprint: String?
    /// Set once the run's findings are dealt with; until then they are waiting.
    public var closedAs: RunClosure?
    /// Base-branch instruction files switched off for this run, kept so that retrying or continuing it gives the agent the same files.
    public var excludedInstructions: [String]?
    /// Whether the review was told about the PR's stack. Nil for runs made before it could be.
    public var stackAware: Bool?
    /// Whether the review was asked for a Change Brief. Nil for runs made before it could be.
    public var brief: Bool?
    /// What became of the brief, as of its latest version.
    public var briefState: BriefState?
    /// From the latest valid brief, so that a list can show its signal without reading files.
    public var claimsNotFound: Int?
    public var claimsPartial: Int?
    public var splitProposed: Bool?
    /// For a review in a Review Stack session: the run id of the member whose worktree the agent ran in. Every member's
    /// run carries it, that one's included, so that continuing any of them continues the whole session.
    public var sessionGroup: String?
    /// What posting this run's findings last did, or why it didn't happen: GitHub's words after a failure, the pending
    /// review in the way, a head that moved. Shown with the findings until the next outcome replaces it.
    public var postNote: String?
    public var postNoteAt: Date?
    /// The digest of the findings whose banner was dismissed; findings that differ bring the banner back.
    public var bannerDismissed: String?
    /// Who started it. Runs from before this was kept are the user's.
    public var trigger = RunTrigger.manual
    /// Set when a quit or crash found it still waiting for a place or being prepared, so that it spent nothing and may
    /// be started again. A run that was running isn't: it spent tokens, and what it found is kept.
    public var startedNothing: Bool?
    /// The run that took this one's place when PR Patrol started again, so that it isn't put back twice.
    public var replacedBy: String?
    /// What its findings held when they arrived, so that a list can say how bad without reading the file: how many
    /// findings, the worst severity and how many have it, and how a re-check settled the threads it was asked about.
    public var findingCount: Int?
    public var worstSeverity: Severity?
    public var worstCount: Int?
    public var fixedCount: Int?
    public var stillPresentCount: Int?
    /// For a review run handed replies to answer: per thread, the newest comment it was asked about. Written when the run
    /// reads its threads, so that the same reply isn't asked about again (`ThreadRounds.answeredUpTo`). Nil when it wasn't
    /// handed any.
    public var repliesAsked: [String: String]?
    /// How many authors' replies its post answered on its own, as resolve answers: what Your Move says autopilot did.
    public var answeredCount: Int?

    /// Keeps the summary of the latest findings the run wrote.
    public mutating func summarize(_ document: FindingsDocument) {
        findingCount = document.findings.count
        let worst = document.findings.map(\.severity).min { Severity.allCases.firstIndex(of: $0)! < Severity.allCases.firstIndex(of: $1)! }
        worstSeverity = worst
        worstCount = worst.map { worst in document.findings.count { $0.severity == worst } }
        fixedCount = document.resolutions.count { $0.status == .fixed || $0.status == .fixedLater }
        stillPresentCount = document.resolutions.count { $0.status == .stillPresent }
    }

    public struct Standing: Codable, Equatable, Sendable {
        public var status: RunStatus
        public var endedAt: Date?
        public var error: String?

        public init(status: RunStatus, endedAt: Date? = nil, error: String? = nil) {
            self.status = status
            self.endedAt = endedAt
            self.error = error
        }
    }

    /// Whether this run's ending marks the pull request reviewed at the content it saw. An automatic re-check doesn't:
    /// it says nothing about new code, so the pull request stays "updated since your review" (Queue Autopilot).
    public var marksReviewed: Bool { !(trigger.isAutomatic && harnessId == HarnessTemplate.recheckID) }

    /// Whether the run saw the content the pull request has now.
    public func isCurrent(for pr: PRRecord) -> Bool {
        if let fingerprint, let current = pr.diffFingerprint { return fingerprint == current }
        return headSha == pr.headSha
    }

    /// Whether the run's findings are waiting for the user, or held for them, at the content `fingerprint` names. A run
    /// made at older content that PR Patrol started itself is stale: a fresh review replaces it (Superseded).
    /// The user's own run never goes stale: they are in the middle of it.
    public func isWaiting(atContent fingerprint: String?, head: String) -> Bool {
        guard status == .findingsReady else { return false }
        guard trigger.isAutomatic else { return true }
        if let recorded = self.fingerprint, let fingerprint { return recorded == fingerprint }
        return headSha == head
    }

    /// Whether the run is in a terminal at the moment, having finished once already.
    public var isResumed: Bool { status.isActive && beforeResume != nil }
    /// Whether someone was at a terminal for the findings the run wrote last.
    public var wasAttended: Bool { mode == .interactive || beforeResume != nil }

    public init(
        id: String, prKey: String, harnessId: String, harnessSha: String = "", agent: AgentKind,
        mode: SessionMode, sessionId: String? = nil, modelRequested: String? = nil, effort: String = "high",
        context: String = "default", postMode: PostMode = .comment, status: RunStatus = .preparing,
        startedAt: Date, headSha: String
    ) {
        self.id = id
        self.prKey = prKey
        self.harnessId = harnessId
        self.harnessSha = harnessSha
        self.agent = agent
        self.mode = mode
        self.sessionId = sessionId
        self.modelRequested = modelRequested
        self.effort = effort
        self.context = context
        self.postMode = postMode
        self.status = status
        self.startedAt = startedAt
        self.headSha = headSha
    }
}

public enum BriefState: String, Codable, Sendable {
    /// None has arrived yet, or none came.
    case none
    case valid
    /// The latest version isn't valid; the reason is with the run's brief.
    case invalid
}

public enum BranchSessionStatus: String, Codable, Sendable {
    case running, ended
    /// Still running when PR Patrol quit or crashed, or found left behind in a worktree.
    case interrupted
}

/// A session on a pull request's branch (Open Session, Fix, Fix Stack, Rebase, Split into Stack): not a review, so it
/// changes nothing a review decides, but kept so that it can be found and continued after it ends or PR Patrol quits.
public struct BranchSessionRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord, Identifiable {
    public static let databaseTableName = "branchSessions"
    public var id: String
    /// The pull request whose terminal shows it, and whose worktree it runs in.
    public var prKey: String
    /// Every pull request it holds, that one first.
    public var prKeys: [String]
    public var kind: SessionKind
    public var agent: AgentKind
    /// The agent's own session id, for tools that take one at the start.
    public var sessionId: String?
    public var model: String?
    public var effort: String
    public var context: String
    /// The branch worktrees it works in, the one it runs in first.
    public var worktrees: [String]
    public var status: BranchSessionStatus
    public var startedAt: Date
    public var endedAt: Date?
    public var exitStatus: Int?
    /// The head of each pull request it may push to, on GitHub, when it started. Kept until what it moved has been
    /// followed up in the stack, whether it ended in front of the app or a quit came first; empty once that is done.
    public var startHeads: [String: String] = [:]

    public init(
        id: String, prKey: String, prKeys: [String], kind: SessionKind, agent: AgentKind, sessionId: String?, model: String?,
        effort: String, context: String, worktrees: [String], status: BranchSessionStatus = .running, startedAt: Date,
        startHeads: [String: String] = [:]
    ) {
        self.startHeads = startHeads
        self.id = id
        self.prKey = prKey
        self.prKeys = prKeys
        self.kind = kind
        self.agent = agent
        self.sessionId = sessionId
        self.model = model
        self.effort = effort
        self.context = context
        self.worktrees = worktrees
        self.status = status
        self.startedAt = startedAt
    }
}

extension RunRecord {
    /// Records what the latest version of the run's brief came to.
    public mutating func noteBrief(_ document: BriefDocument?) {
        briefState = document == nil ? .invalid : .valid
        claimsNotFound = document?.notFound.count
        claimsPartial = document?.partial.count
        splitProposed = document.map { $0.split != nil }
    }
}

public enum FindingStatus: String, Codable, Sendable {
    case posted, overflow, skipped, duplicate, dismissed, triagedOut
}

/// A GitHub user's profile name as last looked up, so that people show by name. Host and login are lowercase.
public struct PersonRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "people"
    public var host: String
    public var login: String
    /// Nil when the user has no name set, or the login isn't a user's.
    public var name: String?
    public var checkedAt: Date

    public init(host: String, login: String, name: String?, checkedAt: Date) {
        self.host = host.lowercased()
        self.login = login.lowercased()
        self.name = name
        self.checkedAt = checkedAt
    }
}

/// A finding the user said not to raise again on a pull request. It matches by fingerprint, which comes from the
/// path, category and quoted code, so it lapses on its own once that code changes. Nothing about it goes to GitHub.
public struct DismissalRecord: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord, Identifiable {
    public static let databaseTableName = "dismissals"
    public var id: Int64?
    public var prKey: String
    public var fingerprint: String
    public var path: String
    public var quote: String
    public var findingText: String
    public var reason: String?
    public var runId: String
    public var createdAt: Date
    public var undoneAt: Date?

    public var isActive: Bool { undoneAt == nil }

    public init(
        prKey: String, fingerprint: String, path: String, quote: String, findingText: String, reason: String? = nil,
        runId: String, createdAt: Date
    ) {
        self.prKey = prKey
        self.fingerprint = fingerprint
        self.path = path
        self.quote = quote
        self.findingText = findingText
        self.reason = reason
        self.runId = runId
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public struct FindingRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "findings"
    public var runId: String
    public var findingId: String
    public var prKey: String
    public var fingerprint: String
    public var path: String
    public var requestedLine: Int
    public var postedLine: Int?
    public var anchorCorrected: Bool
    public var severity: Severity
    public var category: String
    public var quote: String
    public var status: FindingStatus
    public var commentId: Int?
    public var threadId: String?

    public init(
        runId: String, findingId: String, prKey: String, fingerprint: String, path: String,
        requestedLine: Int, postedLine: Int? = nil, anchorCorrected: Bool = false, severity: Severity,
        category: String, quote: String, status: FindingStatus, commentId: Int? = nil, threadId: String? = nil
    ) {
        self.runId = runId
        self.findingId = findingId
        self.prKey = prKey
        self.fingerprint = fingerprint
        self.path = path
        self.requestedLine = requestedLine
        self.postedLine = postedLine
        self.anchorCorrected = anchorCorrected
        self.severity = severity
        self.category = category
        self.quote = quote
        self.status = status
        self.commentId = commentId
        self.threadId = threadId
    }
}
