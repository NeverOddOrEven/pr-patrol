import Foundation
import GRDB

/// A PR with what the list needs to show about it.
public struct PROverview: Equatable, Sendable, Identifiable {
    public var pr: PRRecord
    public var unseen: [EventRecord]
    public var latestRun: RunRecord?
    public var trackedThreads: [ThreadRecord]
    /// The newest run whose findings haven't been posted or closed, if nothing later has been.
    /// A later failed or cancelled run doesn't hide it.
    public var pendingRun: RunRecord?
    /// How the newest run that was dealt with ended.
    public var latestClosure: RunClosure?
    public var preferences: PRPreferences
    /// Who I am on the pull request's host, once a poll has found out.
    public var viewer: String?
    /// Findings on it that a pull request stacked above deals with, active or lost.
    public var deferrals: [StackDeferralRecord] = []
    /// The newest run that wrote a Change Brief, valid or not.
    public var briefRun: RunRecord?
    /// The newest run that isn't a re-check, which is the one that would have written a brief.
    public var newestReview: RunRecord?
    /// The newest review autopilot or a sweep ran on it that came to something: posted, or closed with nothing to post.
    public var latestAutomaticReview: RunRecord?
    /// The review of it that waits in Ready to Post, if one does.
    public var heldReview: HeldPostRecord?
    /// The worst severity among findings PR Patrol posted that are still open threads.
    public var openSeverity: Severity?
    /// Answers to authors' replies, from a review or a fix session, that wait in Ready to Post.
    public var heldAnswers = 0
    /// Rounds on one of PR Patrol's threads before it says "Talk to the author", for this repository. The app sets it from
    /// the settings; a store knows only the default.
    public var talkToAuthorAfter = ThreadRounds.defaultLimit

    public var id: String { pr.key }

    public init(
        pr: PRRecord, unseen: [EventRecord], latestRun: RunRecord?, trackedThreads: [ThreadRecord],
        pendingRun: RunRecord? = nil, latestClosure: RunClosure? = nil, preferences: PRPreferences? = nil, viewer: String? = nil
    ) {
        self.preferences = preferences ?? PRPreferences(prKey: pr.key)
        self.viewer = viewer
        self.pr = pr
        self.unseen = unseen
        self.latestRun = latestRun
        self.trackedThreads = trackedThreads
        self.pendingRun = pendingRun
        self.latestClosure = latestClosure
    }

    /// Works out what is waiting and what was last dealt with from a PR's runs, oldest first.
    public static func standing(of runs: [RunRecord]) -> (pending: RunRecord?, closure: RunClosure?) {
        for run in runs.reversed() {
            if run.status == .findingsReady { return (run, nil) }
            if let closure = run.closedAs ?? (run.status == .posted ? .posted : nil) { return (nil, closure) }
        }
        return (nil, nil)
    }
}

