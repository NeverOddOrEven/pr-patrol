import Foundation

enum Queries {
    private static let rateLimit = "rateLimit { remaining resetAt cost }"
    // `__typename` tells a bot (`Bot`) from a person: the login can't, since GraphQL says `github-actions` where REST says `github-actions[bot]`.
    private static let threadComment = "id databaseId author { login __typename } body createdAt url pullRequestReview { databaseId }"
    private static let conversationComment = "id databaseId author { login } body createdAt url"
    private static let review = "id databaseId author { login } body state submittedAt url"
    private static let thread = """
    id isResolved isOutdated path line diffSide resolvedBy { login }
    comments(first: 50) { pageInfo { hasNextPage endCursor } nodes { \(threadComment) } }
    """

    static let openPullRequests = """
    query($owner: String!, $name: String!, $cursor: String) {
      repository(owner: $owner, name: $name) {
        viewerPermission
        pullRequests(states: OPEN, first: 50, after: $cursor, orderBy: {field: UPDATED_AT, direction: DESC}) {
          pageInfo { hasNextPage endCursor }
          nodes {
            number title url author { login } isDraft labels(first: 50) { nodes { name } }
            headRefOid headRefName baseRefName baseRefOid baseRef { target { oid } } updatedAt createdAt
            headRepository { nameWithOwner } reviewDecision
          }
        }
      }
      \(rateLimit)
    }
    """

    static func details(_ numbers: [Int]) -> String {
        let aliases = numbers.map { "pr\($0): pullRequest(number: \($0)) { ...Detail }" }.joined(separator: "\n")
        return """
        query($owner: String!, $name: String!) {
          repository(owner: $owner, name: $name) {
            \(aliases)
          }
          \(rateLimit)
        }
        fragment Detail on PullRequest {
          number state body mergedBy { login }
          timelineItems(itemTypes: [CLOSED_EVENT], last: 1) { nodes { ... on ClosedEvent { actor { login } } } }
          reviewThreads(first: 100) { pageInfo { hasNextPage endCursor } nodes { \(thread) } }
          comments(last: 50) { pageInfo { hasPreviousPage startCursor } nodes { \(conversationComment) } }
          reviews(last: 50) { pageInfo { hasPreviousPage startCursor } nodes { \(review) } }
        }
        """
    }

    private static func page(_ connection: String) -> String {
        """
        query($owner: String!, $name: String!, $number: Int!, $cursor: String!) {
          repository(owner: $owner, name: $name) { pullRequest(number: $number) { \(connection) } }
        }
        """
    }

    static let moreThreads = page("reviewThreads(first: 100, after: $cursor) { pageInfo { hasNextPage endCursor } nodes { \(thread) } }")
    static let earlierComments = page("comments(last: 50, before: $cursor) { pageInfo { hasPreviousPage startCursor } nodes { \(conversationComment) } }")
    static let earlierReviews = page("reviews(last: 50, before: $cursor) { pageInfo { hasPreviousPage startCursor } nodes { \(review) } }")
    static let moreThreadComments = """
    query($id: ID!, $cursor: String!) {
      node(id: $id) { ... on PullRequestReviewThread {
        comments(first: 50, after: $cursor) { pageInfo { hasNextPage endCursor } nodes { \(threadComment) } }
      } }
    }
    """
    static let resolveThread = """
    mutation($id: ID!) { resolveReviewThread(input: {threadId: $id}) { thread { isResolved } } }
    """
    static let pullRequestHead = """
    query($owner: String!, $name: String!, $number: Int!) {
      repository(owner: $owner, name: $name) { pullRequest(number: $number) { id headRefOid } }
    }
    """
    static let rebaseBranch = """
    mutation($id: ID!, $head: GitObjectID!) {
      updatePullRequestBranch(input: {pullRequestId: $id, expectedHeadOid: $head, updateMethod: REBASE}) {
        pullRequest { headRefOid }
      }
    }
    """
}

/// The shapes GitHub's GraphQL API answers with.
enum Wire {
    struct PageInfo: Decodable {
        let hasNextPage: Bool?
        let endCursor: String?
        let hasPreviousPage: Bool?
        let startCursor: String?
        var nextCursor: String? { hasNextPage == true ? endCursor : nil }
        var previousCursor: String? { hasPreviousPage == true ? startCursor : nil }
    }

    struct Connection<Node: Decodable>: Decodable {
        let pageInfo: PageInfo
        let nodes: [Node]
    }

    struct Nodes<Node: Decodable>: Decodable {
        let nodes: [Node]
    }

    struct Actor: Decodable {
        let login: String
        /// `User`, `Bot`, `Organization`, `Mannequin` and so on; asked for on thread comments only.
        let kind: String?

