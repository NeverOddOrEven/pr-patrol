import Foundation
import Testing
@testable import PRPatrolCore

extension FakeRemote {
    /// Does to `pr-<number>` what GitHub's "Update with rebase" does, or refuses as GitHub would.
    /// - Parameter keepingReplaced: Replays every commit the branch has that `base` doesn't, keeping any that come
    ///   out empty, rather than leaving out those `base` already has a copy of.
    func gitHubRebase(_ number: Int, onto base: String, expectedHead: String, keepingReplaced: Bool = false) async throws -> String {
        guard try await run("rev-parse", "pr-\(number)") == expectedHead else {
            throw GitHubError.graphQL(["Expected head oid doesn't match the pull request's head."])
        }
        try await run("checkout", "--quiet", "pr-\(number)")
        do {
            if keepingReplaced {
                try await run("rebase", "--quiet", "--reapply-cherry-picks", "--empty=keep", base)
            } else {
                try await run("rebase", "--quiet", base)
            }
        } catch {
            _ = try? await run("rebase", "--abort")
            try await run("checkout", "--quiet", "main")
            throw GitHubError.graphQL(["Merge conflict between base and head."])
        }
        try await publish(number)
        let head = try await run("rev-parse", "HEAD")
        try await run("checkout", "--quiet", "main")
        return head
    }
}

/// #1 on `pr-1` changing `a.txt`, and #2 on `pr-2` stacked on it adding `c.txt`; GitHub rebases as `gitHubRebase` does.
func stackWorld(keepingReplaced: Bool = false) async throws -> (world: RunWorld, one: String, two: String) {
    let world = try await RunWorld()
    let remote = world.remote
    let one = try await remote.run("rev-parse", "pr-1")
    try await remote.run("checkout", "--quiet", "-B", "pr-2", "pr-1")
    try await remote.write(["c.txt": "c\n"])
    let two = try await remote.commit("PR 2")
    try await remote.publish(2)
    try await remote.run("checkout", "--quiet", "main")
    var first = try #require(try await world.state.pr(world.key(1)))
    first.headRef = "pr-1"
    first.headRepository = remote.repo.fullName
    try await world.state.save(first)
    let summary = PullRequestSummary(
        number: 2, title: "t", author: "other", headOid: two, headRefName: "pr-2", baseRefName: "pr-1",
        headRepository: remote.repo.fullName
    )
    try await world.state.save(PRRecord(
        ref: PRRef(repo: remote.repo, number: 2), summary: summary, eligibility: Eligibility(isMine: false, exclusion: nil)
    ))
    await world.github.set(rebaser: { pr, expected in
        try await remote.gitHubRebase(pr.number, onto: pr.number == 1 ? "main" : "pr-\(pr.number - 1)",
                                      expectedHead: expected, keepingReplaced: keepingReplaced)
    })
    await world.github.set(headReader: { pr in try await remote.run("rev-parse", "pr-\(pr.number)") })
    return (world, one, two)
}

@Suite(.serialized) struct GitHubRebaseTests {
    private func world(mainChanges: [String: String]) async throws -> (RunWorld, head: String) {
        let (world, head, _) = try await stackWorld()
        try await world.remote.write(mainChanges)
        try await world.remote.commit("more on main")
        return (world, head)
    }

    @Test func gitHubRebasesTheBranchAndPRPatrolPushesNothing() async throws {
        let (world, head) = try await world(mainChanges: ["other.txt": "newer\n"])
        let result = try await world.coordinator.rebase(prKey: world.key(1))
        let moved = try await world.remote.run("rev-parse", "pr-1")
        #expect(result == .rebased(from: head, to: moved, changed: nil))
        #expect(moved != head)
        #expect(try await world.remote.run("rev-parse", "pr-1^") == world.remote.run("rev-parse", "main"))
        // GitHub was asked once, with the head as just fetched for the lease.
        let asked = await world.github.rebaseRequests
        #expect(asked.map(\.number) == [1])
        #expect(asked.map(\.expectedHead) == [head])
        #expect(await world.coordinator.openSessions().isEmpty)
    }

