import Foundation
import GRDB

/// What Queue Autopilot reads and writes in the state database. Everything it decides is derived from these rows, so a
/// restart loses nothing (SPEC §3).
extension StateStore {
    /// The open pull requests of the given repositories with what the candidate rule needs, from one read.
    /// A session and a pending review of the user's aren't in the database: the caller fills those in.
    /// - Parameter replyLimit: Rounds on one thread of a repository (its key) before PR Patrol stops answering it.
    public func autopilotPullRequests(
        repoKeys: Set<String>, replyLimit: (String) -> Int = { _ in ThreadRounds.defaultLimit }
    ) throws -> [Autopilot.PullRequest] {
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
            let viewers = Dictionary(
                try RepoRecord.filter(repoKeys.contains(Column("key"))).fetchAll(db).map { ($0.key, $0.viewerLogin) },
                uniquingKeysWith: { first, _ in first }
            )
            return records.map { record in
                Autopilot.PullRequest(
                    record: record, preferences: preferences[record.key], runs: runs[record.key] ?? [],
                    heldRunIDs: Set((held[record.key] ?? []).compactMap(\.runId)), openThreads: openThreads[record.key]?.count ?? 0,
                    waitingReplies: Autopilot.waitingReplies(
                        record: record, tracked: openThreads[record.key] ?? [], runs: runs[record.key] ?? [],
                        viewer: viewers[record.repoKey] ?? nil, limit: replyLimit(record.repoKey)
                    )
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

/// Held `review` rows (SPEC §8.1): findings that would have posted on their own and didn't.
extension StateStore {
    /// Keeps a row's changed reason, detail and retry fields.
    public func update(_ heldPost: HeldPostRecord) throws {
        try database.write { try heldPost.update($0) }
    }

    /// The waiting `review` row of a run, if it has one. A run has at most one.
    public func waitingReview(runID: String) throws -> HeldPostRecord? {
        try database.read { db in
            try HeldPostRecord
                .filter(Column("runId") == runID && Column("kind") == HeldPostKind.review.rawValue
                    && Column("status") == HeldPostStatus.waiting.rawValue)
                .fetchOne(db)
        }
    }

    /// Settles a run's waiting `review` row: its findings went out, or it was closed.
    public func settleHeldReview(runID: String, as status: HeldPostStatus, at date: Date) throws {
        try database.write { db in
            try db.execute(
                sql: "UPDATE heldPosts SET status = ?, settledAt = ? WHERE runId = ? AND kind = ? AND status = ?",
                arguments: [status.rawValue, date, runID, HeldPostKind.review.rawValue, HeldPostStatus.waiting.rawValue]
            )
        }
    }

    /// Marks a run's waiting `review` row as still owing thread replies, though the run itself counts as posted.
    public func markHeldReviewOwesReplies(runID: String) throws {
        try database.write { db in
            try db.execute(
                sql: "UPDATE heldPosts SET payload = ? WHERE runId = ? AND kind = ? AND status = ?",
                arguments: [HeldPostRecord.owesReplies, runID, HeldPostKind.review.rawValue, HeldPostStatus.waiting.rawValue]
            )
        }
    }

    /// A later automatic run of the pull request has posted or been held, so the findings an older automatic run held
    /// are stale. Its row becomes `superseded`, and a run still waiting is closed as superseded: not dismissed, and
    /// without marking the pull request reviewed. One the user started is never stale.
    public func supersedeHeldReviews(prKey: String, olderThan run: RunRecord, at date: Date) throws {
        try database.write { db in
            let rows = try HeldPostRecord
                .filter(Column("prKey") == prKey && Column("kind") == HeldPostKind.review.rawValue
                    && Column("status") == HeldPostStatus.waiting.rawValue && Column("runId") != run.id)
                .fetchAll(db)
            for row in rows {
                guard let runID = row.runId, var older = try RunRecord.fetchOne(db, key: runID),
                      older.trigger.isAutomatic, older.startedAt < run.startedAt else { continue }
                if older.closedAs == nil, older.status == .findingsReady {
                    older.closedAs = .superseded
                    older.status = .finished
                    try older.update(db)
                }
                try db.execute(
                    sql: "UPDATE heldPosts SET status = ?, settledAt = ? WHERE id = ? AND status = ?",
                    arguments: [HeldPostStatus.superseded.rawValue, date, row.id, HeldPostStatus.waiting.rawValue]
                )
            }
        }
    }

    /// At start: closes the items still waiting on a pull request that isn't open. A poll settles them when it sees
    /// the pull request close, so these are ones queued after that.
    /// - Returns: How many rows were closed.
    @discardableResult
    public func closeHeldPostsOfClosedPRs(at date: Date) throws -> Int {
        try database.write { db in
            try db.execute(
                sql: """
                    UPDATE heldPosts SET status = ?, settledAt = ?
                    WHERE status = ? AND prKey IN (SELECT key FROM prs WHERE state != ?)
                    """,
                arguments: [HeldPostStatus.closed.rawValue, date, HeldPostStatus.waiting.rawValue, PullRequestState.open.rawValue]
            )
            return db.changesCount
        }
    }

    /// At start: a kill between a post and the settling of its row leaves a waiting row for a run that did post, or that
    /// was closed. A `confidenceFloor` row waits for findings its run didn't post, and one that owes replies for
    /// those, so a posted run doesn't settle either.
    /// - Returns: How many rows were settled.
    @discardableResult
    public func settleStaleHeldReviews(at date: Date) throws -> Int {
        try database.write { db in
            var settled = 0
            let rows = try HeldPostRecord
                .filter(Column("kind") == HeldPostKind.review.rawValue && Column("status") == HeldPostStatus.waiting.rawValue)
                .fetchAll(db)
            for row in rows {
                guard let runID = row.runId, let run = try RunRecord.fetchOne(db, key: runID) else { continue }
                let status: HeldPostStatus?
                if run.closedAs == .superseded {
                    status = .superseded
                } else if run.closedAs != nil && run.closedAs != .posted {
                    status = .closed
                } else if run.status == .posted && row.reason != .confidenceFloor && row.payload != HeldPostRecord.owesReplies {
                    status = .posted
                } else {
                    status = nil
                }
                guard let status else { continue }
                try db.execute(
                    sql: "UPDATE heldPosts SET status = ?, settledAt = ? WHERE id = ? AND status = ?",
                    arguments: [status.rawValue, date, row.id, HeldPostStatus.waiting.rawValue]
                )
                settled += 1
            }
            return settled
        }
    }
}
