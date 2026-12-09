import Foundation
import GRDB

/// One review waiting for a terminal, as it was asked for. The queue is kept so that a quit or crash doesn't drop the
/// reviews a batch had asked for (SPEC §11).
struct QueuedReviewRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "reviewQueue"
    var position: Int
    var prKey: String
    var request: Data
}

extension StateStore {
    /// Replaces the kept queue with `requests`, in order.
    public func saveReviewQueue(_ requests: [RunRequest]) throws {
        let encoder = JSONEncoder()
        let rows = try requests.enumerated().map {
            QueuedReviewRecord(position: $0.offset, prKey: $0.element.prKey, request: try encoder.encode($0.element))
        }
        try database.write { db in
            try db.execute(sql: "DELETE FROM reviewQueue")
            var seen = Set<String>()
            for row in rows where seen.insert(row.prKey).inserted { try row.insert(db) }
        }
    }

    /// The reviews that were waiting, in order. One that can no longer be read is left out.
    public func reviewQueue() throws -> [RunRequest] {
        let decoder = JSONDecoder()
        return try database.read { try QueuedReviewRecord.order(Column("position")).fetchAll($0) }
            .compactMap { try? decoder.decode(RunRequest.self, from: $0.request) }
    }
}