        enum CodingKeys: String, CodingKey {
            case login
            case kind = "__typename"
        }

        var isBot: Bool { kind == "Bot" }
    }
    struct Label: Decodable { let name: String }
    struct NamedRepository: Decodable { let nameWithOwner: String }
    struct ReviewID: Decodable { let databaseId: Int? }

    /// GitHub returns a null author for deleted accounts.
    static func login(_ actor: Actor?) -> String { actor?.login ?? "ghost" }

    struct Limit: Decodable {
        let remaining: Int
        let resetAt: Date
        let cost: Int
        var value: RateLimit { RateLimit(remaining: remaining, resetAt: resetAt, cost: cost) }
    }

    struct Summary: Decodable {
        struct BaseRef: Decodable {
            struct Target: Decodable { let oid: String }
            let target: Target?
        }

        let number: Int
        let title: String
        let url: String
        let author: Actor?
        let isDraft: Bool
        let labels: Nodes<Label>?
        let headRefOid: String
        let headRefName: String
        let baseRefName: String
        let baseRefOid: String
        let baseRef: BaseRef?
        let updatedAt: Date
        let createdAt: Date
        let headRepository: NamedRepository?
        let reviewDecision: String?

        var summary: PullRequestSummary {
            PullRequestSummary(
                number: number, title: title, url: url, author: Wire.login(author), isDraft: isDraft,
                labels: labels?.nodes.map(\.name) ?? [], headOid: headRefOid, headRefName: headRefName,
                // `baseRefOid` stays where the base branch was when GitHub last recorded it, so a branch that has
                // fallen behind is only seen from the branch's own tip. Nil once the base branch is deleted.
                baseRefName: baseRefName, baseOid: baseRef?.target?.oid ?? baseRefOid, updatedAt: updatedAt, createdAt: createdAt,
                headRepository: headRepository?.nameWithOwner, reviewDecision: reviewDecision
            )
        }
    }

    struct ListResponse: Decodable {
        struct Repository: Decodable {
            let viewerPermission: String?
            let pullRequests: Connection<Summary>
        }
        let repository: Repository?
        let rateLimit: Limit?
    }

    struct Comment: Decodable {
        let id: String
        let databaseId: Int?
        let author: Actor?
        let body: String
        let createdAt: Date
        let url: String
        let pullRequestReview: ReviewID?

        var comment: ThreadComment {
            ThreadComment(
                id: id, databaseId: databaseId, author: Wire.login(author), body: body,
                createdAt: createdAt, url: url, reviewDatabaseId: pullRequestReview?.databaseId, isBot: author?.isBot ?? false
            )
        }
    }

    struct Thread: Decodable {
        let id: String
        let isResolved: Bool
        let isOutdated: Bool
        let path: String
        let line: Int?
        let diffSide: String?
        let resolvedBy: Actor?
        let comments: Connection<Comment>

        func thread(comments: [ThreadComment]) -> ReviewThread {
            ReviewThread(
                id: id, isResolved: isResolved, isOutdated: isOutdated, path: path, line: line,
                side: diffSide, resolvedBy: resolvedBy?.login, comments: comments
            )
        }
    }

    struct Review: Decodable {
        let id: String
        let databaseId: Int?
        let author: Actor?
        let body: String
        let state: String
        let submittedAt: Date?
        let url: String

        var review: SubmittedReview {
            SubmittedReview(
                id: id, databaseId: databaseId, author: Wire.login(author), body: body,
                state: state, submittedAt: submittedAt, url: url
            )
        }
    }

    struct Closing: Decodable { let actor: Actor? }

    struct Detail: Decodable {
        let number: Int
        let state: PullRequestState
        let body: String
        let mergedBy: Actor?
        let timelineItems: Nodes<Closing>?
        let reviewThreads: Connection<Thread>
        let comments: Connection<Comment>
        let reviews: Connection<Review>

        var closedBy: String? {
            state == .open ? nil : mergedBy?.login ?? timelineItems?.nodes.last?.actor?.login
        }
    }

    struct DetailResponse: Decodable {
        let repository: [String: Detail?]?
        let rateLimit: Limit?
    }

    struct PagedPullRequest: Decodable {
        struct Repository: Decodable {
            struct PullRequest: Decodable {
                let reviewThreads: Connection<Thread>?
                let comments: Connection<Comment>?
                let reviews: Connection<Review>?
            }
            let pullRequest: PullRequest?
        }
        let repository: Repository?
    }

    struct ThreadPage: Decodable {
        struct Node: Decodable { let comments: Connection<Comment>? }
        let node: Node?
    }
}
