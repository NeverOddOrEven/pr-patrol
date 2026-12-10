import Foundation

public struct RepoRef: Hashable, Sendable, Codable {
    public var host: String
    public var owner: String
    public var name: String

    public init(host: String, owner: String, name: String) {
        self.host = host
        self.owner = owner
        self.name = name
    }

    public init(_ repository: RepositoryConfig) {
        let parts = repository.name.split(separator: "/", maxSplits: 1).map(String.init)
        self.init(host: repository.host, owner: parts.first ?? "", name: parts.count > 1 ? parts[1] : "")
    }

    public var fullName: String { "\(owner)/\(name)" }
    /// Case-folded, because GitHub treats names that way.
    public var key: String { "\(host)/\(fullName)".lowercased() }
}

public struct PRRef: Hashable, Sendable, Codable {
    public var repo: RepoRef
    public var number: Int

    public init(repo: RepoRef, number: Int) {
        self.repo = repo
        self.number = number
    }

    public var key: String { "\(repo.key)#\(number)" }
    public var label: String { "\(repo.fullName)#\(number)" }

    /// The key of the repository a pull request's key names.
    public static func repoKey(ofKey key: String) -> String {
        key.lastIndex(of: "#").map { String(key[..<$0]) } ?? key
    }
}

public struct PullRequestSummary: Codable, Equatable, Sendable {
    public var number: Int
    public var title: String
    public var url: String
    public var author: String
    public var isDraft: Bool
    public var labels: [String]
    public var headOid: String
    public var headRefName: String
    public var baseRefName: String
    public var baseOid: String
    public var updatedAt: Date
    public var createdAt: Date
    /// Nil when the fork it came from has been deleted.
    public var headRepository: String?
    public var reviewDecision: String?

    public init(
        number: Int, title: String, url: String = "", author: String, isDraft: Bool = false,
        labels: [String] = [], headOid: String = "head", headRefName: String = "feature",
        baseRefName: String = "main", baseOid: String = "base", updatedAt: Date = .distantPast,
        createdAt: Date = .distantPast, headRepository: String? = nil, reviewDecision: String? = nil
    ) {
        self.number = number
        self.title = title
        self.url = url
        self.author = author
        self.isDraft = isDraft
        self.labels = labels
        self.headOid = headOid
        self.headRefName = headRefName
        self.baseRefName = baseRefName
        self.baseOid = baseOid
        self.updatedAt = updatedAt
        self.createdAt = createdAt
        self.headRepository = headRepository
        self.reviewDecision = reviewDecision
    }
}

public struct RepositorySnapshot: Sendable {
    public var viewerPermission: String?
    public var pullRequests: [PullRequestSummary]

    public init(viewerPermission: String? = "WRITE", pullRequests: [PullRequestSummary]) {
        self.viewerPermission = viewerPermission
        self.pullRequests = pullRequests
    }
}

public struct ThreadComment: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var databaseId: Int?
    public var author: String
    public var body: String
    public var createdAt: Date
    public var url: String
    public var reviewDatabaseId: Int?
    /// Whether GitHub says the author is a bot (its `__typename` is `Bot`). False for a comment read before this was kept.
    public var isBot: Bool

    public init(
        id: String, databaseId: Int? = nil, author: String, body: String,
        createdAt: Date = .distantPast, url: String = "", reviewDatabaseId: Int? = nil, isBot: Bool = false
    ) {
        self.id = id
        self.databaseId = databaseId
        self.author = author
        self.body = body
        self.createdAt = createdAt
        self.url = url
        self.reviewDatabaseId = reviewDatabaseId
        self.isBot = isBot
    }

    enum CodingKeys: String, CodingKey {
        case id, databaseId, author, body, createdAt, url, reviewDatabaseId, isBot
    }

    // Comments stored before `isBot` was kept are still read.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        databaseId = try values.decodeIfPresent(Int.self, forKey: .databaseId)
        author = try values.decode(String.self, forKey: .author)
        body = try values.decode(String.self, forKey: .body)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        url = try values.decode(String.self, forKey: .url)
        reviewDatabaseId = try values.decodeIfPresent(Int.self, forKey: .reviewDatabaseId)
        isBot = try values.decodeIfPresent(Bool.self, forKey: .isBot) ?? false
    }
}

