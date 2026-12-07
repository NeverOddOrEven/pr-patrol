import Foundation
import Testing
@testable import PRPatrolCore

private func pr(
    _ number: Int, head: String, base: String = "main", repo: String = "r", headRepository: String? = nil,
    state: PullRequestState = .open, updated: TimeInterval = 0, pinned: Bool = false
) -> PROverview {
    let ref = PRRef(repo: RepoRef(host: "github.com", owner: "o", name: repo), number: number)
    var record = PRRecord(
        ref: ref,
        summary: PullRequestSummary(
            number: number, title: "PR \(number)", author: "a", headRefName: head, baseRefName: base,
            headRepository: headRepository ?? "o/\(repo)"
        ),
        eligibility: Eligibility(isMine: false, exclusion: nil)
    )
    record.state = state
    record.updatedAt = Date(timeIntervalSince1970: updated)
    var preferences = PRPreferences(prKey: record.key)
    preferences.pinned = pinned
    return PROverview(pr: record, unseen: [], latestRun: nil, trackedThreads: [], preferences: preferences)
}

private func stacks(_ overviews: [PROverview]) -> [PRStack] { PRStacks.find(in: overviews.map(\.pr)) }

@Suite struct PRStacksTests {
    @Test func aPullRequestIsStackedOnTheOneWhoseBranchIsItsBase() throws {
        let found = stacks([pr(3, head: "c", base: "b"), pr(1, head: "a"), pr(2, head: "b", base: "a"), pr(4, head: "alone")])
        #expect(found.count == 1)
        let stack = try #require(found.first)
        #expect(stack.members.map(\.number) == [1, 2, 3])
        #expect(stack.members.map(\.depth) == [0, 1, 2])
        #expect(stack.members.map(\.parent) == [nil, "github.com/o/r#1", "github.com/o/r#2"])
        #expect(stack.summary(of: "github.com/o/r#1") == "The bottom of a stack of 3 pull requests. #2 is stacked on it.")
        #expect(stack.summary(of: "github.com/o/r#2") == "Stacked on #1. #3 is stacked on it.")
        #expect(stack.summary(of: "github.com/o/r#3") == "Stacked on #2.")
    }

    @Test func aBranchWithSeveralPullRequestsOnItMakesATree() throws {
        let stack = try #require(stacks([
            pr(1, head: "a"), pr(2, head: "b", base: "a"), pr(3, head: "c", base: "a"), pr(4, head: "d", base: "b"),
        ]).first)
        // Each is followed by what is stacked on it.
        #expect(stack.members.map(\.number) == [1, 2, 4, 3])
        #expect(stack.members.map(\.depth) == [0, 1, 2, 1])
        #expect(stack.summary(of: "github.com/o/r#1").hasSuffix("#2 and #3 are stacked on it."))
    }

    @Test func onlyOpenPullRequestsFromTheRepositorysOwnBranchesInTheSameRepositoryStack() {
        // A fork's branch `a` isn't the repository's `a`.
        #expect(stacks([pr(1, head: "a", headRepository: "fork/r"), pr(2, head: "b", base: "a")]).isEmpty)
        #expect(stacks([pr(1, head: "a", repo: "other"), pr(2, head: "b", base: "a")]).isEmpty)
        #expect(stacks([pr(1, head: "a", state: .merged), pr(2, head: "b", base: "a")]).isEmpty)
        // A pull request from a fork can still sit on one of the repository's branches.
        #expect(stacks([pr(1, head: "a"), pr(2, head: "b", base: "a", headRepository: "fork/r")]).count == 1)
    }

    @Test func branchesWithPullRequestsIntoEachOtherDontHangTheSearch() {
        let found = stacks([pr(1, head: "a", base: "b"), pr(2, head: "b", base: "a"), pr(3, head: "c", base: "b")])
        #expect(found.flatMap(\.members).count == 3)
        #expect(found.count == 1)
    }

    @Test func aStackStaysTogetherInAListFromTheBottomUpWhereItsFirstMemberWouldCome() {
        let all = [
            pr(1, head: "a", updated: 10), pr(2, head: "b", base: "a", updated: 50), pr(3, head: "c", base: "b", updated: 5),
            pr(4, head: "x", updated: 40), pr(5, head: "y", updated: 60),
        ]
        let found = stacks(all)
        #expect(PRListing.order(all, by: .updated).map(\.pr.number) == [5, 2, 4, 1, 3])
        #expect(PRListing.order(all, by: .updated, keeping: found).map(\.pr.number) == [5, 1, 2, 3, 4])
        // Only the members a list shows are in it, and a pinned one brings the rest up with it.
        let some = [all[0], pr(3, head: "c", base: "b", updated: 5, pinned: true), all[3], all[4]]
        #expect(PRListing.order(some, by: .updated, keeping: found).map(\.pr.number) == [1, 3, 5, 4])
    }

    @Test func aRowIsIndentedOnlyUnderTheMembersListedWithIt() throws {
        let stack = try #require(stacks([pr(1, head: "a"), pr(2, head: "b", base: "a"), pr(3, head: "c", base: "b")]).first)
        let keys = stack.members.map(\.key)
        #expect(stack.depth(of: keys[2], among: Set(keys)) == 2)
        #expect(stack.depth(of: keys[2], among: [keys[0], keys[2]]) == 1)
        #expect(stack.depth(of: keys[2], among: [keys[2]]) == 0)
        #expect(stack.depth(of: keys[0], among: Set(keys)) == 0)
    }
}