    @Test func aPullRequestRefBehindTheBranchIsFetchedAgainRatherThanTrusted() async throws {
        let (world, _) = try await world(mainChanges: ["other.txt": "newer\n"])
        let remote = world.remote
        let ref = PRRef(repo: remote.repo, number: 1)
        // Pushed to the branch, and GitHub hasn't moved the pull request's ref yet.
        try await remote.run("checkout", "--quiet", "pr-1")
        try await remote.write(["b.txt": "pushed\n"])
        let pushed = try await remote.commit("pushed just now")
        try await remote.run("checkout", "--quiet", "main")
        await #expect(throws: GitFailure.self) {
            try await remote.worktrees.checkRebase(ref, host: remote.host, baseRef: "main", branch: "pr-1", head: pushed, patience: [])
        }
        try await remote.run("update-ref", "refs/pull/1/head", pushed)
        guard case .ready(let fetched) = try await remote.worktrees.checkRebase(
            ref, host: remote.host, baseRef: "main", branch: "pr-1", head: pushed, patience: []
        ) else {
            Issue.record("A pull request ref that caught up wasn't ready.")
            return
        }
        #expect(fetched.headSha == pushed)
    }

    @Test func aRebaseGitHubRefusesChangesNothingAndIsForASession() async throws {
        let (world, head) = try await world(mainChanges: ["a.txt": "conflicting\n"])
        let result = try await world.coordinator.rebase(prKey: world.key(1))
        #expect(result == .needsSession("GitHub refused to rebase it (Merge conflict between base and head)"))
        #expect(try await world.remote.run("rev-parse", "pr-1") == head)
        #expect(await world.coordinator.openSessions().isEmpty)
    }

    @Test func aRequestThatFailsForAnyOtherReasonIsAnErrorAndNotASession() async throws {
        let (world, _) = try await world(mainChanges: ["other.txt": "newer\n"])
        await world.github.set(rebaser: { _, _ in throw GitHubError.forbidden("Resource not accessible by integration") })
        await #expect(throws: GitHubError.forbidden("Resource not accessible by integration")) {
            try await world.coordinator.rebase(prKey: world.key(1))
        }
        #expect(!GitHubRebase.isRefusal(GitHubError.unauthorized(host: "github.com")))
        #expect(!GitHubRebase.isRefusal(GitHubError.rateLimited(resetAt: nil)))
        #expect(GitHubRebase.isRefusal(GitHubError.validationFailed("x")))
        #expect(await world.coordinator.openSessions().isEmpty)
    }

    @Test func workInTheBranchWorktreeIsForASessionAndGitHubIsNotAsked() async throws {
        let (world, head) = try await world(mainChanges: ["other.txt": "newer\n"])
        let ref = PRRef(repo: world.remote.repo, number: 1)
        let inputs = WorktreeManager.FixInputs(
            context: world.remote.context(1), feedback: FeedbackContext(threads: [], reviews: [], conversation: []), viewer: "me"
        )
        let fix = try await world.remote.worktrees.prepareFix(ref, host: world.remote.host, branch: "pr-1", inputs: inputs)
        try world.remote.temporary.write("work in progress\n", to: "home/worktrees/org/repo/fix-1/a.txt")
        #expect(try await world.coordinator.rebase(prKey: world.key(1))
            == .needsSession("its branch worktree holds changes or commits that aren't on GitHub"))
        #expect(await world.github.rebaseRequests.isEmpty)
        #expect(try await world.remote.run("rev-parse", "pr-1") == head)

        // One that holds nothing doesn't stand in the way, and goes: it would otherwise seem to hold the old commits.
        _ = try await world.remote.git.run(["checkout", "--quiet", "--", "a.txt"], in: fix.url)
        guard case .rebased = try await world.coordinator.rebase(prKey: world.key(1)) else {
            Issue.record("A settled branch worktree blocked the rebase.")
            return
        }
        #expect(!world.remote.worktrees.hasFixWorktree(ref))
    }

    @Test func aBranchWithEverythingOnItsBaseIsNotSentToGitHub() async throws {
        let (world, _, _) = try await stackWorld()
        await #expect {
            try await world.coordinator.rebase(prKey: world.key(1))
        } throws: { ($0 as? GitFailure)?.message.contains("nothing to rebase") == true }
        #expect(await world.github.rebaseRequests.isEmpty)
    }

    @Test func aBranchGitHubHasNotMovedYetIsReadAgain() async throws {
        let (world, head) = try await world(mainChanges: ["other.txt": "newer\n"])
        let remote = world.remote
        await world.github.set(rebaser: { _, expected in
            _ = try await remote.gitHubRebase(1, onto: "main", expectedHead: expected)
            return expected
        })
        let result = try await world.coordinator.rebase(prKey: world.key(1))
        #expect(result == .rebased(from: head, to: try await remote.run("rev-parse", "pr-1"), changed: nil))
    }
}

