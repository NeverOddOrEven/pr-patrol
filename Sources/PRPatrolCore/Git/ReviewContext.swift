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
        /// Whether GitHub says the author is a bot.
        public var isBot: Bool

        public init(author: String, body: String, isBot: Bool = false) {
            self.author = author
            self.body = body
            self.isBot = isBot
        }

        // Saved before `isBot` was kept.
        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            author = try values.decode(String.self, forKey: .author)
            body = try values.decode(String.self, forKey: .body)
            isBot = try values.decodeIfPresent(Bool.self, forKey: .isBot) ?? false
        }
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
    /// A reply to this PR Patrol thread waits for an answer: a resolution may carry one (SPEC §7.2).
    public var awaitingAnswer: Bool
    /// Rounds the thread has had: a run of comments by others, answered by the user or PR Patrol.
    public var rounds: Int
    /// A reply waits but the thread is at the round limit, so it isn't answered.
    public var talkToAuthor: Bool
    /// The comment that waits for an answer, kept so that what a run was asked is known without reading the file.
    /// Not written to `threads.json`: the agent has no use for the id.
    public var replyCommentId: String?

    enum CodingKeys: String, CodingKey {
        case threadId, origin, findingId, path, line, isResolved, isOutdated, comments, awaitingAnswer, rounds, talkToAuthor
    }

    public init(
        threadId: String, origin: ThreadOrigin, findingId: String? = nil, path: String, line: Int? = nil, isResolved: Bool = false,
        isOutdated: Bool = false, comments: [Comment], awaitingAnswer: Bool = false, rounds: Int = 0, talkToAuthor: Bool = false,
        replyCommentId: String? = nil
    ) {
        self.threadId = threadId
        self.origin = origin
        self.findingId = findingId
        self.path = path
        self.line = line
        self.isResolved = isResolved
        self.isOutdated = isOutdated
        self.comments = comments
        self.awaitingAnswer = awaitingAnswer
        self.rounds = rounds
        self.talkToAuthor = talkToAuthor
        self.replyCommentId = replyCommentId
    }

    // Run folders saved before answers were asked for are still read.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        threadId = try values.decode(String.self, forKey: .threadId)
        origin = try values.decode(ThreadOrigin.self, forKey: .origin)
        findingId = try values.decodeIfPresent(String.self, forKey: .findingId)
        path = try values.decode(String.self, forKey: .path)
        line = try values.decodeIfPresent(Int.self, forKey: .line)
        isResolved = try values.decode(Bool.self, forKey: .isResolved)
        isOutdated = try values.decode(Bool.self, forKey: .isOutdated)
        comments = try values.decode([Comment].self, forKey: .comments)
        awaitingAnswer = try values.decodeIfPresent(Bool.self, forKey: .awaitingAnswer) ?? false
        rounds = try values.decodeIfPresent(Int.self, forKey: .rounds) ?? 0
        talkToAuthor = try values.decodeIfPresent(Bool.self, forKey: .talkToAuthor) ?? false
    }

    /// What a run is asked to answer: only on someone else's pull request, only for PR Patrol's own open threads.
    public struct Answering: Equatable, Sendable {
        /// Per thread, the newest comment a run of the pull request was asked to answer (`ThreadRounds.answeredUpTo`).
        public var answeredUpTo: [String: String]
        /// Rounds on one thread before PR Patrol stops drafting.
        public var limit: Int

        public init(answeredUpTo: [String: String] = [:], limit: Int = ThreadRounds.defaultLimit) {
            self.answeredUpTo = answeredUpTo
            self.limit = limit
        }
    }

    /// - Parameter answering: Nil for the user's own pull request, where nobody is answered.
    public static func list(
        detail: PullRequestDetail?, tracked: [ThreadRecord], viewer: String?, answering: Answering? = nil
    ) -> [ThreadContext] {
        let origins = Dictionary(tracked.map { ($0.threadId, $0.origin) }, uniquingKeysWith: { first, _ in first })
        return (detail?.threads ?? []).compactMap { thread in
            // Read from the thread itself too, so one posted since the last poll isn't missed.
            var findingID: String?
            if let first = thread.comments.first, let viewer, first.author.caseInsensitiveCompare(viewer) == .orderedSame {
                findingID = Marker.parse(first.body)?.findingID
            }
            guard let origin = findingID != nil ? .prpatrol : origins[thread.id] else { return nil }
            var entry = ThreadContext(
                threadId: thread.id, origin: origin, findingId: findingID, path: thread.path, line: thread.line,
                isResolved: thread.isResolved, isOutdated: thread.isOutdated,
                comments: thread.comments.map { Comment(author: $0.author, body: $0.body, isBot: $0.isBot) }
            )
            if let viewer {
                let standing = ThreadRounds.standing(
                    of: thread.comments, viewer: viewer, answeredUpTo: answering?.answeredUpTo[thread.id],
                    limit: answering?.limit ?? ThreadRounds.defaultLimit
                )
                entry.rounds = standing.rounds
                // Only PR Patrol's own open threads are answered, and only on someone else's pull request.
                if let answering, origin == .prpatrol, !thread.isResolved {
                    entry.awaitingAnswer = standing.waiting
                    entry.talkToAuthor = standing.talkToAuthor
                    entry.replyCommentId = standing.reply?.id
                }
            }
            return entry
        }
    }
}
