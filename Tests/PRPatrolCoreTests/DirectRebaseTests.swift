import Foundation
import Testing
@testable import PRPatrolCore

@Suite struct GitIdentityTests {
    @Test func theNameEmailAndSigningAreReadFromGitsOwnListing() {
        let me = GitIdentity.parse("user.name\nAlex Example\0user.email\nalex@example.invalid\0")
        #expect(me == GitIdentity(committer: GitCommitter(name: "Alex Example", email: "alex@example.invalid")))
        // A later file's setting replaces an earlier one.
        #expect(GitIdentity.parse("user.name\nOld\0user.email\ne@x.invalid\0user.name\nNew\0").committer?.name == "New")
        #expect(GitIdentity.parse("user.name\nOnly A Name\0").committer == nil)
        #expect(GitIdentity.parse("").committer == nil)
        #expect(GitIdentity.parse("commit.gpgsign\ntrue\0").signsCommits)
        // git lists a setting given with no value by its name alone, and reads it as true.
        #expect(GitIdentity.parse("commit.gpgsign\0").signsCommits)
        #expect(!GitIdentity.parse("commit.gpgsign\nfalse\0").signsCommits)
        // One given an empty value is listed with the newline, and isn't true.
        #expect(!GitIdentity.parse("commit.gpgsign\n\0").signsCommits)
        #expect(GitIdentity.parse("user.name\n\0user.email\ne@x.invalid\0").committer == nil)
    }
}

@Suite struct DirectRebaseTests {
    private let me = GitIdentity(committer: GitCommitter(name: "Me Myself", email: "me@example.invalid"))

    /// A pull request on `pr-1` changing `a.txt`, and a base branch that has moved on since.
    private func remote(mainChanges: [String: String]) async throws -> (FakeRemote, head: String, base: String) {
        let remote = try await FakeRemote()
        try await remote.write(["a.txt": "one\n", "b.txt": "b\n"])
        try await remote.commit("base")
        let head = try await remote.openPR(1, files: ["a.txt": "two\n"])
        try await remote.write(mainChanges)
        let base = try await remote.commit("more on main")
        return (remote, head, base)
    }

    private func rebase(_ remote: FakeRemote, identity: GitIdentity? = nil) async throws -> DirectRebase {
        let who = identity ?? me
        return try await remote.worktrees.rebaseAndPush(
            PRRef(repo: remote.repo, number: 1), host: remote.host, baseRef: "main", branch: "pr-1", pushURL: remote.source.path,
            identity: { who }
        )
    }

    private func leftovers(_ remote: FakeRemote) -> [String] {
        let folder = remote.paths.fixWorktree(for: PRRef(repo: remote.repo, number: 1)).deletingLastPathComponent()
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    @Test func aBranchBehindItsBaseIsRebasedOntoItAndPushedAsMe() async throws {
        let (remote, head, base) = try await remote(mainChanges: ["b.txt": "newer\n"])
        guard case .pushed(let from, let to, let commits) = try await rebase(remote) else {
            Issue.record("The rebase wasn't pushed.")
            return
        }
        #expect(from == head)
        #expect(commits == 1)
        #expect(try await remote.run("rev-parse", "pr-1") == to)
        #expect(try await remote.run("rev-parse", "pr-1^") == base)
        #expect(try await remote.run("show", "pr-1:a.txt") == "two")
        #expect(try await remote.run("show", "pr-1:b.txt") == "newer")
        // The author is kept, and the commit is mine to have made.
        #expect(try await remote.run("log", "-1", "--format=%cn <%ce>", "pr-1") == "Me Myself <me@example.invalid>")
        #expect(try await remote.run("log", "-1", "--format=%s", "pr-1") == "PR 1")
        #expect(leftovers(remote).isEmpty)
    }

    @Test func aRebaseThatWouldConflictChangesNothingAndAsksForASession() async throws {
        let (remote, head, _) = try await remote(mainChanges: ["a.txt": "three\n"])
        guard case .needsSession(let why) = try await rebase(remote) else {
            Issue.record("A conflicting rebase went through.")
            return
        }
        #expect(why.contains("would conflict"))
        #expect(why.contains("a.txt"))
        #expect(try await remote.run("rev-parse", "pr-1") == head)
        #expect(leftovers(remote).isEmpty)
    }

    @Test func commitsISignAndAMissingIdentityAreLeftToASession() async throws {
        let (remote, head, _) = try await remote(mainChanges: ["b.txt": "newer\n"])
        #expect(try await rebase(remote, identity: GitIdentity(committer: me.committer, signsCommits: true))
            == .needsSession("you sign your commits, which takes your own git and keys"))
        #expect(try await rebase(remote, identity: GitIdentity(committer: nil))
            == .needsSession("git has no name and email for you in its global configuration"))
        #expect(try await remote.run("rev-parse", "pr-1") == head)
    }

    @Test func workInTheBranchWorktreeThatIsNotOnGitHubIsLeftToASession() async throws {
        let (remote, head, _) = try await remote(mainChanges: ["b.txt": "newer\n"])
        let pr = PRRef(repo: remote.repo, number: 1)
        let inputs = WorktreeManager.FixInputs(
            context: remote.context(1), feedback: FeedbackContext(threads: [], reviews: [], conversation: []), viewer: "me"
        )
        let fix = try await remote.worktrees.prepareFix(pr, host: remote.host, branch: "pr-1", inputs: inputs)
        try remote.temporary.write("work in progress\n", to: "home/worktrees/org/repo/fix-1/a.txt")
        guard case .needsSession(let why) = try await rebase(remote) else {
            Issue.record("Unpushed work was rebased over.")
            return
        }
        #expect(why.contains("branch worktree"))
        #expect(try await remote.run("rev-parse", "pr-1") == head)
        #expect(FileManager.default.fileExists(atPath: fix.url.appending(path: "a.txt").path))

        // One that holds nothing doesn't stand in the way, and goes: it would otherwise seem to hold the old commits.
        _ = try await remote.git.run(["checkout", "--quiet", "--", "a.txt"], in: fix.url)
        guard case .pushed = try await rebase(remote) else {
            Issue.record("A settled branch worktree blocked the rebase.")
            return
        }
        #expect(!remote.worktrees.hasFixWorktree(pr))
    }

    @Test func aBranchThatMovedOnGitHubSinceIsNotOverwritten() async throws {
        let (remote, _, _) = try await remote(mainChanges: ["b.txt": "newer\n"])
        // The branch has a commit the pull request's head, as fetched, doesn't know.
        try await remote.run("checkout", "--quiet", "pr-1")
        try await remote.write(["c.txt": "pushed meanwhile\n"])
        let moved = try await remote.commit("pushed meanwhile")
        try await remote.run("checkout", "--quiet", "main")
        await #expect(throws: GitFailure.self) { try await rebase(remote) }
        #expect(try await remote.run("rev-parse", "pr-1") == moved)
    }

    @Test func aBranchWithEverythingOnItsBaseIsNotRebased() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a.txt": "one\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["a.txt": "two\n"])
        await #expect {
            try await rebase(remote)
        } throws: { ($0 as? GitFailure)?.message.contains("nothing to rebase") == true }
    }
}
