import Foundation
import Testing
@testable import PRPatrolCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func thread(_ id: String, resolved: Bool) -> ReviewThread {
    ReviewThread(id: id, isResolved: resolved, comments: [ThreadComment(id: id + "c", author: "someone", body: "x")])
}

private func review(_ author: String, _ state: String, minutes: TimeInterval = 0) -> SubmittedReview {
    SubmittedReview(id: "\(author)-\(state)-\(minutes)", author: author, state: state, submittedAt: now.addingTimeInterval(minutes * 60))
}

private func overview(
    mine: Bool = false, eligible: Bool = true, state: PullRequestState = .open, reviewed: String? = "h1",
    threads: [ReviewThread] = [], reviews: [SubmittedReview] = [], detail: Bool = true,
    latest: RunStatus? = nil, pending: Bool = false
) -> PROverview {
    var record = PRRecord(
        ref: PRRef(repo: RepoRef(host: "github.com", owner: "o", name: "r"), number: 1),
        summary: PullRequestSummary(number: 1, title: "t", author: mine ? "me" : "them", headOid: "h1"),
        eligibility: Eligibility(isMine: mine, exclusion: eligible ? nil : "no label")
    )
    record.state = state
    record.lastReviewedSha = reviewed
    record.detail = detail ? PullRequestDetail(number: 1, threads: threads, reviews: reviews) : nil
    func run(_ status: RunStatus) -> RunRecord {
        RunRecord(
            id: "r", prKey: record.key, harnessId: "h", agent: .claude, mode: .headless, effort: "default",
            context: "default", postMode: .comment, status: status, startedAt: now, headSha: "h1"
        )
    }
    return PROverview(
        pr: record, unseen: [], latestRun: latest.map(run), trackedThreads: [], pendingRun: pending ? run(.findingsReady) : nil,
        viewer: "me"
    )
}

@Suite struct ApprovalTests {
    @Test func aReviewedPullRequestWithNothingOpenIsReadyToApprove() {
        #expect(Approval.isReady(overview()))
        #expect(Approval.isReady(overview(threads: [thread("a", resolved: true), thread("b", resolved: true)])))
        #expect(PRFilter.readyToApprove.includes(overview(), hasSession: false))
        // A change since my review doesn't take it off the list: its threads being resolved is what I asked for.
        #expect(Approval.isReady(overview(reviewed: "older")))
    }

    @Test func anOpenThreadFromAnyoneKeepsItOffTheList() {
        let open = overview(threads: [thread("a", resolved: true), thread("b", resolved: false)])
        #expect(!Approval.isReady(open))
        #expect(Approval.reservations(open) == ["1 review thread is unresolved"])
        #expect(Approval.isPossible(open))
    }

    @Test func itMustHaveBeenReviewedByMeThroughPRPatrolOrOnGitHub() {
        let never = overview(reviewed: nil, reviews: [review("someone", "APPROVED")])
        #expect(!Approval.isReady(never))
        #expect(Approval.reservations(never) == ["you haven't reviewed it"])
        #expect(Approval.isReady(overview(reviewed: nil, reviews: [review("Me", "COMMENTED")])))
        #expect(!Approval.isReady(overview(reviewed: nil, reviews: [review("me", "PENDING")])))
    }

    @Test func findingsNotYetPostedAndAReviewStillRunningAreOpenToo() {
        #expect(!Approval.isReady(overview(pending: true)))
        #expect(!Approval.isReady(overview(latest: .running)))
        #expect(Approval.isReady(overview(latest: .posted)))
    }

    @Test func oneIHaveApprovedIsDoneUnlessTheApprovalWasWithdrawn() {
        let approved = overview(reviews: [review("me", "CHANGES_REQUESTED"), review("me", "APPROVED", minutes: 5)])
        #expect(Approval.isApprovedByMe(approved))
        #expect(!Approval.isReady(approved))
        #expect(!Approval.isPossible(approved))
        // My latest verdict is what counts, and a comment afterwards doesn't change it.
        #expect(Approval.isReady(overview(reviews: [review("me", "APPROVED"), review("me", "CHANGES_REQUESTED", minutes: 5)])))
        #expect(!Approval.isReady(overview(reviews: [review("me", "APPROVED"), review("me", "COMMENTED", minutes: 5)])))
        #expect(Approval.isReady(overview(reviews: [review("me", "APPROVED"), review("me", "DISMISSED", minutes: 5)])))
        // Someone else's approval isn't mine.
        #expect(Approval.isReady(overview(reviews: [review("someone", "APPROVED")])))
    }

