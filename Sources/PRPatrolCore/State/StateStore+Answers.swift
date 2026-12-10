import Foundation
import GRDB

/// What Closed-loop's held answers read and write. Each is one transaction, so two sweeps can't make an item twice.
extension StateStore {
    /// A pull request's items of one kind for one thread, oldest first.
    public func heldPosts(prKey: String, kind: HeldPostKind, threadId: String) throws -> [HeldPostRecord] {
        try database.read { db in
            try HeldPostRecord
                .filter(Column("prKey") == prKey && Column("kind") == kind.rawValue && Column("threadId") == threadId)
                .order(Column("createdAt"), Column("id")).fetchAll(db)
        }
    }

    /// Every waiting item of a kind, oldest first.
    public func waitingHeldPosts(kind: HeldPostKind) throws -> [HeldPostRecord] {
        try database.read { db in
            try HeldPostRecord
                .filter(Column("kind") == kind.rawValue && Column("status") == HeldPostStatus.waiting.rawValue)
                .order(Column("createdAt"), Column("id")).fetchAll(db)
        }
    }

    /// Makes the item for a run's answer to a thread, unless one is there already for the run, or a newer run has
    /// answered the thread. An item still waiting for an older reply is superseded, and so is a fix session's answer that
    /// began before the run did; one from a session that began after it makes this answer obsolete. Returns nil when it
    /// made none.
    public func insertAnswer(_ item: HeldPostRecord, runStartedAt: Date, at date: Date) throws -> HeldPostRecord? {
        guard let threadId = item.threadId, let runId = item.runId else { return nil }
        return try database.write { db in
            let existing = try HeldPostRecord
                .filter(Column("prKey") == item.prKey && Column("kind") == item.kind.rawValue && Column("threadId") == threadId)
                .fetchAll(db)
            if existing.contains(where: { $0.runId == runId }) { return nil }
            for other in existing {
                guard let otherRun = other.runId, let started = try RunRecord.fetchOne(db, key: otherRun)?.startedAt else { continue }
                if started > runStartedAt { return nil }
            }
            var fixAnswers: [Int64] = []
            for fix in try HeldPostRecord
                .filter(Column("prKey") == item.prKey && Column("kind") == HeldPostKind.resolution.rawValue && Column("threadId") == threadId
                    && Column("status") == HeldPostStatus.waiting.rawValue)
                .fetchAll(db) {
                guard let id = fix.id, let session = ResolutionPayload(json: fix.payload)?.sessionID,
                      let started = try BranchSessionRecord.fetchOne(db, key: session)?.startedAt else { continue }
                if started > runStartedAt { return nil }
                fixAnswers.append(id)
            }
            for id in fixAnswers {
                try db.execute(
                    sql: "UPDATE heldPosts SET status = ?, settledAt = ? WHERE id = ?",
                    arguments: [HeldPostStatus.superseded.rawValue, date, id]
                )
            }
            try db.execute(
                sql: "UPDATE heldPosts SET status = ?, settledAt = ? WHERE prKey = ? AND kind = ? AND threadId = ? AND status = ?",
                arguments: [HeldPostStatus.superseded.rawValue, date, item.prKey, item.kind.rawValue, threadId, HeldPostStatus.waiting.rawValue]
            )
            var record = item
            try record.insert(db)
            return record
        }
    }

    /// Runs that were handed replies to answer and ended on their own, newest last: the ones whose answers may still
    /// need their items made.
    public func runsHandedReplies() throws -> [RunRecord] {
        try database.read { db in
            try RunRecord
                .filter(
                    Column("repliesAsked") != nil
                        && [RunStatus.findingsReady, .posted, .finished].map(\.rawValue).contains(Column("status"))
                )
                .order(Column("startedAt"), Column("id")).fetchAll(db)
        }
    }

