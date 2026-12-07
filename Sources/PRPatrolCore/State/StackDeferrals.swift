import Foundation
import GRDB

public enum DeferralStatus: String, Codable, Sendable {
    /// The pull request above still holds the fix, as far as is known.
    case active
    /// It closed without merging, or a push changed what it does to the file.
    case lost
    /// Nothing more to watch: the fix landed, the thread was resolved, the pull request closed, or a later review
    /// looked again.
    case settled
}

/// A finding posted as fixed later in the stack, or an earlier thread said to be: which pull request above holds
/// the fix, and enough about what it did to the file to notice when that changes.
public struct StackDeferralRecord: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord, Identifiable {
    public static let databaseTableName = "stackDeferrals"
    public var id: Int64?
    public var prKey: String
    public var repoKey: String
    public var fingerprint: String
    public var path: String
    public var severity: Severity
    public var runId: String
    public var findingId: String?
    /// The thread it is on, if it went inline or was a reply.
    public var threadId: String?
    public var laterKey: String
    public var laterNumber: Int
    /// The head of the pull request above when the digest was taken.
    public var laterHeadSha: String?
    /// What that pull request's own change does to `path`, reduced to its added and removed lines.
    public var laterDigest: String?
    public var status: DeferralStatus
    public var createdAt: Date
    public var lostAt: Date?
    public var lostReason: String?

    public init(
        prKey: String, repoKey: String, fingerprint: String, path: String, severity: Severity, runId: String,
        findingId: String? = nil, threadId: String? = nil, laterKey: String, laterNumber: Int, laterHeadSha: String? = nil,
        laterDigest: String? = nil, status: DeferralStatus = .active, createdAt: Date
    ) {
        self.prKey = prKey
        self.repoKey = repoKey
        self.fingerprint = fingerprint
        self.path = path
        self.severity = severity
        self.runId = runId
        self.findingId = findingId
        self.threadId = threadId
        self.laterKey = laterKey
        self.laterNumber = laterNumber
        self.laterHeadSha = laterHeadSha
        self.laterDigest = laterDigest
        self.status = status
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// Below high, so an open thread about it doesn't hold back an approval.
    public var waitsForTheStack: Bool { status == .active && [.medium, .low, .nit].contains(severity) }
}

extension StateStore {
    /// Records a deferral, or brings back to life the one already kept for the same finding and pull request above.
    @discardableResult
    public func record(_ deferral: StackDeferralRecord) throws -> StackDeferralRecord {
        try database.write { db in
            var record = deferral
            if var existing = try StackDeferralRecord.filter(
                Column("prKey") == deferral.prKey && Column("fingerprint") == deferral.fingerprint
                    && Column("laterNumber") == deferral.laterNumber
            ).fetchOne(db) {
                existing.threadId = deferral.threadId ?? existing.threadId
                existing.findingId = deferral.findingId ?? existing.findingId
                existing.runId = deferral.runId
                existing.severity = deferral.severity
                existing.laterHeadSha = deferral.laterHeadSha
                existing.laterDigest = deferral.laterDigest
                existing.status = .active
                existing.lostAt = nil
                existing.lostReason = nil
                try existing.update(db)
                return existing
            }
            try record.insert(db)
            return record
        }
    }

    public func deferrals(prKey: String) throws -> [StackDeferralRecord] {
        try database.read { try StackDeferralRecord.filter(Column("prKey") == prKey).order(Column("id")).fetchAll($0) }
    }

    public func activeDeferrals(repoKey: String) throws -> [StackDeferralRecord] {
        try database.read {
            try StackDeferralRecord.filter(Column("repoKey") == repoKey && Column("status") == DeferralStatus.active.rawValue)
                .order(Column("id")).fetchAll($0)
        }
    }

    /// Saves what a poll found out about deferrals, with the events it raised, in one transaction.
    public func update(_ deferrals: [StackDeferralRecord], events: [String: [PatrolEvent]], at date: Date) throws {
        try database.write { db in
            for deferral in deferrals { try deferral.update(db) }
            for (prKey, raised) in events { try Self.insert(raised, prKey: prKey, at: date, db) }
        }
    }
}
