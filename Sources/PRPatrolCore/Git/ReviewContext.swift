import Foundation

/// `context/pr.json`.
public struct PRContext: Codable, Equatable, Sendable {
    public var repository: String
    public var number: Int
    public var title: String
    public var author: String
    public var url: String
    public var isDraft: Bool
    public var labels: [String]
    public var description: String
    public var baseRef: String
    public var baseSha: String
    public var mergeBase: String
    public var headSha: String
}

/// One entry of `context/dismissed.json`: something the reviewer already decided not to raise on this pull request.
public struct DismissedContext: Codable, Equatable, Sendable {
    public var fingerprint: String
    public var path: String
    /// The finding's headline, one line.
    public var finding: String
    public var reason: String?

    public init(fingerprint: String, path: String, finding: String, reason: String?) {
        self.fingerprint = fingerprint
        self.path = path
        self.finding = finding
        self.reason = reason
    }

    /// Text the agent will read, so it is cut short and made one line.
    public init(_ record: DismissalRecord) {
        func oneLine(_ text: String, _ limit: Int) -> String {
            String(text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(limit))
        }
        self.init(
            fingerprint: record.fingerprint, path: record.path, finding: oneLine(record.findingText, 300),
            reason: record.reason.map { oneLine($0, 300) }.flatMap { $0.isEmpty ? nil : $0 }
        )
    }
}

/// One entry of `context/threads.json`.
public struct ThreadContext: Codable, Equatable, Sendable {
    public struct Comment: Codable, Equatable, Sendable {
        public var author: String
        public var body: String
    }

    public var threadId: String
    public var origin: ThreadOrigin
    /// Set for threads PR Patrol posted.
    public var findingId: String?
    public var path: String
    public var line: Int?
    public var isResolved: Bool
    public var isOutdated: Bool
    public var comments: [Comment]

    public static func list(detail: PullRequestDetail?, tracked: [ThreadRecord], viewer: String?) -> [ThreadContext] {
        let origins = Dictionary(tracked.map { ($0.threadId, $0.origin) }, uniquingKeysWith: { first, _ in first })
        return (detail?.threads ?? []).compactMap { thread in
            // Read from the thread itself too, so one posted since the last poll isn't missed.
            var findingID: String?
            if let first = thread.comments.first, let viewer, first.author.caseInsensitiveCompare(viewer) == .orderedSame {
                findingID = Marker.parse(first.body)?.findingID
            }
            guard let origin = findingID != nil ? .prpatrol : origins[thread.id] else { return nil }
            return ThreadContext(
                threadId: thread.id, origin: origin, findingId: findingID, path: thread.path, line: thread.line,
                isResolved: thread.isResolved, isOutdated: thread.isOutdated,
                comments: thread.comments.map { Comment(author: $0.author, body: $0.body) }
            )
        }
    }
}
