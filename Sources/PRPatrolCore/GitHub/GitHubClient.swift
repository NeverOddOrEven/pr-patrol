import Foundation

public enum GitHubError: LocalizedError, Equatable {
    case unauthorized(host: String)
    case ssoRequired(url: String?)
    case forbidden(String)
    case notFound(String)
    case validationFailed(String)
    case rateLimited(resetAt: Date?)
    case server(status: Int, message: String)
    case graphQL([String])
    case unsupported(String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized(let host):
            "GitHub rejected the token for \(host). Sign in again (gh auth login --hostname \(host)) or update the stored token."
        case .ssoRequired(let url):
            "The token isn't authorized for this organization's single sign-on." + (url.map { " Authorize it at \($0)" } ?? "")
        case .forbidden(let message): "GitHub refused the request: \(message)"
        case .notFound(let what): "Not found, or the token can't see it: \(what)"
        case .validationFailed(let message): "GitHub rejected the request as invalid: \(message)"
        case .rateLimited(let reset):
            "GitHub rate limit reached." + (reset.map { " Resets at \($0.formatted(date: .omitted, time: .shortened))." } ?? "")
        case .server(let status, let message): "GitHub returned \(status): \(message)"
        case .graphQL(let messages): messages.joined(separator: "\n")
        case .unsupported(let message): message
        case .invalidResponse(let message): "Unexpected response from GitHub: \(message)"
        }
    }
}

/// Everything PR Patrol asks of one GitHub host.
public protocol GitHubClient: Sendable {
    func viewerLogin() async throws -> String
    func openPullRequests(in repo: RepoRef) async throws -> RepositorySnapshot
    /// Throws if the token can't read the repository's contents.
    func checkContentsAccess(in repo: RepoRef) async throws
    func pullRequestDetails(_ numbers: [Int], in repo: RepoRef) async throws -> [PullRequestDetail]
    /// Nil on github.com.
    func serverVersion() async throws -> String?
    func rateLimit() async -> RateLimit?

    func pendingReviewID(on pr: PRRef, by login: String) async throws -> Int?
    func createReview(_ request: ReviewRequest, on pr: PRRef) async throws -> CreatedReview
    func comments(inReview reviewID: Int, on pr: PRRef) async throws -> [PostedComment]
    func reply(toComment commentID: Int, body: String, on pr: PRRef) async throws -> PostedComment
    func resolveThread(id: String) async throws
    /// A comment in the pull request's conversation, not on its code.
    func createIssueComment(_ body: String, on pr: PRRef) async throws -> PostedComment
    /// Opens a pull request from `head`, a branch of `repo` itself, into `base`.
    func createPullRequest(head: String, base: String, title: String, body: String, draft: Bool, in repo: RepoRef) async throws -> CreatedPullRequest
    /// Replaces the pull request's title and description.
    func updatePullRequest(_ pr: PRRef, title: String, body: String) async throws

    /// The profile name of each login that has one, keyed by the login as GitHub spells it. A login that is gone,
    /// or isn't a user's, is left out.
    func profileNames(of logins: [String]) async throws -> [String: String]
    /// The GitHub login of each of the pull request's commits whose author GitHub can name, by commit id. GitHub
    /// lists at most 250 commits.
    func commitAuthors(of pr: PRRef) async throws -> [String: String]

    /// Has GitHub rebase the pull request's branch onto its base branch, as its "Update with rebase" does, provided
    /// the head is still `expectedHead`. GitHub makes the new commits itself, as the token's user.
    /// - Returns: The head GitHub reports afterwards, which may still be `expectedHead` if it hasn't moved the branch yet.
    func rebaseBranch(of pr: PRRef, expectedHead: String) async throws -> String
    func headSha(of pr: PRRef) async throws -> String

    /// A classic token's scopes, as GitHub lists them. Nil for a fine-grained or app token, whose permissions GitHub
    /// doesn't list.
    func tokenScopes() async throws -> [String]?
}

extension GitHubClient {
    public func tokenScopes() async throws -> [String]? { nil }
    public func profileNames(of logins: [String]) async throws -> [String: String] { [:] }
    public func commitAuthors(of pr: PRRef) async throws -> [String: String] { [:] }
    public func rebaseBranch(of pr: PRRef, expectedHead: String) async throws -> String {
        throw GitHubError.unsupported("This client can't ask GitHub to rebase a branch.")
    }
    public func headSha(of pr: PRRef) async throws -> String {
        throw GitHubError.unsupported("This client can't read a pull request's head.")
    }
}

public protocol GitHubClientProviding: Sendable {
    func client(for host: GitHubHost) async -> any GitHubClient
}
