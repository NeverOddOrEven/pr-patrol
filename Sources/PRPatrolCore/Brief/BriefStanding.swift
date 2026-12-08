import Foundation
import GRDB

/// Which brief a pull request shows, and where it stands (SPEC §11, the Brief).
public struct BriefStanding: Equatable, Sendable {
    /// The newest run on the pull request that wrote a brief, valid or not.
    public var run: RunRecord?
    /// A newer review is under way and hasn't written its brief yet.
    public var writing: Bool
    /// The run that wrote the brief is still going.
    public var running: Bool
    /// The newest review finished without writing one, so a review would bring one.
    public var newestWroteNone: Bool
    /// The pull request's content has changed since the brief was written. A rebase doesn't count.
    public var stale: Bool

    public init(_ overview: PROverview) {
        let pr = overview.pr
        run = overview.briefRun
        let newest = overview.newestReview
        writing = newest.map { $0.brief == true && $0.status.isActive && $0.briefState == BriefState.none } ?? false
        running = run?.status.isActive == true
        newestWroteNone = newest.map { !$0.status.isActive && $0.briefState != .valid && $0.briefState != .invalid } ?? true
        stale = run.map { Self.changed(since: $0, pr: pr) } ?? false
    }

    static func changed(since run: RunRecord, pr: PRRecord) -> Bool {
        if let then = run.fingerprint, let now = pr.diffFingerprint { return then != now }
        return run.headSha != pr.headSha
    }

    /// The run whose brief describes the pull request as it is now, when that brief is valid: the only one rows and
    /// Approve speak from.
    public var current: RunRecord? {
        guard let run, run.briefState == .valid, !stale else { return nil }
        return run
    }

    /// "2 claims not found · split proposed", from the brief of the current content. Nil when it has neither.
    public var rowLine: String? {
        guard let current else { return nil }
        var parts: [String] = []
        if let count = current.claimsNotFound, count > 0 { parts.append("\(count) claim\(count == 1 ? "" : "s") not found") }
        if current.splitProposed == true { parts.append("split proposed") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "Not yet looked at: V2 (migration), V4 (concurrency)", for the verify-yourself items not opened yet.
    public static func notYetLookedAt(_ document: BriefDocument, seen: Set<String>) -> String? {
        let open = document.verify.filter { !seen.contains($0.id) }
        guard !open.isEmpty else { return nil }
        return "Not yet looked at: " + open.map { "\($0.id) (\($0.why.label))" }.joined(separator: ", ")
    }
}

/// A verify-yourself item someone opened, for one run's brief.
public struct BriefViewRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "briefViews"
    public var runId: String
    public var itemId: String
    public var seenAt: Date

    public init(runId: String, itemId: String, seenAt: Date) {
        self.runId = runId
        self.itemId = itemId
        self.seenAt = seenAt
    }
}
