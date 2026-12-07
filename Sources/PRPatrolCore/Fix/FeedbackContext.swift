import Foundation

/// `context/feedback.json` for a fix session: the review feedback still open on a pull request, from anyone.
public struct FeedbackContext: Codable, Equatable, Sendable {
    public struct Comment: Codable, Equatable, Sendable {
        public var author: String
        public var body: String
        public var url: String
    }

    public struct Thread: Codable, Equatable, Sendable {
        public var threadId: String
        /// Set for threads PR Patrol posted.
        public var findingId: String?
        /// `prpatrol` for PR Patrol's findings, otherwise the login of whoever started the thread.
        public var raisedBy: String
        public var path: String
        public var line: Int?
        /// The code it was left on has changed since, so `line` may no longer point at it.
        public var isOutdated: Bool
        public var comments: [Comment]
    }

    public struct Review: Codable, Equatable, Sendable {
        public var author: String
        /// `COMMENTED`, `CHANGES_REQUESTED`, `APPROVED` or `DISMISSED`.
        public var state: String
        public var body: String
        public var url: String
    }

    public var threads: [Thread]
    public var reviews: [Review]
    /// The pull request's conversation, for context: it may hold requests too.
    public var conversation: [Comment]

    /// Unresolved threads and reviews with something to say. Conversation comments alone don't count.
    public var openCount: Int { threads.count + reviews.count }

    /// `openCount` for a pull request as the last poll saw it, without copying anything.
    public static func openFeedback(in detail: PullRequestDetail?) -> Int {
        guard let detail else { return 0 }
        return min(detail.threads.count { !$0.isResolved }, itemLimit) + min(detail.reviews.count(where: hasSomethingToSay), itemLimit)
    }

    static func hasSomethingToSay(_ review: SubmittedReview) -> Bool {
        review.state != "PENDING" && !review.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Long enough for any real comment; this is text an agent will read, from people PR Patrol doesn't vouch for.
    static let bodyLimit = 20_000
    static let itemLimit = 300

    public static func collect(detail: PullRequestDetail?, viewer: String?) -> FeedbackContext {
        func comment(_ c: ThreadComment) -> Comment {
            Comment(author: c.author, body: String(c.body.prefix(bodyLimit)), url: c.url)
        }
        let threads = (detail?.threads ?? []).filter { !$0.isResolved }.prefix(itemLimit).map { thread in
            var findingID: String?
            // A marker counts only on a comment the viewer wrote, as everywhere else (SPEC §8.1).
            if let first = thread.comments.first, let viewer, first.author.caseInsensitiveCompare(viewer) == .orderedSame {
                findingID = Marker.parse(first.body)?.findingID
            }
            return Thread(
                threadId: thread.id, findingId: findingID,
                raisedBy: findingID != nil ? "prpatrol" : thread.comments.first?.author ?? "",
                path: thread.path, line: thread.line, isOutdated: thread.isOutdated,
                comments: thread.comments.map(comment)
            )
        }
        let reviews = (detail?.reviews ?? [])
            .filter(hasSomethingToSay)
            .sorted { ($0.submittedAt ?? .distantPast) < ($1.submittedAt ?? .distantPast) }
            .prefix(itemLimit)
            .map { Review(author: $0.author, state: $0.state, body: String($0.body.prefix(bodyLimit)), url: $0.url) }
        let conversation = (detail?.comments ?? []).suffix(itemLimit).map(comment)
        return FeedbackContext(threads: Array(threads), reviews: Array(reviews), conversation: Array(conversation))
    }
}

/// One entry of `context/commits.json`: a commit of the pull request, oldest first, and whether the user wrote it,
/// which decides whether a fix is folded into it or committed on top.
public struct CommitContext: Codable, Equatable, Sendable {
    public var sha: String
    public var subject: String
    /// The git author's name.
    public var author: String
    /// The author's GitHub login, where GitHub can name one.
    public var login: String?
    /// Whether the signed-in user wrote it. Nil when GitHub can't say whose it is.
    public var mine: Bool?

    /// The log format `list(log:logins:viewer:)` reads, given with `-z`.
    static let logFormat = "%H%x1f%an%x1f%s"

    static func list(log: Data, logins: [String: String], viewer: String?) -> [CommitContext] {
        String(decoding: log, as: UTF8.self).split(separator: "\0").compactMap { record in
            let fields = record.split(separator: "\u{1f}", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3 else { return nil }
            let sha = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let login = logins[sha]
            let mine = login.flatMap { login in viewer.map { login.caseInsensitiveCompare($0) == .orderedSame } }
            return CommitContext(sha: sha, subject: fields[2], author: fields[1], login: login, mine: mine)
        }
    }
}
