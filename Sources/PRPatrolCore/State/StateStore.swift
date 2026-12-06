import Foundation
import GRDB

/// A PR with what the list needs to show about it.
public struct PROverview: Equatable, Sendable, Identifiable {
    public var pr: PRRecord
    public var unseen: [EventRecord]
    public var latestRun: RunRecord?
    public var trackedThreads: [ThreadRecord]

    public var id: String { pr.key }
}

/// Everything PR Patrol remembers between launches (SPEC §12).
public actor StateStore {
    private let database: DatabaseQueue

    public init(path: URL) throws {
        database = try DatabaseQueue(path: path.path)
        try Self.migrator.migrate(database)
    }

    public init() throws {
        database = try DatabaseQueue()
        try Self.migrator.migrate(database)
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "repos") { t in
                t.primaryKey("key", .text)
                t.column("host", .text).notNull()
                t.column("name", .text).notNull()
                t.column("lastPollAt", .datetime)
                t.column("lastError", .text)
                t.column("viewerLogin", .text)
                t.column("viewerPermission", .text)
            }
            try db.create(table: "prs") { t in
                t.primaryKey("key", .text)
                t.column("repoKey", .text).notNull().indexed()
                for name in ["host", "repo", "title", "url", "author", "headSha", "headRef", "baseRef", "baseSha", "state"] {
                    t.column(name, .text).notNull()
                }
                t.column("number", .integer).notNull()
                t.column("isMine", .boolean).notNull()
                t.column("isDraft", .boolean).notNull()
                t.column("eligible", .boolean).notNull()
                t.column("labels", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
                for name in ["exclusion", "headRepository", "reviewDecision", "detail", "diffFingerprint",
                             "lastSeenFingerprint", "lastReviewedFingerprint", "lastReviewedSha", "fingerprintedRevision"] {
                    t.column(name, .text)
                }
            }
            try db.create(table: "runs") { t in
                t.primaryKey("id", .text)
                t.column("prKey", .text).notNull().indexed()
                for name in ["harnessId", "harnessSha", "agent", "mode", "effort", "context", "postMode", "status", "headSha"] {
                    t.column(name, .text).notNull()
                }
                t.column("sessionId", .text)
                t.column("modelRequested", .text)
                t.column("modelReported", .text)
                t.column("startedAt", .datetime).notNull()
                t.column("endedAt", .datetime)
                t.column("reviewId", .integer)
                t.column("error", .text)
            }
            try db.create(table: "findings") { t in
                t.column("runId", .text).notNull()
                t.column("findingId", .text).notNull()
                t.column("prKey", .text).notNull().indexed()
                for name in ["fingerprint", "path", "severity", "category", "quote", "status"] {
                    t.column(name, .text).notNull()
                }
                t.column("requestedLine", .integer).notNull()
                t.column("postedLine", .integer)
                t.column("anchorCorrected", .boolean).notNull()
                t.column("commentId", .integer)
                t.column("threadId", .text)
                t.primaryKey(["runId", "findingId"])
            }
            try db.create(table: "threads") { t in
                t.primaryKey("threadId", .text)
                t.column("prKey", .text).notNull().indexed()
                t.column("origin", .text).notNull()
                t.column("isResolved", .boolean).notNull()
                t.column("lastCommentId", .text)
                t.column("resolvedByPRPatrol", .boolean).notNull()
                t.column("quoteChanged", .boolean).notNull()
            }
            try db.create(table: "events") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("prKey", .text).notNull().indexed()
                t.column("type", .text).notNull()
                t.column("actor", .text)
                t.column("summary", .text).notNull()
                t.column("threadId", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("seenAt", .datetime)
            }
            try db.create(table: "seenItems") { t in
                t.column("prKey", .text).notNull()
                t.column("itemId", .text).notNull()
                t.primaryKey(["prKey", "itemId"])
            }
        }
        migrator.registerMigration("v2") { db in
            try db.alter(table: "prs") { $0.add(column: "closedAt", .datetime) }
            try db.execute(sql: "UPDATE prs SET closedAt = updatedAt WHERE state != 'open'")
        }
        migrator.registerMigration("v3") { db in
            try db.alter(table: "runs") { $0.add(column: "overrides", .text) }
        }
        migrator.registerMigration("v4") { db in
            try db.alter(table: "runs") { $0.add(column: "beforeResume", .text) }
        }
        return migrator
    }

    // MARK: Repositories and pull requests

    public func repo(_ key: String) throws -> RepoRecord? {
        try database.read { try RepoRecord.fetchOne($0, key: key) }
    }

    public func repos() throws -> [RepoRecord] {
        try database.read { try RepoRecord.fetchAll($0) }
    }

    public func save(_ repo: RepoRecord) throws {
        try database.write { try repo.save($0) }
    }

    public func pr(_ key: String) throws -> PRRecord? {
        try database.read { try PRRecord.fetchOne($0, key: key) }
    }

    public func prs(inRepo repoKey: String) throws -> [PRRecord] {
        try database.read { try PRRecord.filter(Column("repoKey") == repoKey).fetchAll($0) }
    }

    public func allPRs() throws -> [PRRecord] {
        try database.read { try PRRecord.fetchAll($0) }
    }

    public func save(_ pr: PRRecord) throws {
        try database.write { try pr.save($0) }
    }

    /// Reads, changes, and writes a PR in one transaction.
    @discardableResult
    public func modifyPR(
        _ key: String, adding events: [PatrolEvent] = [], at date: Date = Date(),
        _ change: @Sendable (inout PRRecord) -> Void
    ) throws -> PRRecord? {
        try database.write { db in
            guard var record = try PRRecord.fetchOne(db, key: key) else { return nil }
            change(&record)
            try record.update(db)
            try Self.insert(events, prKey: key, at: date, db)
            return record
        }
    }

    /// Stores the result of a poll for one PR atomically, so an interrupted poll never loses an event.
    public func commit(
        pr: PRRecord, threads: [TrackedThread], seen: Set<String>, events: [PatrolEvent], at date: Date
    ) throws {
        try database.write { db in
            var pr = pr
            // A run can finish while the poll is in flight, and these are its to write.
            if let current = try PRRecord.fetchOne(db, key: pr.key) {
                pr.lastReviewedSha = current.lastReviewedSha
                pr.lastReviewedFingerprint = current.lastReviewedFingerprint
            }
            try pr.save(db)
            for thread in threads {
                var record = try ThreadRecord.fetchOne(db, key: thread.threadID)
                    ?? ThreadRecord(threadId: thread.threadID, prKey: pr.key, origin: thread.origin, isResolved: thread.isResolved)
                record.origin = thread.origin
                if !thread.isResolved { record.resolvedByPRPatrol = false }
                record.isResolved = thread.isResolved
                record.lastCommentId = pr.detail?.threads.first { $0.id == thread.threadID }?.comments.last?.id
                try record.save(db)
            }
            for item in seen {
                try db.execute(sql: "INSERT OR IGNORE INTO seenItems (prKey, itemId) VALUES (?, ?)", arguments: [pr.key, item])
            }
            try Self.insert(events, prKey: pr.key, at: date, db)
        }
    }

    public func seenItems(prKey: String) throws -> Set<String> {
        try database.read { db in
            try Set(String.fetchAll(db, sql: "SELECT itemId FROM seenItems WHERE prKey = ?", arguments: [prKey]))
        }
    }

    // MARK: Events

    private static func insert(_ events: [PatrolEvent], prKey: String, at date: Date, _ db: Database) throws {
        for event in events {
            var record = EventRecord(
                id: nil, prKey: prKey, type: event.type, actor: event.actor,
                summary: event.summary, threadId: event.threadID, createdAt: date, seenAt: nil
            )
            try record.insert(db)
        }
    }

    public func add(_ events: [PatrolEvent], prKey: String, at date: Date) throws {
        try database.write { try Self.insert(events, prKey: prKey, at: date, $0) }
    }

    public func events(prKey: String) throws -> [EventRecord] {
        try database.read { try EventRecord.filter(Column("prKey") == prKey).order(Column("id")).fetchAll($0) }
    }

    public func markSeen(prKey: String, at date: Date) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE events SET seenAt = ? WHERE prKey = ? AND seenAt IS NULL", arguments: [date, prKey])
        }
    }

    public func markAllSeen(at date: Date) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE events SET seenAt = ? WHERE seenAt IS NULL", arguments: [date])
        }
    }

    public func overviews() throws -> [PROverview] {
        try database.read { db in
            let unseen = Dictionary(grouping: try EventRecord.filter(Column("seenAt") == nil).order(Column("id")).fetchAll(db), by: \.prKey)
            let runs = Dictionary(grouping: try RunRecord.order(Column("startedAt")).fetchAll(db), by: \.prKey)
            let threads = Dictionary(grouping: try ThreadRecord.fetchAll(db), by: \.prKey)
            return try PRRecord.order(Column("updatedAt").desc).fetchAll(db).map {
                PROverview(pr: $0, unseen: unseen[$0.key] ?? [], latestRun: runs[$0.key]?.last, trackedThreads: threads[$0.key] ?? [])
            }
        }
    }

    // MARK: Threads

    public func threads(prKey: String) throws -> [ThreadRecord] {
        try database.read { try ThreadRecord.filter(Column("prKey") == prKey).fetchAll($0) }
    }

    public func save(_ thread: ThreadRecord) throws {
        try database.write { try thread.save($0) }
    }

    // MARK: Runs and findings

    public func save(_ run: RunRecord) throws {
        try database.write { try run.save($0) }
    }

    /// Reads, changes, and writes a run in one transaction.
    @discardableResult
    public func modifyRun(_ id: String, _ change: @Sendable (inout RunRecord) -> Void) throws -> RunRecord? {
        try database.write { db in
            guard var record = try RunRecord.fetchOne(db, key: id) else { return nil }
            change(&record)
            try record.update(db)
            return record
        }
    }

    public func run(_ id: String) throws -> RunRecord? {
        try database.read { try RunRecord.fetchOne($0, key: id) }
    }

    public func runs(prKey: String) throws -> [RunRecord] {
        try database.read { try RunRecord.filter(Column("prKey") == prKey).order(Column("startedAt").desc).fetchAll($0) }
    }

    public func allRuns() throws -> [RunRecord] {
        try database.read { try RunRecord.order(Column("startedAt").desc).fetchAll($0) }
    }

    public func deleteRun(_ id: String) throws {
        try database.write { db in
            _ = try RunRecord.deleteOne(db, key: id)
            try db.execute(sql: "DELETE FROM findings WHERE runId = ? AND status != 'posted'", arguments: [id])
        }
    }

    public func save(_ findings: [FindingRecord]) throws {
        try database.write { db in
            for finding in findings { try finding.save(db) }
        }
    }

    public func findings(prKey: String) throws -> [FindingRecord] {
        try database.read { try FindingRecord.filter(Column("prKey") == prKey).fetchAll($0) }
    }

    public func findings(runID: String) throws -> [FindingRecord] {
        try database.read { try FindingRecord.filter(Column("runId") == runID).fetchAll($0) }
    }

    /// Runs left active by a quit or crash can't still be running. One that had finished and was
    /// only being continued in a terminal goes back to how it stood, rather than failing.
    public func failInterruptedRuns(at date: Date) throws {
        try database.write { db in
            let active = [RunStatus.preparing, .queued, .running].map(\.rawValue)
            for var run in try RunRecord.filter(active.contains(Column("status"))).fetchAll(db) {
                if let before = run.beforeResume, !before.status.isActive {
                    run.status = before.status
                    run.endedAt = before.endedAt ?? date
                    run.error = before.error
                } else {
                    run.status = .failed
                    run.endedAt = date
                    run.error = "PR Patrol quit during this run."
                }
                try run.update(db)
            }
        }
    }
}