public struct ReviewThread: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var isResolved: Bool
    public var isOutdated: Bool
    public var path: String
    public var line: Int?
    public var side: String?
    public var resolvedBy: String?
    public var comments: [ThreadComment]

    public init(
        id: String, isResolved: Bool = false, isOutdated: Bool = false, path: String = "file",
        line: Int? = 1, side: String? = "RIGHT", resolvedBy: String? = nil, comments: [ThreadComment]
    ) {
        self.id = id
        self.isResolved = isResolved
        self.isOutdated = isOutdated
        self.path = path
        self.line = line
        self.side = side
        self.resolvedBy = resolvedBy
        self.comments = comments
    }
}

public struct SubmittedReview: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var databaseId: Int?
    public var author: String
    public var body: String
    public var state: String
    public var submittedAt: Date?
    public var url: String

    public init(
        id: String, databaseId: Int? = nil, author: String, body: String = "",
        state: String = "COMMENTED", submittedAt: Date? = .distantPast, url: String = ""
    ) {
        self.id = id
        self.databaseId = databaseId
        self.author = author
        self.body = body
        self.state = state
        self.submittedAt = submittedAt
        self.url = url
    }
}

public enum PullRequestState: String, Codable, Sendable {
    case open = "OPEN", closed = "CLOSED", merged = "MERGED"
}

public struct PullRequestDetail: Codable, Equatable, Sendable {
    public var number: Int
    public var state: PullRequestState
    public var body: String
    public var threads: [ReviewThread]
    public var comments: [ThreadComment]
    public var reviews: [SubmittedReview]
    /// Who merged or closed it.
    public var closedBy: String?

    public init(
        number: Int, state: PullRequestState = .open, body: String = "", threads: [ReviewThread] = [],
        comments: [ThreadComment] = [], reviews: [SubmittedReview] = [], closedBy: String? = nil
    ) {
        self.closedBy = closedBy
        self.number = number
        self.state = state
        self.body = body
        self.threads = threads
        self.comments = comments
        self.reviews = reviews
    }
}

// MARK: - Writes

public struct ReviewCommentDraft: Codable, Equatable, Sendable {
    public var path: String
    public var line: Int
    public var side: String
    public var startLine: Int?
    public var startSide: String?
    public var body: String

    public init(path: String, line: Int, side: String, startLine: Int? = nil, startSide: String? = nil, body: String) {
        self.path = path
        self.line = line
        self.side = side
        self.startLine = startLine
        self.startSide = startSide
        self.body = body
    }

    enum CodingKeys: String, CodingKey {
        case path, line, side, body
        case startLine = "start_line"
        case startSide = "start_side"
    }
}

/// The exact body of `POST /repos/{o}/{r}/pulls/{n}/reviews`.
public struct ReviewRequest: Codable, Equatable, Sendable {
    public var commitID: String
    public var body: String
    /// `COMMENT`, or nil to leave the review pending.
    public var event: String?
    public var comments: [ReviewCommentDraft]

    public init(commitID: String, body: String, event: String?, comments: [ReviewCommentDraft]) {
        self.commitID = commitID
        self.body = body
        self.event = event
        self.comments = comments
    }

    enum CodingKeys: String, CodingKey {
        case body, event, comments
        case commitID = "commit_id"
    }
}

public struct PostedComment: Codable, Equatable, Sendable {
    public var databaseId: Int
    public var nodeID: String
    public var body: String

    public init(databaseId: Int, nodeID: String, body: String) {
        self.databaseId = databaseId
        self.nodeID = nodeID
        self.body = body
    }
}

public struct CreatedPullRequest: Codable, Equatable, Sendable {
    public var number: Int
    public var url: String

    public init(number: Int, url: String) {
        self.number = number
        self.url = url
    }
}

public struct CreatedReview: Codable, Equatable, Sendable {
    public var databaseId: Int
    public var url: String
    public var state: String

    public init(databaseId: Int, url: String = "", state: String = "COMMENTED") {
        self.databaseId = databaseId
        self.url = url
        self.state = state
    }
}

public struct RateLimit: Equatable, Sendable {
    public var remaining: Int
    public var resetAt: Date
    public var cost: Int
}