    /// Keeps what a post of an item has done so far, without touching its status: a poll may settle the item meanwhile.
    public func updateHeldPost(id: Int64, payload: String?, detail: String?) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE heldPosts SET payload = ?, detail = ? WHERE id = ?", arguments: [payload, detail, id])
        }
    }

    /// Changes an item's kept text, if it still waits. Returns whether it did.
    @discardableResult
    public func editHeldPost(id: Int64, body: String?) throws -> Bool {
        try database.write { db in
            try db.execute(
                sql: "UPDATE heldPosts SET editedBody = ? WHERE id = ? AND status = ?",
                arguments: [body, id, HeldPostStatus.waiting.rawValue]
            )
            return db.changesCount > 0
        }
    }

    // MARK: Post-fix answers

    /// Fix and Fix Stack sessions of any pull request, newest first.
    public func branchSessions(kinds: Set<SessionKind>) throws -> [BranchSessionRecord] {
        try database.read { db in
            try BranchSessionRecord.order(Column("startedAt").desc, Column("id").desc).fetchAll(db)
        }.filter { kinds.contains($0.kind) }
    }

    /// The sessions that held a pull request, whichever it was shown on: a Fix Stack session holds each of its pull
    /// requests but belongs to the lowest.
    public func branchSessions(holding prKey: String) throws -> [BranchSessionRecord] {
        try database.read { db in
            try BranchSessionRecord.order(Column("startedAt").desc, Column("id").desc).fetchAll(db)
        }.filter { $0.prKey == prKey || $0.prKeys.contains(prKey) }
    }

    /// Makes the item for a fix session's answer to a thread, unless it would only say again what the session already
    /// said there. Returns nil when it made none.
    /// - An item of the same session still waiting with a different answer is superseded: the session was continued and
    ///   wrote its file again. One already posted, or one with the same answer whatever became of it (closed by the user,
    ///   or superseded by a newer answer), is left as it is and this makes none.
    /// - A waiting item of an older session, and a waiting counter or concession from a run that began before the session,
    ///   is superseded too. A newer session's item, or a counter or concession from a run that began after it, stands,
    ///   and this makes none.
    public func insertResolution(_ item: HeldPostRecord, sessionStartedAt: Date, at date: Date) throws -> HeldPostRecord? {
        guard let threadId = item.threadId, let new = ResolutionPayload(json: item.payload) else { return nil }
        return try database.write { db in
            let existing = try HeldPostRecord
                .filter(Column("prKey") == item.prKey && Column("threadId") == threadId)
                .fetchAll(db)
            var supersede: [Int64] = []
            for other in existing {
                guard let otherID = other.id else { continue }
                switch other.kind {
                case .resolution:
                    guard let old = ResolutionPayload(json: other.payload) else { continue }
                    if old.sessionID == new.sessionID {
                        if other.status == .posted || old.saysTheSame(as: new) { return nil }
                        if other.status == .waiting { supersede.append(otherID) }
                    } else if other.status == .waiting {
                        let started = try BranchSessionRecord.fetchOne(db, key: old.sessionID)?.startedAt ?? .distantPast
                        if started > sessionStartedAt { return nil }
                        supersede.append(otherID)
                    }
                case .reply:
                    guard other.status == .waiting else { continue }
                    let started = try other.runId.flatMap { try RunRecord.fetchOne(db, key: $0)?.startedAt } ?? .distantPast
                    if started > sessionStartedAt { return nil }
                    supersede.append(otherID)
                default:
                    continue
                }
            }
            for id in supersede {
                try db.execute(
                    sql: "UPDATE heldPosts SET status = ?, settledAt = ? WHERE id = ?",
                    arguments: [HeldPostStatus.superseded.rawValue, date, id]
                )
            }
            var record = item
            try record.insert(db)
            return record
        }
    }

    /// The `resolution` items a session made, oldest first, whatever became of them.
    public func resolutionItems(sessionID: String) throws -> [HeldPostRecord] {
        try database.read { db in
            try HeldPostRecord.filter(Column("kind") == HeldPostKind.resolution.rawValue).order(Column("createdAt"), Column("id")).fetchAll(db)
        }.filter { ResolutionPayload(json: $0.payload)?.sessionID == sessionID }
    }
}