/// Everything PR Patrol remembers between launches (SPEC §3).
public actor StateStore {
    let database: DatabaseQueue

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
        migrator.registerMigration("v5") { db in
            try db.alter(table: "runs") {
                $0.add(column: "fingerprint", .text)
                $0.add(column: "closedAs", .text)
            }
        }
        migrator.registerMigration("v6") { db in
            try db.alter(table: "prs") { $0.add(column: "diffSummary", .text) }
        }
        migrator.registerMigration("v7") { db in
            // What was chosen while triaging a run's findings, as one document per run so that quitting loses nothing.
            try db.create(table: "triage") { table in
                table.column("runId", .text).primaryKey()
                table.column("document", .blob).notNull()
                table.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "dismissals") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("prKey", .text).notNull().indexed()
                table.column("fingerprint", .text).notNull()
                table.column("path", .text).notNull()
                table.column("quote", .text).notNull()
                table.column("findingText", .text).notNull()
                table.column("reason", .text)
                table.column("runId", .text).notNull()
                table.column("createdAt", .datetime).notNull()
                table.column("undoneAt", .datetime)
            }
        }
        migrator.registerMigration("v8") { db in
            try db.alter(table: "prs") { $0.add(column: "eligibleSince", .datetime) }
            try db.create(table: "prPreferences") { table in
                table.column("prKey", .text).primaryKey()
                table.column("pinned", .boolean).notNull().defaults(to: false)
                table.column("muted", .boolean).notNull().defaults(to: false)
                table.column("snoozeUntil", .datetime)
                table.column("snoozeSha", .text)
            }
        }
        migrator.registerMigration("v9") { db in
            try db.alter(table: "runs") { $0.add(column: "excludedInstructions", .text) }
        }
        migrator.registerMigration("v10") { db in
            try db.create(table: "people") { table in
                table.column("host", .text).notNull()
                table.column("login", .text).notNull()
                table.column("name", .text)
                table.column("checkedAt", .datetime).notNull()
                table.primaryKey(["host", "login"])
            }
        }
        migrator.registerMigration("v11") { db in
            try db.alter(table: "prs") { $0.add(column: "branchStatus", .text) }
        }
        migrator.registerMigration("v12") { db in
            try db.alter(table: "runs") { $0.add(column: "stackAware", .boolean) }
            try db.create(table: "stackDeferrals") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("prKey", .text).notNull().indexed()
                table.column("repoKey", .text).notNull().indexed()
                table.column("fingerprint", .text).notNull()
                table.column("path", .text).notNull()
                table.column("severity", .text).notNull()
                table.column("runId", .text).notNull()
                table.column("findingId", .text)
                table.column("threadId", .text)
                table.column("laterKey", .text).notNull()
                table.column("laterNumber", .integer).notNull()
                table.column("laterHeadSha", .text)
                table.column("laterDigest", .text)
                table.column("status", .text).notNull()
                table.column("createdAt", .datetime).notNull()
                table.column("lostAt", .datetime)
                table.column("lostReason", .text)
            }
        }
        migrator.registerMigration("v14") { db in
            try db.alter(table: "runs") {
                $0.add(column: "brief", .boolean)
                $0.add(column: "briefState", .text)
                $0.add(column: "claimsNotFound", .integer)
                $0.add(column: "claimsPartial", .integer)
                $0.add(column: "splitProposed", .boolean)
            }
            // Which "verify yourself" items of a brief the user has opened.
            try db.create(table: "briefViews") { table in
                table.column("runId", .text).notNull()
                table.column("itemId", .text).notNull()
                table.column("seenAt", .datetime).notNull()
                table.primaryKey(["runId", "itemId"])
            }
        }
        // Ready to Post, built ahead of Queue Autopilot with only Change Brief's kind.
        migrator.registerMigration("v16") { db in
            try db.create(table: "heldPosts") { table in
                table.autoIncrementedPrimaryKey("id")
                table.column("prKey", .text).notNull().indexed()
                table.column("kind", .text).notNull()
                table.column("runId", .text)
                table.column("reason", .text).notNull()
                table.column("headSha", .text).notNull()
                table.column("status", .text).notNull()
                table.column("createdAt", .datetime).notNull()
                table.column("settledAt", .datetime)
            }
        }
        // v13 (Queue Autopilot) is registered after v22, then v15 (Closed-loop), and v17 (House Standards) is to go after that.
        migrator.registerMigration("v18") { db in
            try db.alter(table: "runs") { $0.add(column: "sessionGroup", .text) }
            try db.create(table: "branchSessions") { table in
                table.column("id", .text).primaryKey()
                table.column("prKey", .text).notNull().indexed()
                table.column("prKeys", .text).notNull()
                table.column("kind", .text).notNull()
                table.column("agent", .text).notNull()
                table.column("sessionId", .text)
                table.column("model", .text)
                table.column("effort", .text).notNull()
                table.column("context", .text).notNull()
                table.column("worktrees", .text).notNull()
                table.column("status", .text).notNull()
                table.column("startedAt", .datetime).notNull()
                table.column("endedAt", .datetime)
                table.column("exitStatus", .integer)
            }
        }
        // What a post did or didn't do, and which findings banner was dismissed, kept so a restart doesn't lose them.
        migrator.registerMigration("v19") { db in
            try db.alter(table: "runs") {
                $0.add(column: "postNote", .text)
                $0.add(column: "postNoteAt", .datetime)
                $0.add(column: "bannerDismissed", .text)
            }
        }
        // A post that has begun and not ended, so that one a quit or crash cut short can be told afterwards.
        migrator.registerMigration("v20") { db in
            try db.create(table: "postJournal") { table in
                table.column("runId", .text).primaryKey()
                table.column("prKey", .text).notNull()
                table.column("startedAt", .datetime).notNull()
                table.column("stage", .text).notNull()
                table.column("sendsReview", .boolean).notNull()
                table.column("reviewId", .integer)
                table.column("repliesPlanned", .integer).notNull()
                table.column("repliesDone", .integer).notNull()
            }
        }
        // Reviews waiting for a terminal, so that a quit doesn't drop what a batch asked for.
        migrator.registerMigration("v21") { db in
            try db.create(table: "reviewQueue") { table in
                table.column("position", .integer).primaryKey()
                table.column("prKey", .text).notNull().unique()
                table.column("request", .blob).notNull()
            }
        }
        // The heads a session on the branch started from, so that what it pushed before a quit can still be followed up.
        migrator.registerMigration("v22") { db in
            try db.alter(table: "branchSessions") { table in
                table.add(column: "startHeads", .text).notNull().defaults(to: "{}")
            }
        }
        // Queue Autopilot's, registered last on purpose: GRDB applies migrations in the order they are registered, not by
        // name, and v13 was claimed before v14 to v22 were built. Every column the plan needs is here, so that no later
        // phase edits a migration that has run. `heldPosts` was made by v16; this only adds columns to it.
        migrator.registerMigration("v13") { db in
            try db.alter(table: "prs") { $0.add(column: "contentChangedAt", .datetime) }
            try db.alter(table: "runs") {
                $0.add(column: "trigger", .text).notNull().defaults(to: RunTrigger.manual.rawValue)
                $0.add(column: "startedNothing", .boolean)
                $0.add(column: "replacedBy", .text)
                $0.add(column: "findingCount", .integer)
                $0.add(column: "worstSeverity", .text)
                $0.add(column: "worstCount", .integer)
                $0.add(column: "fixedCount", .integer)
                $0.add(column: "stillPresentCount", .integer)
            }
            try db.alter(table: "heldPosts") {
                $0.add(column: "detail", .text)
                $0.add(column: "retryUntil", .datetime)
                $0.add(column: "lastTriedAt", .datetime)
            }
        }
        // Closed-loop's, registered after v13 because it alters what v13 and v16 made. Every column its plan needs is here,
        // so that no later phase edits a migration that has run.
        migrator.registerMigration("v15") { db in
            try db.alter(table: "runs") {
                $0.add(column: "repliesAsked", .text)
                $0.add(column: "answeredCount", .integer)
            }
            try db.alter(table: "heldPosts") {
                $0.add(column: "threadId", .text)
                $0.add(column: "payload", .text)
                $0.add(column: "editedBody", .text)
            }
        }
        return migrator
    }

    // MARK: People

    public func people(host: String) throws -> [PersonRecord] {
        try database.read { try PersonRecord.filter(Column("host") == host.lowercased()).fetchAll($0) }
    }

    public func save(_ people: [PersonRecord]) throws {
        try database.write { db in
            for person in people { try person.save(db) }
        }
    }

    // MARK: Preferences

    public func preferences(prKey: String) throws -> PRPreferences {
        try database.read { try PRPreferences.fetchOne($0, key: prKey) } ?? PRPreferences(prKey: prKey)
    }

    /// Changes one pull request's preferences; a poll never touches them.
    public func updatePreferences(prKey: String, _ change: @Sendable (inout PRPreferences) -> Void) throws {
        try database.write { db in
            var value = try PRPreferences.fetchOne(db, key: prKey) ?? PRPreferences(prKey: prKey)
            change(&value)
            if value.isDefault {
                try PRPreferences.deleteOne(db, key: prKey)
            } else {
                try value.save(db)
            }
        }
    }

    /// Makes the latest activity unread again. Returns whether there was any.
    @discardableResult
    public func markLatestUnseen(prKey: String) throws -> Bool {
        try database.write { db in
            try db.execute(
                sql: "UPDATE events SET seenAt = NULL WHERE id = (SELECT MAX(id) FROM events WHERE prKey = ?)", arguments: [prKey]
            )
            return db.changesCount > 0
        }
    }

    // MARK: Triage and dismissals

    public func saveTriage(_ triage: Triage, runID: String, at date: Date) throws {
        let data = try JSONEncoder().encode(triage)
        try database.write { db in
            try db.execute(
                sql: "INSERT INTO triage (runId, document, updatedAt) VALUES (?, ?, ?) ON CONFLICT(runId) DO UPDATE SET document = excluded.document, updatedAt = excluded.updatedAt",
                arguments: [runID, data, date]
            )
        }
    }

    /// Nil when nothing was chosen. Throws when what was saved can no longer be read, which isn't the same: a post
    /// that took it for nothing chosen would send what the user left out.
    public func triage(runID: String) throws -> Triage? {
        let data = try database.read { try Data.fetchOne($0, sql: "SELECT document FROM triage WHERE runId = ?", arguments: [runID]) }
        return try data.map { try JSONDecoder().decode(Triage.self, from: $0) }
    }

    /// Saying the same thing twice is one dismissal.
    @discardableResult
    public func dismiss(_ record: DismissalRecord) throws -> DismissalRecord {
        try database.write { db in
            if let existing = try DismissalRecord
                .filter(Column("prKey") == record.prKey && Column("fingerprint") == record.fingerprint && Column("undoneAt") == nil)
                .fetchOne(db) {
                return existing
            }
            var copy = record
            try copy.insert(db)
            return copy
        }
    }

    public func undoDismissal(id: Int64, at date: Date) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE dismissals SET undoneAt = ? WHERE id = ? AND undoneAt IS NULL", arguments: [date, id])
        }
    }

    public func activeDismissals(prKey: String) throws -> [DismissalRecord] {
        try database.read {
            try DismissalRecord.filter(Column("prKey") == prKey && Column("undoneAt") == nil).order(Column("id")).fetchAll($0)
        }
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
                pr.contentChangedAt = pr.contentChangedAt ?? current.contentChangedAt
            }
            // Noted the first time it is seen eligible, and not moved by later polls.
            pr.eligibleSince = try PRRecord.fetchOne(db, key: pr.key)?.eligibleSince ?? (pr.eligible ? date : nil)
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

    static func insert(_ events: [PatrolEvent], prKey: String, at date: Date, _ db: Database) throws {
        for event in events {
            var record = EventRecord(
                id: nil, prKey: prKey, type: event.type, actor: event.actor,
                summary: event.summary, threadId: event.threadID, createdAt: date, seenAt: nil
            )
            try record.insert(db)
        }
    }

    /// Adds events that are already seen: what PR Patrol did itself, which isn't new to anyone.
    public func addSeen(_ events: [PatrolEvent], prKey: String, at date: Date) throws {
        try database.write { db in
            for event in events {
                var record = EventRecord(
                    id: nil, prKey: prKey, type: event.type, actor: event.actor,
                    summary: event.summary, threadId: event.threadID, createdAt: date, seenAt: date
                )
                try record.insert(db)
            }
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
            let preferences = Dictionary(try PRPreferences.fetchAll(db).map { ($0.prKey, $0) }, uniquingKeysWith: { first, _ in first })
            let viewers = Dictionary(try RepoRecord.fetchAll(db).map { ($0.key, $0.viewerLogin) }, uniquingKeysWith: { first, _ in first })
            let deferrals = Dictionary(
                grouping: try StackDeferralRecord.filter(Column("status") != DeferralStatus.settled.rawValue).order(Column("id")).fetchAll(db),
                by: \.prKey
            )
            let held = Dictionary(
                try HeldPostRecord.filter(Column("status") == HeldPostStatus.waiting.rawValue && Column("kind") == HeldPostKind.review.rawValue)
                    .order(Column("id")).fetchAll(db).map { ($0.prKey, $0) },
                uniquingKeysWith: { _, newer in newer }
            )
            var answers: [String: Int] = [:]
            for item in try HeldPostRecord
                .filter(Column("status") == HeldPostStatus.waiting.rawValue && [HeldPostKind.reply.rawValue, HeldPostKind.resolution.rawValue].contains(Column("kind")))
                .fetchAll(db) {
                answers[item.prKey, default: 0] += 1
            }
            let unresolved = Set(try ThreadRecord.filter(Column("isResolved") == false).fetchAll(db).map(\.threadId))
            var open: [String: Severity] = [:]
            for finding in try FindingRecord.filter(Column("status") == FindingStatus.posted.rawValue && Column("threadId") != nil).fetchAll(db)
            where finding.threadId.map(unresolved.contains) == true {
                if let known = open[finding.prKey], Severity.allCases.firstIndex(of: known)! <= Severity.allCases.firstIndex(of: finding.severity)! { continue }
                open[finding.prKey] = finding.severity
            }
            return try PRRecord.order(Column("updatedAt").desc).fetchAll(db).map {
                let standing = PROverview.standing(of: runs[$0.key] ?? [])
                var overview = PROverview(
                    pr: $0, unseen: unseen[$0.key] ?? [], latestRun: runs[$0.key]?.last, trackedThreads: threads[$0.key] ?? [],
                    pendingRun: standing.pending, latestClosure: standing.closure, preferences: preferences[$0.key],
                    viewer: viewers[$0.repoKey] ?? nil
                )
                overview.deferrals = deferrals[$0.key] ?? []
                overview.briefRun = runs[$0.key]?.last { $0.briefState == .valid || $0.briefState == .invalid }
                overview.newestReview = runs[$0.key]?.last { $0.harnessId != HarnessTemplate.recheckID }
                overview.latestAutomaticReview = runs[$0.key]?.last {
                    $0.trigger.isAutomatic && ($0.status == .posted || $0.closedAs != nil) && $0.closedAs != .superseded
                }
                overview.heldReview = held[$0.key]
                overview.heldAnswers = answers[$0.key] ?? 0
                overview.openSeverity = open[$0.key]
                return overview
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

    /// Keeps what posting a run's findings did, or why it didn't happen. Nil clears it.
    public func notePosting(runID: String, _ note: String?, at date: Date) throws {
        try modifyRun(runID) {
            $0.postNote = note
            $0.postNoteAt = note == nil ? nil : date
        }
    }

    public func dismissBanner(runID: String, digest: String?) throws {
        try modifyRun(runID) { $0.bannerDismissed = digest }
    }

    /// Records that a run's findings were dealt with, and that the PR was reviewed as the run saw it.
    /// An older run closed after a newer one was does not move the PR's reviewed state back.
    /// - Parameter status: What the run's status becomes, if it changes.
    @discardableResult
    public func markReviewed(runID: String, closedAs closure: RunClosure, status: RunStatus? = nil) throws -> RunRecord? {
        try database.write { db in
            guard var run = try RunRecord.fetchOne(db, key: runID) else { return nil }
            run.closedAs = closure
            if let status { run.status = status }
            try run.update(db)
            let newer = try RunRecord
                .filter(Column("prKey") == run.prKey && Column("startedAt") > run.startedAt
                    && (Column("closedAs") != nil || Column("status") == RunStatus.posted.rawValue)
                    // An automatic re-check marks nothing, so it doesn't stand in the way of an older run that does.
                    && !(Column("trigger") != RunTrigger.manual.rawValue && Column("harnessId") == HarnessTemplate.recheckID)
                    // A run posted before closures were kept has none, and `<>` is never true of NULL.
                    && (Column("closedAs") == nil || Column("closedAs") != RunClosure.superseded.rawValue))
                .fetchCount(db)
            if newer == 0, run.marksReviewed, var pr = try PRRecord.fetchOne(db, key: run.prKey) {
                pr.lastReviewedSha = run.headSha
                pr.lastReviewedFingerprint = run.fingerprint
                try pr.update(db)
            }
            // A review that started after a fix was lost has looked at the code again.
            try db.execute(
                sql: "UPDATE stackDeferrals SET status = ? WHERE prKey = ? AND status = ? AND lostAt < ?",
                arguments: [DeferralStatus.settled.rawValue, run.prKey, DeferralStatus.lost.rawValue, run.startedAt]
            )
            return run
        }
    }

    public func run(_ id: String) throws -> RunRecord? {
        try database.read { try RunRecord.fetchOne($0, key: id) }
    }

    // MARK: Sessions on the branch

    public func save(_ session: BranchSessionRecord) throws {
        try database.write { try session.save($0) }
    }

    public func branchSession(_ id: String) throws -> BranchSessionRecord? {
        try database.read { try BranchSessionRecord.fetchOne($0, key: id) }
    }

    /// The sessions shown on a pull request, newest first.
    public func branchSessions(prKey: String) throws -> [BranchSessionRecord] {
        try database.read {
            try BranchSessionRecord.filter(Column("prKey") == prKey).order(Column("startedAt").desc, Column("id").desc).fetchAll($0)
        }
    }

    /// Sessions that carry a stack along with them and whose follow-up in the stack hasn't been done, newest first.
    public func unsettledStackSessions() throws -> [BranchSessionRecord] {
        try database.read { db in
            try BranchSessionRecord.filter(Column("status") != BranchSessionStatus.running.rawValue).order(Column("startedAt").desc).fetchAll(db)
        }.filter { $0.kind.carriesTheStack && !$0.startHeads.isEmpty }
    }

    /// Marks what a session moved as followed up: a continued session starts from the heads as they are then.
    public func settleStartHeads(_ id: String) throws {
        try database.write { db in
            guard var session = try BranchSessionRecord.fetchOne(db, key: id), !session.startHeads.isEmpty else { return }
            session.startHeads = [:]
            try session.update(db)
        }
    }

    public func branchSessions(status: BranchSessionStatus) throws -> [BranchSessionRecord] {
        try database.read {
            try BranchSessionRecord.filter(Column("status") == status.rawValue).order(Column("startedAt").desc).fetchAll($0)
        }
    }

    /// Records how a session ended.
    public func endBranchSession(_ id: String, at date: Date, exitStatus: Int?, as status: BranchSessionStatus = .ended) throws {
        try database.write { db in
            guard var session = try BranchSessionRecord.fetchOne(db, key: id) else { return }
            session.status = status
            session.endedAt = date
            session.exitStatus = exitStatus
            try session.update(db)
        }
    }

    /// The runs of one Review Stack session, in the order they started.
    public func runs(sessionGroup: String) throws -> [RunRecord] {
        try database.read { try RunRecord.filter(Column("sessionGroup") == sessionGroup).order(Column("startedAt"), Column("id")).fetchAll($0) }
    }

    public func runs(prKey: String) throws -> [RunRecord] {
        try database.read { try RunRecord.filter(Column("prKey") == prKey).order(Column("startedAt").desc).fetchAll($0) }
    }

    /// Every model a run of `agent` asked for.
    public func modelsRequested(by agent: AgentKind) throws -> Set<String> {
        try database.read { db in
            Set(try String.fetchAll(
                db, sql: "SELECT DISTINCT modelRequested FROM runs WHERE agent = ? AND modelRequested IS NOT NULL",
                arguments: [agent.rawValue]
            ))
        }
    }

    public func allRuns() throws -> [RunRecord] {
        try database.read { try RunRecord.order(Column("startedAt").desc).fetchAll($0) }
    }

    public func hasRuns(harnessID: String) throws -> Bool {
        try database.read { try RunRecord.filter(Column("harnessId") == harnessID).fetchCount($0) > 0 }
    }

    /// Points the runs made with a harness at its new id, so that they can be run again. A run that recorded the file as
    /// it was just before the rename, `shaBefore`, gets the hash of the file after it, `shaAfter`: renaming isn't editing.
    public func renameHarness(_ id: String, to newID: String, shaBefore: String?, shaAfter: String?) throws {
        try database.write { db in
            if let shaBefore, let shaAfter {
                try db.execute(
                    sql: "UPDATE runs SET harnessSha = ? WHERE harnessId = ? AND harnessSha = ?", arguments: [shaAfter, id, shaBefore]
                )
            }
            try db.execute(sql: "UPDATE runs SET harnessId = ? WHERE harnessId = ?", arguments: [newID, id])
        }
    }

    /// Keeps the run's posted findings, whose threads are still followed, and its dismissals, which belong to the PR.
    public func deleteRun(_ id: String) throws {
        try database.write { db in
            _ = try RunRecord.deleteOne(db, key: id)
            try db.execute(sql: "DELETE FROM findings WHERE runId = ? AND status != 'posted'", arguments: [id])
            try db.execute(sql: "DELETE FROM triage WHERE runId = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM briefViews WHERE runId = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM postJournal WHERE runId = ?", arguments: [id])
            // What it held can't be posted without it. What was posted stays known.
            try db.execute(
                sql: "UPDATE heldPosts SET status = ?, settledAt = ? WHERE runId = ? AND status = ?",
                arguments: [HeldPostStatus.closed.rawValue, Date(), id, HeldPostStatus.waiting.rawValue]
            )
        }
    }

    // MARK: Ready to Post

    public func insert(_ heldPost: HeldPostRecord) throws -> HeldPostRecord {
        try database.write { db in
            var record = heldPost
            try record.insert(db)
            return record
        }
    }

    public func heldPost(id: Int64) throws -> HeldPostRecord? {
        try database.read { try HeldPostRecord.fetchOne($0, key: id) }
    }

    /// Oldest first.
    public func heldPosts(status: HeldPostStatus) throws -> [HeldPostRecord] {
        try database.read { db in
            try HeldPostRecord.filter(Column("status") == status.rawValue).order(Column("createdAt"), Column("id")).fetchAll(db)
        }
    }

    /// A pull request's items of one kind, oldest first.
    public func heldPosts(prKey: String, kind: HeldPostKind) throws -> [HeldPostRecord] {
        try database.read { db in
            try HeldPostRecord.filter(Column("prKey") == prKey && Column("kind") == kind.rawValue)
                .order(Column("createdAt"), Column("id")).fetchAll(db)
        }
    }

    /// Settles one item, if it still waits. Returns whether it did.
    @discardableResult
    public func settleHeldPost(id: Int64, as status: HeldPostStatus, at date: Date) throws -> Bool {
        try database.write { db in
            try db.execute(
                sql: "UPDATE heldPosts SET status = ?, settledAt = ? WHERE id = ? AND status = ?",
                arguments: [status.rawValue, date, id, HeldPostStatus.waiting.rawValue]
            )
            return db.changesCount > 0
        }
    }

    /// Marks an item posted, whatever settled it while it was being posted: it went to GitHub all the same.
    public func markHeldPostPosted(id: Int64, at date: Date) throws {
        try database.write { db in
            try db.execute(
                sql: "UPDATE heldPosts SET status = ?, settledAt = ? WHERE id = ? AND status != ?",
                arguments: [HeldPostStatus.posted.rawValue, date, id, HeldPostStatus.posted.rawValue]
            )
        }
    }

    /// Settles every waiting item on the pull request, of any kind: it closed, so none can go.
    public func settleHeldPosts(prKey: String, as status: HeldPostStatus, at date: Date) throws {
        try database.write { db in
            try db.execute(
                sql: "UPDATE heldPosts SET status = ?, settledAt = ? WHERE prKey = ? AND status = ?",
                arguments: [status.rawValue, date, prKey, HeldPostStatus.waiting.rawValue]
            )
        }
    }

    /// Settles every waiting item of a kind on a pull request, as when a later one replaces them.
    public func settleHeldPosts(prKey: String, kind: HeldPostKind, as status: HeldPostStatus, at date: Date) throws {
        try database.write { db in
            try db.execute(
                sql: "UPDATE heldPosts SET status = ?, settledAt = ? WHERE prKey = ? AND kind = ? AND status = ?",
                arguments: [status.rawValue, date, prKey, kind.rawValue, HeldPostStatus.waiting.rawValue]
            )
        }
    }

    // MARK: Brief

    /// Marks a verify-yourself item of a run's brief as opened. The first time counts.
    public func markBriefItemSeen(runID: String, itemID: String, at date: Date) throws {
        try database.write { db in
            if try BriefViewRecord.fetchOne(db, key: ["runId": runID, "itemId": itemID]) == nil {
                try BriefViewRecord(runId: runID, itemId: itemID, seenAt: date).insert(db)
            }
        }
    }

    public func briefItemsSeen(runID: String) throws -> Set<String> {
        try database.read { db in
            Set(try BriefViewRecord.filter(Column("runId") == runID).fetchAll(db).map(\.itemId))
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

    public static let interruptedRunError = "PR Patrol quit during this run."

    /// Runs and sessions on the branch left active by a quit or crash can't still be running. A run that had finished
    /// and was only being continued in a terminal goes back to how it stood; any other is marked interrupted, as is a
    /// session on the branch, to be continued or retried.
    public func failInterruptedRuns(at date: Date) throws {
        try database.write { db in
            for var session in try BranchSessionRecord.filter(Column("status") == BranchSessionStatus.running.rawValue).fetchAll(db) {
                session.status = .interrupted
                session.endedAt = date
                try session.update(db)
            }
            let active = [RunStatus.preparing, .queued, .running].map(\.rawValue)
            for var run in try RunRecord.filter(active.contains(Column("status"))).fetchAll(db) {
                if let before = run.beforeResume, !before.status.isActive {
                    run.status = before.status
                    run.endedAt = before.endedAt ?? date
                    run.error = before.error
                } else {
                    // Kept before the status is lost: a run still waiting for a place or being prepared spent nothing.
                    run.startedNothing = run.status != .running
                    run.status = .interrupted
                    run.endedAt = date
                    run.error = Self.interruptedRunError
                }
                try run.update(db)
            }
        }
    }
}