@Suite(.serialized) struct StackGitHubRebaseTests {
    @Test func thePullRequestStackedOnARebasedOneIsRebasedByGitHubOntoItsNewHead() async throws {
        let (world, one, two) = try await stackWorld()
        try await world.remote.write(["other.txt": "newer\n"])
        try await world.remote.commit("more on main")
        guard case .rebased(let from, let to?, nil) = try await world.coordinator.rebase(prKey: world.key(1)) else {
            Issue.record("#1 wasn't rebased.")
            return
        }
        #expect(from == one)
        let steps = await world.coordinator.rebaseAbove(prKey: world.key(1), from: from, to: to)
        #expect(steps == [StackRebaseStep(key: world.key(2), number: 2, outcome: .rebased(changed: nil))])
        #expect(try await world.remote.run("rev-parse", "pr-2^") == to)
        #expect(try await world.remote.run("rev-parse", "pr-2") != two)
        #expect(await world.github.rebaseRequests.map(\.number) == [1, 2])

        // Already built on it: GitHub isn't asked again.
        let again = await world.coordinator.rebaseAbove(prKey: world.key(1), from: from, to: to)
        #expect(again.map(\.outcome) == [.upToDate])
        #expect(await world.github.rebaseRequests.count == 2)
    }

    @Test func aRebaseThatCarriedTheReplacedCommitsAlongIsReported() async throws {
        let (world, _, _) = try await stackWorld(keepingReplaced: true)
        try await world.remote.write(["other.txt": "newer\n"])
        try await world.remote.commit("more on main")
        guard case .rebased(let from, let to?, _) = try await world.coordinator.rebase(prKey: world.key(1)) else {
            Issue.record("#1 wasn't rebased.")
            return
        }
        let steps = await world.coordinator.rebaseAbove(prKey: world.key(1), from: from, to: to)
        #expect(steps.map(\.outcome) == [.rebased(changed: "it has 2 commits of its own where it had 1 commit")])
        #expect(StackRebaseStep.summary(steps).contains("Check #2: it has 2 commits of its own where it had 1 commit."))
    }

    @Test func oneGitHubCannotRebaseIsForASessionThatMovesOnlyItsOwnCommits() async throws {
        let (world, one, two) = try await stackWorld()
        // #1 rewritten as a session would after a conflict: its change now sits on main's, and #2's own change
        // conflicts with it.
        try await world.remote.write(["a.txt": "main\n"])
        try await world.remote.commit("main")
        try await world.remote.run("checkout", "--quiet", "-B", "pr-1", "main")
        try await world.remote.write(["a.txt": "main and one\n", "c.txt": "one's c\n"])
        let newOne = try await world.remote.commit("PR 1")
        try await world.remote.publish(1)
        try await world.remote.run("checkout", "--quiet", "main")

        let steps = await world.coordinator.rebaseAbove(prKey: world.key(1), from: one, to: newOne)
        #expect(steps.count == 1)
        guard case .needsSession(let why) = steps.first?.outcome else {
            Issue.record("#2 wasn't handed to a session.")
            return
        }
        #expect(why.hasPrefix("GitHub refused to rebase it"))
        #expect(steps.first?.onto == RebaseOnto(new: newOne, old: one))
        #expect(StackRebaseStep.forSessions(steps).map(\.number) == [2])
        #expect(try await world.remote.run("rev-parse", "pr-2") == two)
    }

    @Test func afterASessionMovesABranchThePullRequestsStackedOnItFollow() async throws {
        let (world, one, _) = try await stackWorld()
        try await world.remote.write(["other.txt": "newer\n"])
        try await world.remote.commit("more on main")
        // A session's rebase of #1, pushed.
        try await world.remote.run("checkout", "--quiet", "pr-1")
        try await world.remote.run("rebase", "--quiet", "main")
        try await world.remote.publish(1)
        let newOne = try await world.remote.run("rev-parse", "HEAD")
        try await world.remote.run("checkout", "--quiet", "main")

        let session = SessionInfo(runID: "rebase-x", prKey: world.key(1), mode: .interactive, kind: .rebase, startHeads: [world.key(1): one])
        let (moved, steps) = await world.coordinator.rebaseAfterSession(session)
        #expect(moved == [world.key(1)])
        #expect(steps.map(\.outcome) == [.rebased(changed: nil)])
        #expect(try await world.remote.run("rev-parse", "pr-2^") == newOne)

        // Nothing moved: nothing to follow.
        let still = SessionInfo(runID: "rebase-y", prKey: world.key(1), mode: .interactive, kind: .rebase, startHeads: [world.key(1): newOne])
        #expect(await world.coordinator.rebaseAfterSession(still).steps.isEmpty)
    }

