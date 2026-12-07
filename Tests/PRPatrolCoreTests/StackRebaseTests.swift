import Foundation
import Testing
@testable import PRPatrolCore

@Suite struct StackRebaseGitTests {
    private let me = GitIdentity(committer: GitCommitter(name: "Me Myself", email: "me@example.invalid"))

    @Test func aPullRequestStackedOnARebasedOneGoesOntoItsNewHeadWithoutTheReplacedCommits() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a.txt": "one\n", "b.txt": "b\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["a.txt": "two\n"])
        try await remote.run("checkout", "--quiet", "-B", "pr-2", "pr-1")
        try await remote.write(["c.txt": "c\n"])
        try await remote.commit("PR 2")
        try await remote.publish(2)
        try await remote.run("checkout", "--quiet", "main")
        try await remote.write(["b.txt": "newer\n"])
        try await remote.commit("more on main")
        let who = me
        func rebase(_ number: Int, base: String, onto: RebaseOnto? = nil) async throws -> DirectRebase {
            try await remote.worktrees.rebaseAndPush(
                PRRef(repo: remote.repo, number: number), host: remote.host, baseRef: base, branch: "pr-\(number)",
                pushURL: remote.source.path, identity: { who }, onto: onto
            )
        }

        guard case .pushed(let from, let to, _) = try await rebase(1, base: "main") else {
            Issue.record("#1 wasn't rebased.")
            return
        }
        guard case .pushed(_, let top, let commits) = try await rebase(2, base: "pr-1", onto: RebaseOnto(new: to, old: from)) else {
            Issue.record("#2 wasn't rebased.")
            return
        }
        // Only its own commit, now on #1's new head.
        #expect(commits == 1)
        #expect(try await remote.run("rev-parse", "pr-2") == top)
        #expect(try await remote.run("rev-parse", "pr-2^") == to)
        #expect(try await remote.run("show", "pr-2:b.txt") == "newer")
        #expect(try await remote.run("show", "pr-2:c.txt") == "c")
        #expect(try await remote.run("log", "--format=%s", "main..pr-2").split(separator: "\n") == ["PR 2", "PR 1"])

        // GitHub moves the pull request's head with its branch.
        try await remote.run("update-ref", "refs/pull/2/head", "pr-2")
        #expect(try await rebase(2, base: "pr-1", onto: RebaseOnto(new: to, old: from)) == .upToDate)
    }

    @Test func aConflictUpTheStackChangesNothing() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a.txt": "one\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["a.txt": "two\n"])
        try await remote.run("checkout", "--quiet", "-B", "pr-2", "pr-1")
        try await remote.write(["a.txt": "three\n"])
        let head = try await remote.commit("PR 2")
        try await remote.publish(2)
        try await remote.run("checkout", "--quiet", "main")
        try await remote.write(["a.txt": "main\n"])
        try await remote.commit("conflicting main")
        // #1 settled by hand, as a session would: its change now sits on main's.
        try await remote.run("checkout", "--quiet", "-B", "pr-1", "main")
        try await remote.write(["a.txt": "main two\n"])
        let newOne = try await remote.commit("PR 1")
        try await remote.publish(1)
        try await remote.run("checkout", "--quiet", "main")
        let oldOne = try await remote.run("rev-parse", "pr-2^")

        let who = me
        let result = try await remote.worktrees.rebaseAndPush(
            PRRef(repo: remote.repo, number: 2), host: remote.host, baseRef: "pr-1", branch: "pr-2",
            pushURL: remote.source.path, identity: { who }, onto: RebaseOnto(new: newOne, old: oldOne)
        )
        #expect(result == .needsSession("the rebase stopped partway, most likely on a conflict"))
        #expect(try await remote.run("rev-parse", "pr-2") == head)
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

    @Test func aPushedRebaseLeadsOnAndAnythingElseStops() {
        let onto = RebaseOnto(new: "n", old: "o")
        let pushed = StackRebaseStep.after(member(2), result: .success(.pushed(from: "f", to: "t", commits: 2)), onto: onto)
        #expect(pushed.0 == StackRebaseStep(number: 2, outcome: .pushed(commits: 2)))
        #expect(pushed.1 == RebaseOnto(new: "t", old: "f"))
        #expect(StackRebaseStep.after(member(2), result: .success(.upToDate), onto: onto).1 == nil)
        let stopped = StackRebaseStep.after(member(3), result: .success(.needsSession("x")), onto: onto)
        #expect(stopped.0.outcome == .stopped("x"))
        #expect(stopped.1 == nil)
        let busy = StackRebaseStep.after(member(3), result: .failure(RunError("busy", activeRunID: "r")), onto: onto)
        #expect(busy.0.outcome == .stopped("it has a session open"))
    }

    @Test func whatIsStackedOnAStoppedOneIsLeftAloneAndSaidSo() {
        #expect(StackRebaseStep.leftAlone(above: member(2), in: stack).map(\.number) == [3, 5, 4])
        let steps = [
            StackRebaseStep(number: 2, outcome: .pushed(commits: 1)),
            StackRebaseStep(number: 5, outcome: .upToDate),
            StackRebaseStep(number: 3, outcome: .stopped("the rebase stopped partway, most likely on a conflict")),
            StackRebaseStep(number: 4, outcome: .leftAlone(because: 3)),
        ]
        #expect(StackRebaseStep.summary(steps) == "#2 rebased onto it and pushed too. #5 already built on it. "
            + "#3 wasn't rebased: the rebase stopped partway, most likely on a conflict. #4, stacked on it, was left as it was.")
    }
}
