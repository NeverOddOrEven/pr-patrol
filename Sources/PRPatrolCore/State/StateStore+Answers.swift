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
    /// answered the thread. An item still waiting for an older reply is superseded. Returns nil when it made none.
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
}
