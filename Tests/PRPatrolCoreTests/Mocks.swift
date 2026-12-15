import Foundation
@testable import PRPatrolCore

/// Serves canned data and records every write.
actor MockGitHub: GitHubClient {
    var viewer = "me"
    var pullRequests: [PullRequestSummary] = []
    var details: [Int: PullRequestDetail] = [:]
    var listError: GitHubError?
    var detailError: GitHubError?
    var pendingReview: Int?
    func checkContentsAccess(in repo: RepoRef) throws {}
    var reviewErrors: [GitHubError] = []
    var resolveError: GitHubError?
    var losesNextAnswer = false
    var reviewDelay: Duration?

    private(set) var reviews: [ReviewRequest] = []
    private(set) var replies: [(comment: Int, body: String)] = []
    private(set) var issueComments: [(number: Int, body: String)] = []
    var issueCommentError: GitHubError?
    private(set) var createdPullRequests: [(head: String, base: String, title: String, body: String, draft: Bool)] = []
    private(set) var updatedPullRequests: [(number: Int, title: String, body: String)] = []
    /// Thrown by the pull request creations, in turn, one each.
    var createErrors: [GitHubError?] = []
    func set(createErrors: [GitHubError?]) { self.createErrors = createErrors }
    func set(issueCommentError: GitHubError?) { self.issueCommentError = issueCommentError }
    private(set) var resolved: [String] = []
    private(set) var detailRequests: [[Int]] = []
    var names: [String: String] = [:]
    private(set) var nameRequests: [[String]] = []

    var nameError: GitHubError?

    func set(names: [String: String]) { self.names = names }
    func set(nameError: GitHubError?) { self.nameError = nameError }

    var commitLogins: [Int: [String: String]] = [:]
    func commitAuthors(of pr: PRRef) -> [String: String] { commitLogins[pr.number] ?? [:] }
    func set(commitLogins: [String: String], on number: Int) { self.commitLogins[number] = commitLogins }

    func profileNames(of logins: [String]) throws -> [String: String] {
        nameRequests.append(logins)
        if let nameError { throw nameError }
        return names.filter { logins.contains($0.key) }
    }

    func set(viewer: String) { self.viewer = viewer }
    func loseNextAnswer() { losesNextAnswer = true }
    func set(reviewDelay: Duration?) { self.reviewDelay = reviewDelay }
    func set(pullRequests: [PullRequestSummary]) { self.pullRequests = pullRequests }
    func set(detail: PullRequestDetail) { details[detail.number] = detail }
    func set(listError: GitHubError?) { self.listError = listError }
    func set(detailError: GitHubError?) { self.detailError = detailError }
    func set(pendingReview: Int?) { self.pendingReview = pendingReview }
    func set(reviewErrors: [GitHubError]) { self.reviewErrors = reviewErrors }
    func set(resolveError: GitHubError?) { self.resolveError = resolveError }

    /// Stands in for GitHub's own rebase: given the pull request and the head it must still have, the new head.
    var rebaser: (@Sendable (PRRef, String) async throws -> String)?
    /// Where GitHub says a pull request's head is.
    var headReader: (@Sendable (PRRef) async throws -> String)?
    private(set) var rebaseRequests: [(number: Int, expectedHead: String)] = []

    func set(rebaser: (@Sendable (PRRef, String) async throws -> String)?) { self.rebaser = rebaser }
    func set(headReader: (@Sendable (PRRef) async throws -> String)?) { self.headReader = headReader }

    func rebaseBranch(of pr: PRRef, expectedHead: String) async throws -> String {
        rebaseRequests.append((pr.number, expectedHead))
        guard let rebaser else { throw GitHubError.unsupported("No rebase was expected.") }
        return try await rebaser(pr, expectedHead)
    }

    func headSha(of pr: PRRef) async throws -> String {
        guard let headReader else { throw GitHubError.unsupported("No head was expected to be read.") }
        return try await headReader(pr)
    }

    func viewerLogin() -> String { viewer }
    func serverVersion() -> String? { nil }
    func rateLimit() -> RateLimit? { nil }

    func openPullRequests(in repo: RepoRef) throws -> RepositorySnapshot {
        if let listError { throw listError }
        return RepositorySnapshot(pullRequests: pullRequests)
    }

    func pullRequestDetails(_ numbers: [Int], in repo: RepoRef) throws -> [PullRequestDetail] {
        detailRequests.append(numbers)
        if let detailError { throw detailError }
        return numbers.map { details[$0] ?? PullRequestDetail(number: $0) }
    }

    func pendingReviewID(on pr: PRRef, by login: String) -> Int? { pendingReview }

    // Posted reviews show up in later reads, as threads, the way GitHub's would.
    func createReview(_ request: ReviewRequest, on pr: PRRef) async throws -> CreatedReview {
        if let reviewDelay { try await Task.sleep(for: reviewDelay) }
        reviews.append(request)
        if !reviewErrors.isEmpty { throw reviewErrors.removeFirst() }
        let id = 1000 + reviews.count
        var detail = details[pr.number] ?? PullRequestDetail(number: pr.number)
        detail.reviews.append(SubmittedReview(id: "R\(id)", databaseId: id, author: viewer, body: request.body))
        for (offset, comment) in request.comments.enumerated() {
            let posted = ThreadComment(id: "C\(id)-\(offset)", databaseId: id * 100 + offset, author: viewer, body: comment.body)
            detail.threads.append(ReviewThread(id: "T\(id)-\(offset)", path: comment.path, line: comment.line, comments: [posted]))
        }
        details[pr.number] = detail
        if request.event == nil { pendingReview = id }
        if losesNextAnswer {
            losesNextAnswer = false
            throw GitHubError.invalidResponse("timed out")
        }
        return CreatedReview(databaseId: id, url: "https://example.invalid/review/\(id)")
    }

    func comments(inReview reviewID: Int, on pr: PRRef) -> [PostedComment] {
        (reviews[reviewID - 1001].comments).enumerated().map {
            PostedComment(databaseId: reviewID * 100 + $0.offset, nodeID: "C\($0.offset)", body: $0.element.body)
        }
    }

    func createIssueComment(_ body: String, on pr: PRRef) throws -> PostedComment {
        if let issueCommentError { throw issueCommentError }
        issueComments.append((pr.number, body))
        return PostedComment(databaseId: 7000 + issueComments.count, nodeID: "IC\(issueComments.count)", body: body)
    }

    func createPullRequest(head: String, base: String, title: String, body: String, draft: Bool, in repo: RepoRef) throws -> CreatedPullRequest {
        if !createErrors.isEmpty, let error = createErrors.removeFirst() { throw error }
        createdPullRequests.append((head, base, title, body, draft))
        let number = 100 + createdPullRequests.count
        return CreatedPullRequest(number: number, url: "https://github.com/\(repo.fullName)/pull/\(number)")
    }

    func updatePullRequest(_ pr: PRRef, title: String, body: String) {
        updatedPullRequests.append((pr.number, title, body))
    }

    var replyError: GitHubError?
    func set(replyError: GitHubError?) { self.replyError = replyError }

    func reply(toComment commentID: Int, body: String, on pr: PRRef) throws -> PostedComment {
        if let replyError { throw replyError }
        replies.append((commentID, body))
        let id = 9000 + replies.count
        change(pr, where: { $0.comments.first?.databaseId == commentID }) {
            $0.comments.append(ThreadComment(id: "C\(id)", databaseId: id, author: viewer, body: body))
        }
        return PostedComment(databaseId: id, nodeID: "R\(replies.count)", body: body)
    }

    func resolveThread(id: String) throws {
        if let resolveError { throw resolveError }
        resolved.append(id)
        for number in details.keys {
            setThread(id, on: number, resolvedBy: viewer)
        }
    }

    func setThread(_ id: String, on number: Int, resolvedBy login: String?) {
        guard let index = details[number]?.threads.firstIndex(where: { $0.id == id }) else { return }
        details[number]?.threads[index].isResolved = login != nil
        details[number]?.threads[index].resolvedBy = login
    }

    func detail(_ number: Int) -> PullRequestDetail? { details[number] }

    private func change(_ pr: PRRef, where matches: (ReviewThread) -> Bool, _ edit: (inout ReviewThread) -> Void) {
        guard let index = details[pr.number]?.threads.firstIndex(where: matches) else { return }
        edit(&details[pr.number]!.threads[index])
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

extension StateStore {
    /// Leaves a run's saved choices unreadable, as a damaged row would be.
    func corruptTriage(runID: String) throws {
        try database.write { try $0.execute(sql: "UPDATE triage SET document = ? WHERE runId = ?", arguments: [Data("{".utf8), runID]) }
    }
}