    @Test func aRebaseSessionForAStackedPullRequestUsesOnto() {
        let onto = BranchSessionPrompt.StackedOnto(onto: RebaseOnto(new: "n3w", old: "o1d"), below: 12)
        let parameters = BranchSessionPrompt.Parameters(
            repository: "org/repo", number: 13, author: "a", isMine: true, viewer: "me", worktree: "/w", branch: "b",
            tip: "t1p", headSha: "h3ad", mergeBase: "m3rge", containsHead: true, reused: false,
            push: PushTarget(url: "https://github.com/org/repo.git", branch: "b"), pushProblem: nil,
            baseRef: "pr-12", baseSha: "b4se", status: nil, onto: onto
        )
        let prompt = BranchSessionPrompt.render(parameters, kind: .rebase)
        #expect(prompt.contains("Run `git rebase --onto n3w o1d`"))
        #expect(prompt.contains("stacked on #12, whose branch was rewritten"))
        #expect(prompt.contains("`git merge-base --is-ancestor o1d HEAD`"))
        #expect(prompt.contains("`git log --oneline n3w..HEAD`"))
        #expect(!prompt.contains("Run `git rebase b4se`"))
    }
}

@Suite struct StackRebaseStepTests {
    private let stack: PRStack = {
        // 1 ← 2 ← 3 ← 4, and 5 on 2.
        let prs = [
            stackedPR(1, head: "a"), stackedPR(2, head: "b", base: "a"), stackedPR(3, head: "c", base: "b"),
            stackedPR(4, head: "d", base: "c"), stackedPR(5, head: "e", base: "b"),
        ]
        return PRStacks.find(in: prs)[0]
    }()

    private func member(_ number: Int) -> PRStack.Member { stack.members.first { $0.number == number }! }

    @Test func aRebaseGitHubMadeLeadsOnAndAnythingElseHoldsTheStackBack() {
        let onto = RebaseOnto(new: "n", old: "o")
        let rebased = StackRebaseStep.after(member(2), result: .success(.rebased(from: "f", to: "t", changed: nil)), onto: onto)
        #expect(rebased.0 == StackRebaseStep(key: member(2).key, number: 2, outcome: .rebased(changed: nil)))
        #expect(rebased.1 == RebaseOnto(new: "t", old: "f"))
        // The ones above were built on the head a session started from, not the one it pushed.
        let built = StackRebaseStep.after(member(2), result: .success(.rebased(from: "f", to: "t", changed: nil)), onto: onto, builtOn: "s")
        #expect(built.1 == RebaseOnto(new: "t", old: "s"))
        #expect(StackRebaseStep.after(member(2), result: .success(.upToDate), onto: onto).1 == nil)
        let pending = StackRebaseStep.after(member(2), result: .success(.rebased(from: "f", to: nil, changed: nil)), onto: onto)
        #expect(pending.0.outcome == .pending)
        #expect(pending.0.holdsBackTheStack)
        let session = StackRebaseStep.after(member(3), result: .success(.needsSession("x")), onto: onto)
        #expect(session.0 == StackRebaseStep(key: member(3).key, number: 3, outcome: .needsSession("x"), onto: onto))
        #expect(session.1 == nil)
        let busy = StackRebaseStep.after(member(3), result: .failure(RunError("busy", activeRunID: "r")), onto: onto)
        #expect(busy.0.outcome == .stopped("it has a session open"))
    }

    @Test func whatIsStackedOnOneHeldBackIsLeftAloneAndSaidSo() {
        #expect(StackRebaseStep.leftAlone(above: member(2), in: stack).map(\.number) == [3, 5, 4])
        let steps = [
            StackRebaseStep(key: "2", number: 2, outcome: .rebased(changed: nil)),
            StackRebaseStep(key: "5", number: 5, outcome: .upToDate),
            StackRebaseStep(key: "3", number: 3, outcome: .needsSession("GitHub refused to rebase it (conflict)"), onto: RebaseOnto(new: "n", old: "o")),
            StackRebaseStep(key: "4", number: 4, outcome: .leftAlone(because: 3)),
        ]
        #expect(StackRebaseStep.summary(steps) == "GitHub rebased #2 onto it too. #5 already built on it. "
            + "#3 is for a session: GitHub refused to rebase it (conflict). #4, stacked on it, was left as it was until it is pushed.")
        #expect(StackRebaseStep.forSessions(steps).map(\.number) == [3])
    }
}
