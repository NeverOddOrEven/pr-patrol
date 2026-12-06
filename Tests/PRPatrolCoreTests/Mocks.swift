import Foundation
@testable import PRPatrolCore

/// Serves canned data and records every write.
actor MockGitHub: GitHubClient {
    var viewer = "me"
    var pullRequests: [PullRequestSummary] = []
    var details: [Int: PullRequestDetail] = [:]
    var listError: GitHubError?
    var pendingReview: Int?
    var reviewErrors: [GitHubError] = []
    var resolveError: GitHubError?

    private(set) var reviews: [ReviewRequest] = []
    private(set) var replies: [(comment: Int, body: String)] = []
    private(set) var resolved: [String] = []
    private(set) var detailRequests: [[Int]] = []

    func set(viewer: String) { self.viewer = viewer }
    func set(pullRequests: [PullRequestSummary]) { self.pullRequests = pullRequests }
    func set(detail: PullRequestDetail) { details[detail.number] = detail }
    func set(listError: GitHubError?) { self.listError = listError }
    func set(pendingReview: Int?) { self.pendingReview = pendingReview }
    func set(reviewErrors: [GitHubError]) { self.reviewErrors = reviewErrors }
    func set(resolveError: GitHubError?) { self.resolveError = resolveError }

    func viewerLogin() -> String { viewer }
    func serverVersion() -> String? { nil }
    func rateLimit() -> RateLimit? { nil }

    func openPullRequests(in repo: RepoRef) throws -> RepositorySnapshot {
        if let listError { throw listError }
        return RepositorySnapshot(pullRequests: pullRequests)
    }

    func pullRequestDetails(_ numbers: [Int], in repo: RepoRef) -> [PullRequestDetail] {
        detailRequests.append(numbers)
        return numbers.map { details[$0] ?? PullRequestDetail(number: $0) }
    }

    func pendingReviewID(on pr: PRRef, by login: String) -> Int? { pendingReview }

    func createReview(_ request: ReviewRequest, on pr: PRRef) throws -> CreatedReview {
        reviews.append(request)
        if !reviewErrors.isEmpty { throw reviewErrors.removeFirst() }
        return CreatedReview(databaseId: 1000 + reviews.count, url: "https://example.invalid/review")
    }

    func comments(inReview reviewID: Int, on pr: PRRef) -> [PostedComment] {
        (reviews.last?.comments ?? []).enumerated().map {
            PostedComment(databaseId: reviewID * 100 + $0.offset, nodeID: "C\($0.offset)", body: $0.element.body)
        }
    }

    func reply(toComment commentID: Int, body: String, on pr: PRRef) -> PostedComment {
        replies.append((commentID, body))
        return PostedComment(databaseId: 9000 + replies.count, nodeID: "R\(replies.count)", body: body)
    }

    func resolveThread(id: String) throws {
        if let resolveError { throw resolveError }
        resolved.append(id)
    }
}

struct MockClients: GitHubClientProviding {
    let mock: MockGitHub
    func client(for host: GitHubHost) -> any GitHubClient { mock }
}

/// A clock tests can move.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ date: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        self.date = date
    }

    var now: Date { lock.withLock { date } }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { date += seconds }
    }
}
