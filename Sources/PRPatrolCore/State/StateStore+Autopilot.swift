import Foundation
import GRDB

/// What Queue Autopilot reads and writes in the state database. Everything it decides is derived from these rows, so a
/// restart loses nothing (SPEC §3).
extension StateStore {
    /// The open pull requests of the given repositories with what the candidate rule needs, from one read.
    /// A session and a pending review of the user's aren't in the database: the caller fills those in.
    public func autopilotPullRequests(repoKeys: Set<String>) throws -> [Autopilot.PullRequest] {
        try database.read { db in
            let records = try PRRecord
                .filter(repoKeys.contains(Column("repoKey")) && Column("state") == PullRequestState.open.rawValue)
                .fetchAll(db)
            guard !records.isEmpty else { return [] }
            let keys = records.map(\.key)
            let runs = Dictionary(grouping: try RunRecord.filter(keys.contains(Column("prKey"))).fetchAll(db), by: \.prKey)
            let preferences = Dictionary(
                uniqueKeysWithValues: try PRPreferences.filter(keys.contains(Column("prKey"))).fetchAll(db).map { ($0.prKey, $0) }
            )
            let openThreads = Dictionary(
                grouping: try ThreadRecord
                    .filter(keys.contains(Column("prKey")) && Column("origin") == ThreadOrigin.prpatrol.rawValue && Column("isResolved") == false)
                    .fetchAll(db),
                by: \.prKey
            )
            let held = Dictionary(
                grouping: try HeldPostRecord
                    .filter(keys.contains(Column("prKey")) && Column("kind") == HeldPostKind.review.rawValue
                        && Column("status") == HeldPostStatus.waiting.rawValue)
                    .fetchAll(db),
                by: \.prKey
            )
            return records.map { record in
                Autopilot.PullRequest(
                    record: record, preferences: preferences[record.key], runs: runs[record.key] ?? [],
                    heldRunIDs: Set((held[record.key] ?? []).compactMap(\.runId)), openThreads: openThreads[record.key]?.count ?? 0
                )
            }
        }
    }

    /// Runs that began at or after `date`, any pull request: the daily limit counts the autopilot ones among them.
    public func runs(startedSince date: Date) throws -> [RunRecord] {
        try database.read { try RunRecord.filter(Column("startedAt") >= date).fetchAll($0) }
    }

    /// Headless runs that a quit or crash found waiting for a place or being prepared, which nothing has taken the place
    /// of yet, newest last. A run that was running isn't among them: it spent tokens, and what it found is kept.
    public func runsToPutBack(endedSince date: Date) throws -> [RunRecord] {
        try database.read { db in
            try RunRecord
                .filter(
                    Column("status") == RunStatus.interrupted.rawValue && Column("startedNothing") == true
                        && Column("replacedBy") == nil && Column("mode") == SessionMode.headless.rawValue
                        && Column("endedAt") >= date
                )
                .order(Column("startedAt"), Column("id"))
                .fetchAll(db)
        }
    }

    /// Notes that `newRun` took the place of each of `runIDs`, so that none is put back again.
    public func markReplaced(_ runIDs: [String], by newRun: String) throws {
        try database.write { db in
            for id in runIDs {
                try db.execute(sql: "UPDATE runs SET replacedBy = ? WHERE id = ?", arguments: [newRun, id])
            }
        }
    }
}