    @Test func anApprovalIsMarkedAsMineOnSomeoneElsesAndAsTheReviewersOnMyOwn() {
        #expect(Approval.mark(overview()) == nil)
        #expect(Approval.mark(overview(reviews: [review("someone", "APPROVED")])) == nil)
        let both = overview(reviews: [review("Me", "APPROVED"), review("someone", "APPROVED")])
        #expect(Approval.mark(both) == ApprovalMark(byMe: true, others: ["someone"]))
        #expect(Approval.mark(overview(reviews: [review("me", "APPROVED"), review("me", "DISMISSED", minutes: 5)])) == nil)
        #expect(Approval.mark(overview(state: .merged, reviews: [review("me", "APPROVED")])) == nil)

        let approved = [review("a", "APPROVED"), review("b", "APPROVED", minutes: 1)]
        #expect(Approval.mark(overview(mine: true, reviews: approved)) == ApprovalMark(byMe: false, others: ["a", "b"]))
        #expect(Approval.mark(overview(mine: true, reviews: approved + [review("c", "CHANGES_REQUESTED")])) == nil)
        #expect(Approval.mark(overview(mine: true)) == nil)
        // Where the branch requires reviews, GitHub says whether it has enough of them.
        var required = overview(mine: true, reviews: approved)
        required.pr.reviewDecision = "REVIEW_REQUIRED"
        #expect(Approval.mark(required) == nil)
        required.pr.reviewDecision = "APPROVED"
        #expect(Approval.mark(required) == ApprovalMark(byMe: false, others: ["a", "b"]))
    }

    @Test func myOwnClosedIneligibleAndUnreadPullRequestsAreNeverReady() {
        #expect(!Approval.isReady(overview(mine: true)))
        #expect(!Approval.isReady(overview(state: .merged)))
        #expect(!Approval.isReady(overview(eligible: false)))
        #expect(!Approval.isReady(overview(detail: false)))
        #expect(!Approval.isPossible(overview(mine: true)))
    }
}

/// Stands in for both the login shell, which finds nothing, and gh.
private final class FakeGh: ProcessRunning, @unchecked Sendable {
    // Guards `seen`.
    private let lock = NSLock()
    private var seen: [ProcessSpec] = []
    let path: String
    let failure: String?

    init(path: String, failure: String? = nil) {
        self.path = path
        self.failure = failure
    }

    func run(_ spec: ProcessSpec, timeout: Duration?) async throws -> ProcessResult {
        guard spec.executable == path else {
            return ProcessResult(status: 1, standardOutput: Data(), standardError: Data(), timedOut: false)
        }
        lock.withLock { seen.append(spec) }
        return ProcessResult(
            status: failure == nil ? 0 : 1, standardOutput: Data(), standardError: Data((failure ?? "").utf8), timedOut: false
        )
    }

    var calls: [ProcessSpec] { lock.withLock { seen } }
}

private struct OneToken: TokenProviding {
    func token(for host: GitHubHost) -> String { "kept-token" }
    func invalidate(host: String) {}
}

@Suite struct PullRequestApproverTests {
    private let pr = PRRef(repo: RepoRef(host: "ghe.example.com", owner: "org", name: "repo"), number: 42)

    private func approver(failure: String? = nil) throws -> (PullRequestApprover, FakeGh, TemporaryDirectory) {
        let temporary = try TemporaryDirectory()
        let gh = try temporary.write("#!/bin/sh\n", to: "bin/gh")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
        let runner = FakeGh(path: gh.path, failure: failure)
        let shell = LoginShell(runner: runner, fallback: ["PATH": temporary.path("bin").path, "GH_TOKEN": "from-the-shell"])
        return (PullRequestApprover(shell: shell, tokens: OneToken(), runner: runner), runner, temporary)
    }

    @Test func itAsksGhToApproveThePullRequestByNumberInItsRepositoryAndHost() async throws {
        let (approver, gh, temporary) = try approver()
        try await approver.approve(pr, host: GitHubHost(host: "ghe.example.com"))
        let call = try #require(gh.calls.first)
        #expect(gh.calls.count == 1)
        #expect(call.arguments == ["pr", "review", "42", "--approve", "--repo", "ghe.example.com/org/repo"])
        // As gh's own stored identity, and never waiting on a question.
        #expect(call.environment["GH_TOKEN"] == nil)
        #expect(call.environment["GH_PROMPT_DISABLED"] == "1")
        _ = temporary
    }

    @Test func aHostWhoseTokenPRPatrolKeepsLendsItToGh() async throws {
        let (approver, gh, temporary) = try approver()
        try await approver.approve(pr, host: GitHubHost(host: "ghe.example.com", auth: .keychainToken))
        #expect(gh.calls.first?.environment["GH_TOKEN"] == "kept-token")
        #expect(gh.calls.first?.environment["GH_ENTERPRISE_TOKEN"] == "kept-token")
        _ = temporary
    }

    @Test func whatGhSaysWhenItRefusesIsTheError() async throws {
        let (approver, _, temporary) = try approver(failure: "failed to create review: Can not approve your own pull request\n")
        await #expect {
            try await approver.approve(pr, host: GitHubHost(host: "ghe.example.com"))
        } throws: { ($0 as? ProcessFailure)?.message == "failed to create review: Can not approve your own pull request" }
        _ = temporary
    }
}
