import Foundation
import GRDB

/// How far a post got. The steps after the first are each recorded as they are done, so that what a quit or crash left
/// half done can be told.
public enum PostStage: String, Codable, Sendable {
    /// About to send; nothing is known to have reached GitHub.
    case started
    /// GitHub took the review.
    case reviewSent
    /// The findings it carried are recorded and the run settled.
    case recorded
}

/// A post that has begun and not ended. It exists only while one is going: a row found at the next start is a post that
/// a quit or crash interrupted (SPEC §8.1).
public struct PostJournalRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "postJournal"
    public var runId: String
    public var prKey: String
    public var startedAt: Date
    public var stage: PostStage
    /// False for a post of replies alone, which settles nothing about the run.
    public var sendsReview: Bool
    public var reviewId: Int?
    public var repliesPlanned: Int
    public var repliesDone: Int

    public init(
        runId: String, prKey: String, startedAt: Date, sendsReview: Bool, repliesPlanned: Int
    ) {
        self.runId = runId
        self.prKey = prKey
        self.startedAt = startedAt
        stage = .started
        self.sendsReview = sendsReview
        self.repliesPlanned = repliesPlanned
        repliesDone = 0
    }
}

extension StateStore {
    /// Starts, or starts again, the journal of a run's post.
    public func beginPost(_ record: PostJournalRecord) throws {
        try database.write { try record.save($0) }
    }

    public func advancePost(runID: String, stage: PostStage? = nil, reviewID: Int? = nil, repliesDone: Int? = nil) throws {
        try database.write { db in
            guard var record = try PostJournalRecord.fetchOne(db, key: runID) else { return }
            if let stage { record.stage = stage }
            if let reviewID { record.reviewId = reviewID }
            if let repliesDone { record.repliesDone = repliesDone }
            try record.update(db)
        }
    }

    /// The post ended, whether it went through or failed with an answer: nothing was left half done by a quit.
    public func endPost(runID: String) throws {
        try database.write { _ = try PostJournalRecord.deleteOne($0, key: runID) }
    }

    public func postJournal(runID: String) throws -> PostJournalRecord? {
        try database.read { try PostJournalRecord.fetchOne($0, key: runID) }
    }

    /// Posts that never ended, oldest first.
    public func interruptedPosts() throws -> [PostJournalRecord] {
        try database.read { try PostJournalRecord.order(Column("startedAt")).fetchAll($0) }
    }
}
