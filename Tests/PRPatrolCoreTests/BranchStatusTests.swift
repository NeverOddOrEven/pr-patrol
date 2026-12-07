import Foundation
import Testing
@testable import PRPatrolCore

@Suite struct BranchStatusTests {
    private func status(_ remote: FakeRemote, head: String) async throws -> BranchStatus {
        try await remote.mirrors.branchStatus(
            for: PRRef(repo: remote.repo, number: 1), host: remote.host, baseRef: "main",
            baseSha: try await remote.run("rev-parse", "main"), headSha: head
        )
    }

    private func remoteWithPR() async throws -> (FakeRemote, String) {
        let remote = try await FakeRemote()
        try await remote.write(["a.txt": "one\n", "b.txt": "b\n"])
        try await remote.commit("base")
        return (remote, try await remote.openPR(1, files: ["a.txt": "two\n"]))
    }

    @Test func aBranchWithEverythingOnItsBaseNeedsNoRebase() async throws {
        let (remote, head) = try await remoteWithPR()
        let status = try await status(remote, head: head)
        #expect(!status.needsRebase)
        #expect(status.summary(base: "main") == "Up to date with main")
    }

    @Test func aBaseThatMovedOnElsewhereNeedsARebaseWithoutConflicts() async throws {
        let (remote, head) = try await remoteWithPR()
        try await remote.write(["b.txt": "B\n"])
        try await remote.commit("main moves")
        try await remote.write(["c.txt": "c\n"])
        try await remote.commit("and again")
        let status = try await status(remote, head: head)
        #expect(status.behind == 2)
        #expect(status.conflictCount == 0)
        #expect(!status.hasConflicts)
        #expect(status.summary(base: "main") == "2 commits behind main, without conflicts")
    }

    @Test func aBaseThatChangedTheSameLinesConflicts() async throws {
        let (remote, head) = try await remoteWithPR()
        try await remote.write(["a.txt": "uno\n"])
        try await remote.commit("main changes a")
        let status = try await status(remote, head: head)
        #expect(status.behind == 1)
        #expect(status.hasConflicts)
        #expect(status.conflicts == ["a.txt"])
        #expect(status.summary(base: "main") == "1 commit behind main, with conflicts in a.txt")
    }

    @Test func theMirrorFetchesOnlyWhatItLacks() async throws {
        let (remote, head) = try await remoteWithPR()
        let first = try await status(remote, head: head)
        let base = try await remote.run("rev-parse", "main")
        try FileManager.default.removeItem(at: remote.source)
        // Both commits are in the mirror now, so nothing needs the remote.
        let again = try await remote.mirrors.branchStatus(
            for: PRRef(repo: remote.repo, number: 1), host: remote.host, baseRef: "main", baseSha: base, headSha: head
        )
        #expect(again == first)
        await #expect(throws: (any Error).self) {
            try await remote.mirrors.branchStatus(
                for: PRRef(repo: remote.repo, number: 1), host: remote.host, baseRef: "main",
                baseSha: String(repeating: "e", count: 40), headSha: head
            )
        }
    }

    @Test func aLongListOfConflictsSaysHowManyMore() {
        let status = BranchStatus(headSha: "h", baseSha: "b", behind: 3, conflicts: ["a", "b"], conflictCount: 5)
        #expect(status.summary(base: "main") == "3 commits behind main, with conflicts in a, b and 3 more")
        #expect(BranchStatus.conflictedFiles(Data("tree\0a.txt\0dir/b c.txt\0".utf8)) == ["a.txt", "dir/b c.txt"])
    }

    @Test func itIsShownOnlyForTheHeadAndBaseItWasWorkedOutFor() throws {
        var pr = PRRecord(
            ref: PRRef(repo: RepoRef(host: "github.com", owner: "o", name: "r"), number: 1),
            summary: PullRequestSummary(number: 1, title: "t", author: "a", headOid: "h", baseRefName: "main", baseOid: "b"),
            eligibility: Eligibility(isMine: false, exclusion: nil)
        )
        let status = BranchStatus(headSha: "h", baseSha: "b", behind: 1)
        #expect(status.describes(pr))
        pr.headSha = "rebased"
        #expect(!status.describes(pr))
    }
}

@Suite struct SparseFixWorktreeTests {
    private func identity(_ arguments: String...) -> [String] {
        ["-c", "user.name=Me", "-c", "user.email=me@example.invalid", "-c", "commit.gpgsign=false"] + arguments
    }

    @Test func aRebaseOntoABaseThatChangedTheAgentFilesWorksAndKeepsThePullRequestsConfigurationOut() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a.txt": "one\n", "CLAUDE.md": "base rules\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["a.txt": "two\n", ".claude/settings.json": "{\"hooks\": 1}\n"])
        try await remote.write(["CLAUDE.md": "newer rules\n", "b.txt": "b\n"])
        let base = try await remote.commit("main moves on")

        let fix = try await remote.worktrees.prepareFix(
            PRRef(repo: remote.repo, number: 1), host: remote.host, branch: "feature",
            inputs: .init(context: remote.context(1), feedback: FeedbackContext(threads: [], reviews: [], conversation: []))
        )
        #expect(fix.status?.behind == 1)
        #expect(fix.status?.hasConflicts == false)
        #expect(FileManager.default.contents(atPath: fix.url.appending(path: "CLAUDE.md").path) == Data("newer rules\n".utf8))

        // With git's own skip-worktree alone, this refuses: CLAUDE.md here differs from the commit, and the rebase moves it.
        _ = try await remote.git.run(identity("rebase", "--quiet", base), in: fix.url)
        let files = { (path: String) in FileManager.default.fileExists(atPath: fix.url.appending(path: path).path) }
        #expect(!files(".claude/settings.json"))
        #expect(files("b.txt"))
        #expect(try await remote.git.text(["status", "--porcelain"], in: fix.url) == "")
        #expect(try await remote.git.text(["show", "HEAD:.claude/settings.json"], in: fix.url) == "{\"hooks\": 1}")
        #expect(try await remote.git.text(["show", "HEAD:CLAUDE.md"], in: fix.url) == "newer rules")
        #expect(try await remote.git.text(["rev-parse", "HEAD~1"], in: fix.url) == base)
    }

    @Test func everyConfigurationPathIsSpelledOutSafely() throws {
        let patterns = try AgentConfigSanitizer.sparsePatterns(exact: ["a*b/CLAUDE.md", "x/.curſor/rules/r.md", "trail  "])
        let lines = patterns.split(separator: "\n").map(String.init)
        #expect(lines.first == "/*")
        #expect(lines.contains("!.claude/"))
        #expect(lines.contains("!**/.github/instructions/"))
        #expect(lines.contains("!/.prpatrol/"))
        #expect(lines.contains("!/a\\*b/CLAUDE.md"))
        #expect(lines.contains("!/x/.curſor/rules/r.md"))
        #expect(lines.contains("!/trail\\ \\ "))
        #expect(throws: GitFailure.self) { try AgentConfigSanitizer.sparsePatterns(exact: ["CLAUDE.md\n/*"]) }
    }
}
