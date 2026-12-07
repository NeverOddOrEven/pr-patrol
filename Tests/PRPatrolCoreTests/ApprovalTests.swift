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

    @Test func myOwnClosedIneligibleAndUnreadPullRequestsAreNeverReady() {
        #expect(!Approval.isReady(overview(mine: true)))
        #expect(!Approval.isReady(overview(state: .merged)))
        #expect(!Approval.isReady(overview(eligible: false)))
        #expect(!Approval.isReady(overview(detail: false)))
        #expect(!Approval.isPossible(overview(mine: true)))
    }
}
