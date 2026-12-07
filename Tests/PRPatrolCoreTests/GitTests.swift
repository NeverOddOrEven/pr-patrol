import Foundation
import Testing
@testable import PRPatrolCore

private struct NoTokens: TokenProviding {
    func token(for host: GitHubHost) -> String { "unused" }
    func invalidate(host: String) {}
}

/// A local repository standing in for GitHub, with PRs published as `refs/pull/<n>/head`.
struct FakeRemote {
    let temporary: TemporaryDirectory
    let source: URL
    let paths: AppPaths
    let git = GitRunner()
    let mirrors: MirrorManager
    let worktrees: WorktreeManager
    let repo = RepoRef(host: "github.com", owner: "org", name: "repo")
    let host = GitHubHost(host: "github.com")

    init() async throws {
        temporary = try TemporaryDirectory()
        source = temporary.path("remote")
        paths = AppPaths(root: temporary.path("home"))
        try paths.createDirectories()
        let url = source.path
        mirrors = MirrorManager(paths: paths, git: git, tokens: NoTokens(), cloneURL: { _ in url })
        worktrees = WorktreeManager(paths: paths, git: git, mirrors: mirrors)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try await run("init", "--quiet", "--initial-branch=main")
    }

    @discardableResult
    func run(_ arguments: String...) async throws -> String {
        try await git.text(
            ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false"] + arguments,
            in: source
        )
    }

    func write(_ files: [String: String]) async throws {
        for (path, text) in files {
            try temporary.write(text, to: "remote/\(path)")
        }
    }

    func link(_ path: String, to target: String) throws {
        let url = source.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
    }

    @discardableResult
    func commit(_ message: String) async throws -> String {
        try await run("add", "--all", "--force")
        try await run("commit", "--quiet", "--allow-empty", "-m", message)
        return try await run("rev-parse", "HEAD")
    }

    /// Commits `files` on a new branch off main and publishes it as a PR.
    @discardableResult
    func openPR(_ number: Int, files: [String: String]) async throws -> String {
        try await run("checkout", "--quiet", "-B", "pr-\(number)", "main")
        try await write(files)
        let head = try await commit("PR \(number)")
        try await publish(number)
        try await run("checkout", "--quiet", "main")
        return head
    }

    func publish(_ number: Int) async throws {
        try await run("update-ref", "refs/pull/\(number)/head", "HEAD")
    }

    func context(_ number: Int) -> PRContext {
        PRContext(
            repository: repo.fullName, number: number, title: "t", author: "a", url: "u", isDraft: false,
            labels: [], description: "d", baseRef: "main", baseSha: "", mergeBase: "", headSha: ""
        )
    }

    func prepare(_ number: Int) async throws -> PreparedWorktree {
        try await worktrees.prepare(PRRef(repo: repo, number: number), host: host, context: context(number), threads: [])
    }

    func prepare(_ number: Int, dismissed: [DismissedContext]) async throws -> PreparedWorktree {
        try await worktrees.prepare(
            PRRef(repo: repo, number: number), host: host, context: context(number), threads: [], dismissed: dismissed
        )
    }

    func fingerprint(_ number: Int, head: String) async throws -> String {
        try await mirrors.fingerprint(for: PRRef(repo: repo, number: number), host: host, baseRef: "main", headSha: head)
    }
}

/// Runs what it is given, keeping note of the arguments.
private final class RecordingRunner: ProcessRunning, @unchecked Sendable {
    // Guards `seen`.
    private let lock = NSLock()
    private var seen: [[String]] = []

    func run(_ spec: ProcessSpec, timeout: Duration?) async throws -> ProcessResult {
        lock.withLock { seen.append(spec.arguments) }
        return try await SystemProcessRunner().run(spec, timeout: timeout)
    }

    var commands: [[String]] { lock.withLock { seen } }
}

private let base = "a\nb\nc\nif x:\n    one()\n    two()\ne\nf\ng\n"
private let changed = base.replacingOccurrences(of: "one()", with: "uno()")

@Suite struct FingerprintTests {
    private func rebased(_ remote: FakeRemote, onto files: [String: String]) async throws -> String {
        try await remote.write(files)
        try await remote.commit("upstream")
        try await remote.run("checkout", "--quiet", "pr-1")
        try await remote.run("rebase", "--quiet", "main")
        try await remote.publish(1)
        let head = try await remote.run("rev-parse", "HEAD")
        try await remote.run("checkout", "--quiet", "main")
        return head
    }

    private func amended(_ remote: FakeRemote, _ change: () async throws -> Void) async throws -> String {
        try await remote.run("checkout", "--quiet", "pr-1")
        try await change()
        let head = try await remote.commit("more")
        try await remote.publish(1)
        try await remote.run("checkout", "--quiet", "main")
        return head
    }

    private func start() async throws -> (FakeRemote, String) {
        let remote = try await FakeRemote()
        try await remote.write(["f.py": base, "other.txt": "x\n"])
        try await remote.commit("base")
        let head = try await remote.openPR(1, files: ["f.py": changed])
        return (remote, try await remote.fingerprint(1, head: head))
    }

    @Test func aCleanRebaseKeepsTheFingerprintEvenWithNearbyUpstreamEdits() async throws {
        let (remote, original) = try await start()
        let nearby = "top\n" + base.replacingOccurrences(of: "b\n", with: "B\n").replacingOccurrences(of: "g\n", with: "G\n")
        let head = try await rebased(remote, onto: ["f.py": nearby, "other.txt": "y\n"])
        #expect(try await remote.fingerprint(1, head: head) == original)
    }

    @Test func aWhitespaceOnlyEditChangesIt() async throws {
        let (remote, original) = try await start()
        let head = try await amended(remote) {
            try await remote.write(["f.py": changed.replacingOccurrences(of: "    two()", with: "two()")])
        }
        #expect(try await remote.fingerprint(1, head: head) != original)
    }

    @Test func pureRenamesAndModeChangesCount() async throws {
        let (remote, original) = try await start()
        let renamed = try await amended(remote) { try await remote.run("mv", "other.txt", "renamed.txt") }
        let afterRename = try await remote.fingerprint(1, head: renamed)
        #expect(afterRename != original)
        // Changed on disk: the commit helper re-adds from the working tree.
        let executable = try await amended(remote) {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: remote.source.appending(path: "renamed.txt").path)
        }
        #expect(try await remote.fingerprint(1, head: executable) != afterRename)
    }

    @Test func binaryContentCounts() async throws {
        let (remote, _) = try await start()
        let first = try await amended(remote) { try await remote.write(["blob.bin": "\u{0}one"]) }
        let before = try await remote.fingerprint(1, head: first)
        let second = try await amended(remote) { try await remote.write(["blob.bin": "\u{0}two"]) }
        #expect(try await remote.fingerprint(1, head: second) != before)
    }
}

@Suite struct WorktreeTests {
    private func read(_ worktree: URL, _ path: String) -> String? {
        try? String(contentsOf: worktree.appending(path: path), encoding: .utf8)
    }

    @Test func writesContextAndCanBeRecreated() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["src/a.txt": "one\n"])
        try await remote.commit("base")
        let head = try await remote.openPR(3, files: ["src/a.txt": "two\n"])

        let first = try await remote.prepare(3)
        #expect(first.fetched.headSha == head)
        #expect(read(first.url, "src/a.txt") == "two\n")
        #expect(read(first.url, ".prpatrol/context/diff.patch")?.contains("+two") == true)
        #expect(read(first.url, ".prpatrol/context/files.txt") == "M\tsrc/a.txt\n")
        #expect(read(first.url, ".prpatrol/context/pr.json")?.contains(head) == true)
        #expect(try await remote.git.text(["status", "--porcelain"], in: first.url) == "")

        try remote.temporary.write("junk", to: "home/worktrees/org/repo/pr-3/leftover")
        try remote.temporary.write("stale", to: "home/worktrees/org/repo/pr-3/.prpatrol/findings.json")
        let second = try await remote.prepare(3)
        #expect(read(second.url, "leftover") == nil)
        #expect(read(second.url, ".prpatrol/findings.json") == nil)
    }

    @Test func agentConfigurationComesFromTheBaseBranch() async throws {
        let remote = try await FakeRemote()
        try await remote.write([
            "CLAUDE.md": "base rules\n", ".cursor/rules/style.mdc": "base style\n",
            ".claude/settings.json": "{\"hooks\": 1}\n", "app/AGENTS.md": "base nested\n",
        ])
        try await remote.commit("base")
        try await remote.openPR(1, files: [
            "CLAUDE.md": "hostile\n", ".cursor/rules/style.mdc": "hostile\n", ".cursor/mcp.json": "{}\n",
            ".cursor/hooks.json": "{}\n", ".Mcp.json": "{}\n", "app/AGENTS.md": "hostile\n",
            "sub/claude.md": "new and hostile\n", ".github/hooks/x.json": "{}\n", ".claude/skills/s/SKILL.md": "x\n",
            ".github/workflows/ci.yml": "kept\n",
        ])
        let worktree = try await remote.prepare(1).url

        #expect(read(worktree, "CLAUDE.md") == "base rules\n")
        #expect(read(worktree, ".cursor/rules/style.mdc") == "base style\n")
        #expect(read(worktree, "app/AGENTS.md") == "base nested\n")
        for removed in [".cursor/mcp.json", ".cursor/hooks.json", ".Mcp.json", ".claude/settings.json",
                        "sub/claude.md", ".github/hooks/x.json", ".claude/skills/s/SKILL.md"] {
            #expect(read(worktree, removed) == nil, "\(removed) should be gone")
        }
        #expect(read(worktree, ".github/workflows/ci.yml") == "kept\n")
        #expect(try await remote.git.text(["status", "--porcelain"], in: worktree) == "")
        // The PR's changes stay visible to the reviewer.
        #expect(read(worktree, ".prpatrol/context/diff.patch")?.contains("+hostile") == true)
        _ = try await remote.prepare(1)
    }

    @Test func grokRulesAndLanguageServerFilesComeFromTheBaseToo() async throws {
        let remote = try await FakeRemote()
        try await remote.write([".grok/rules/style.md": "base style\n", "AGENT.md": "base agent\n", "lsp.json": "{\"base\": 1}\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: [
            ".grok/rules/style.md": "hostile\n", ".grok/rules/new.md": "hostile\n", ".grok/config.toml": "x = 1\n",
            "AGENT.md": "hostile\n", "lsp.json": "{\"hostile\": 1}\n", "pkg/lsp.json": "{}\n",
        ])
        let worktree = try await remote.prepare(1).url
        #expect(read(worktree, ".grok/rules/style.md") == "base style\n")
        #expect(read(worktree, "AGENT.md") == "base agent\n")
        #expect(read(worktree, ".grok/rules/new.md") == nil)
        #expect(read(worktree, ".grok/config.toml") == nil)
        // A root language-server file is configuration, so even the base's copy isn't put back.
        #expect(read(worktree, "lsp.json") == nil)
        #expect(read(worktree, "pkg/lsp.json") == "{}\n")
        #expect(try await remote.git.text(["status", "--porcelain"], in: worktree) == "")
    }

    @Test func lookalikeFolderNamesTheFilesystemTreatsAsConfigAreRemoved() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a": "1\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: [".cur\u{17F}or/mcp.json": "{}\n", ".CLAUDE/Settings.json": "{}\n"])
        let worktree = try await remote.prepare(1).url
        #expect(read(worktree, ".cursor/mcp.json") == nil)
        #expect(read(worktree, ".claude/settings.json") == nil)
    }

    @Test func linksInThePRCannotRedirectWritesOutside() async throws {
        let remote = try await FakeRemote()
        try await remote.write([".github/copilot-instructions.md": "base\n", "CLAUDE.md": "base\n"])
        try await remote.commit("base")
        let outside = remote.temporary.path("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try remote.temporary.write("precious", to: "outside/file")

        try await remote.run("checkout", "--quiet", "-B", "pr-2", "main")
        try await remote.run("rm", "--quiet", "-r", ".github", "CLAUDE.md")
        try remote.link(".github", to: outside.path)
        try remote.link(".prpatrol", to: outside.path)
        try remote.link("CLAUDE.md", to: outside.appending(path: "file").path)
        try await remote.commit("links")
        try await remote.publish(2)
        try await remote.run("checkout", "--quiet", "main")

        let worktree = try await remote.prepare(2).url
        #expect(read(worktree, ".github/copilot-instructions.md") == "base\n")
        #expect(read(worktree, "CLAUDE.md") == "base\n")
        #expect(read(worktree, ".prpatrol/context/pr.json") != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == ["file"])
        #expect(read(outside, "file") == "precious")

        try await remote.worktrees.remove(PRRef(repo: remote.repo, number: 2))
        #expect(read(outside, "file") == "precious")
    }

    @Test func aLinkedInstructionFileInTheBaseIsCopiedAsAFile() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["docs/rules.md": "real rules\n"])
        try remote.link("AGENTS.md", to: "docs/rules.md")
        try remote.link(".cursorrules", to: "/etc/hosts")
        try await remote.commit("base")
        try await remote.openPR(1, files: ["docs/rules.md": "PR rewrote the rules\n"])
        let worktree = try await remote.prepare(1).url
        #expect(read(worktree, "AGENTS.md") == "real rules\n")
        #expect(read(worktree, ".cursorrules") == nil)
    }

    @Test func plantedMirrorConfigurationIsDiscarded() async throws {
        let remote = try await FakeRemote()
        try await remote.write([".gitattributes": "* filter=evil\n", "a": "1\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["a": "2\n"])
        _ = try await remote.prepare(1)
        let marker = remote.temporary.path("ran")
        let config = remote.paths.mirror(for: remote.repo).appending(path: "config")
        let handle = try FileHandle(forWritingTo: config)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("[filter \"evil\"]\n\tsmudge = touch \(marker.path); cat\n".utf8))
        try handle.close()
        _ = try await remote.prepare(1)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func cleanupAndJanitorRemoveWorktreesAndRefs() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a": "1\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["a": "2\n"])
        try await remote.openPR(2, files: ["a": "3\n"])
        _ = try await remote.prepare(1)
        _ = try await remote.prepare(2)
        #expect(try await remote.worktrees.sweep(repo: remote.repo, keeping: [2]) == [1])
        #expect(!remote.worktrees.hasWorktree(PRRef(repo: remote.repo, number: 1)))
        #expect(remote.worktrees.hasWorktree(PRRef(repo: remote.repo, number: 2)))
        #expect(try await remote.mirrors.referencedPRs(in: remote.repo) == [2])
    }

    @Test func refusesToDeleteOutsideTheWorktreesFolder() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a": "1\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["a": "2\n"])
        _ = try await remote.prepare(1)
        let worktree = remote.paths.worktree(for: PRRef(repo: remote.repo, number: 1))
        let victim = remote.temporary.path("victim")
        try remote.temporary.write("keep", to: "victim/file")
        try FileManager.default.removeItem(at: worktree)
        try FileManager.default.createSymbolicLink(at: worktree, withDestinationURL: victim)
        await #expect(throws: GitFailure.self) {
            try await remote.worktrees.remove(PRRef(repo: remote.repo, number: 1))
        }
        #expect(read(victim, "file") == "keep")
    }
}

@Suite struct JanitorTests {
    @Test func sweepsOnlyWhatASyncedRepositoryNoLongerHas() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a": "1\n"])
        try await remote.commit("base")
        for number in 1...3 {
            try await remote.openPR(number, files: ["a": "\(number + 1)\n"])
            _ = try await remote.prepare(number)
        }
        let store = try StateStore()
        var config = Config()
        config.repositories = [RepositoryConfig(name: remote.repo.fullName)]
        let busy = PRRef(repo: remote.repo, number: 3).key
        let janitor = Janitor(store: store, worktrees: remote.worktrees, inUse: { [busy] })

        #expect(await janitor.sweep(config: config).removed.isEmpty)

        var repo = RepoRecord(key: remote.repo.key, host: remote.repo.host, name: remote.repo.fullName)
        repo.lastPollAt = Date()
        try await store.save(repo)
        let open = PRRef(repo: remote.repo, number: 2)
        try await store.save(PRRecord(
            ref: open, summary: PullRequestSummary(number: 2, title: "t", author: "a"),
            eligibility: Eligibility(isMine: false, exclusion: nil)
        ))
        let report = await janitor.sweep(config: config)
        #expect(report.removed.map(\.number) == [1])
        #expect(report.errors.isEmpty)
        #expect(remote.worktrees.hasWorktree(open))
        #expect(remote.worktrees.hasWorktree(PRRef(repo: remote.repo, number: 3)))
    }

    @Test func cleaningUpNowRemovesEveryWorktreeNoSessionIsUsing() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a": "1\n"])
        try await remote.commit("base")
        for number in 1...2 {
            try await remote.openPR(number, files: ["a": "\(number + 1)\n"])
            _ = try await remote.prepare(number)
        }
        var config = Config()
        config.repositories = [RepositoryConfig(name: remote.repo.fullName)]
        let busy = PRRef(repo: remote.repo, number: 2)
        let janitor = Janitor(store: try StateStore(), worktrees: remote.worktrees, inUse: { [busy] in [busy.key] })

        let report = await janitor.removeIdleWorktrees(config: config)
        #expect(report.removed.map(\.number) == [1])
        #expect(!remote.worktrees.hasWorktree(PRRef(repo: remote.repo, number: 1)))
        #expect(remote.worktrees.hasWorktree(busy))

        // A repository taken out of the config is still cleaned up after.
        let store = try StateStore()
        try await store.save(RepoRecord(key: remote.repo.key, host: remote.repo.host, name: remote.repo.fullName))
        let later = Janitor(store: store, worktrees: remote.worktrees, inUse: { [] })
        #expect(await later.removeIdleWorktrees(config: Config()).removed.map(\.number) == [2])
    }

    @Test func cleaningUpNowKeepsTheRefsOfAnOpenPR() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a": "1\n"])
        try await remote.commit("base")
        let head = try await remote.openPR(1, files: ["a": "2\n"])
        _ = try await remote.prepare(1)
        let ref = PRRef(repo: remote.repo, number: 1)
        try await remote.mirrors.pinReviewed(ref, sha: head)
        let store = try StateStore()
        try await store.save(PRRecord(
            ref: ref, summary: PullRequestSummary(number: 1, title: "t", author: "a"),
            eligibility: Eligibility(isMine: false, exclusion: nil)
        ))
        var config = Config()
        config.repositories = [RepositoryConfig(name: remote.repo.fullName)]
        let janitor = Janitor(store: store, worktrees: remote.worktrees, inUse: { [] })

        #expect(await janitor.removeIdleWorktrees(config: config).removed == [ref])
        #expect(!remote.worktrees.hasWorktree(ref))
        #expect(try await remote.mirrors.referencedPRs(in: remote.repo) == [1])
        // With no worktree left there is none to report.
        #expect(await janitor.removeIdleWorktrees(config: config).removed.isEmpty)
    }

    @Test func runHistoryExpiresOnlyAfterThePRHasBeenClosedLongEnough() async throws {
        let temporary = try TemporaryDirectory()
        let paths = AppPaths(root: temporary.path("home"))
        try paths.createDirectories()
        let store = try StateStore()
        let repo = RepoRef(host: "github.com", owner: "org", name: "repo")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day = 86_400.0
        // Number, state, days since closing.
        let cases: [(Int, PullRequestState, Double)] = [(1, .merged, 91), (2, .closed, 89), (3, .open, 400), (4, .closed, 91)]
        for (number, state, age) in cases {
            let ref = PRRef(repo: repo, number: number)
            var pr = PRRecord(
                ref: ref, summary: PullRequestSummary(number: number, title: "t", author: "a"),
                eligibility: Eligibility(isMine: false, exclusion: nil)
            )
            pr.state = state
            pr.closedAt = state == .open ? nil : now.addingTimeInterval(-age * day)
            try await store.save(pr)
            try await store.save(RunRecord(
                id: "run\(number)", prKey: ref.key, harnessId: "h", agent: .claude, mode: .headless,
                startedAt: now, headSha: "abc"
            ))
            try FileManager.default.createDirectory(
                at: paths.runDirectory(for: ref, runID: "run\(number)"), withIntermediateDirectories: true
            )
        }
        try await store.save([FindingRecord(
            runId: "run1", findingId: "F1", prKey: PRRef(repo: repo, number: 1).key, fingerprint: "f", path: "a",
            requestedLine: 1, severity: .low, category: "c", quote: "q", status: .posted
        )])
        let busy = PRRef(repo: repo, number: 4).key
        let worktrees = try await FakeRemote().worktrees
        let janitor = Janitor(store: store, worktrees: worktrees, inUse: { [busy] })

        #expect(await janitor.expireRuns(config: Config(), paths: paths, now: now) == ["run1"])
        #expect(try await store.allRuns().map(\.id).sorted() == ["run2", "run3", "run4"])
        let gone = paths.runDirectory(for: PRRef(repo: repo, number: 1), runID: "run1")
        #expect(!FileManager.default.fileExists(atPath: gone.deletingLastPathComponent().path))
        #expect(FileManager.default.fileExists(atPath: paths.runDirectory(for: PRRef(repo: repo, number: 2), runID: "run2").path))
        // What was posted stays known.
        #expect(try await store.findings(runID: "run1").count == 1)
    }

    @Test func worktreesStillWorkAfterTheHomeMoves() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a": "1\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["a": "2\n"])
        _ = try await remote.prepare(1)
        let moved = AppPaths(root: remote.temporary.path("moved"))
        try RootRelocator.move(from: remote.paths.root, to: moved.root)
        let url = remote.source.path
        let mirrors = MirrorManager(paths: moved, git: remote.git, tokens: NoTokens(), cloneURL: { _ in url })
        let worktrees = WorktreeManager(paths: moved, git: remote.git, mirrors: mirrors)
        try await worktrees.repair(repo: remote.repo)
        let worktree = moved.worktree(for: PRRef(repo: remote.repo, number: 1))
        #expect(try await remote.git.text(["status", "--porcelain"], in: worktree) == "")
    }
}

@Suite struct MirrorReadTests {
    @Test func aFileThatIsNotThereIsNotAFailureToRead() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["dir/a*.txt": "1\n2\n"])
        try await remote.commit("base")
        let head = try await remote.openPR(1, files: ["b": "x\n"])
        _ = try await remote.prepare(1)
        #expect(try await remote.mirrors.lines(of: "dir/a*.txt", at: head, in: remote.repo) == ["1", "2"])
        #expect(try await remote.mirrors.lines(of: "dir/gone", at: head, in: remote.repo) == nil)
        #expect(try await remote.mirrors.lines(of: "dir", at: head, in: remote.repo) == nil)
        await #expect(throws: (any Error).self) {
            try await remote.mirrors.lines(of: "b", at: String(repeating: "0", count: 40), in: remote.repo)
        }
    }

    @Test func aFileTooLargeIsRefusedWithoutBeingRead() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["big.txt": String(repeating: "0123456789abcde\n", count: MirrorManager.lineLimit / 16 + 1)])
        try await remote.commit("base")
        let head = try await remote.openPR(1, files: ["b": "x\n"])
        _ = try await remote.prepare(1)
        let runner = RecordingRunner()
        let source = remote.source.path
        let mirrors = MirrorManager(
            paths: remote.paths, git: GitRunner(runner: runner), tokens: NoTokens(), cloneURL: { _ in source }
        )
        await #expect(throws: FileTooLarge.self) { try await mirrors.lines(of: "big.txt", at: head, in: remote.repo) }
        #expect(!runner.commands.contains { $0.contains("cat-file") })
        #expect(try await mirrors.lines(of: "b", at: head, in: remote.repo) == ["x"])
    }

    @Test func clonesCutShortAreClearedAwayButNothingElse() async throws {
        let remote = try await FakeRemote()
        try await remote.commit("base")
        try await remote.openPR(1, files: ["b": "x\n"])
        _ = try await remote.prepare(1)
        let mirror = remote.paths.mirror(for: remote.repo)
        let enterprise = remote.paths.mirror(for: RepoRef(host: "ghe.example.com", owner: "org", name: "repo"))
        let abandoned = [mirror, enterprise].map { $0.deletingLastPathComponent().appending(path: ".cloning-\(UUID().uuidString)") }
        // Neither is where a clone is made, so neither is PR Patrol's to delete.
        let others = [mirror.appending(path: ".cloning-inside"), remote.paths.mirrors.appending(path: ".cloning-above")]
        for directory in abandoned + others {
            try FileManager.default.createDirectory(at: directory.appending(path: "objects"), withIntermediateDirectories: true)
        }
        let removed = await remote.mirrors.removeAbandonedClones()
        #expect(Set(removed.map(\.lastPathComponent)) == Set(abandoned.map(\.lastPathComponent)))
        for directory in abandoned { #expect(!FileManager.default.fileExists(atPath: directory.path)) }
        for directory in others { #expect(FileManager.default.fileExists(atPath: directory.path)) }
        #expect(FileManager.default.fileExists(atPath: mirror.appending(path: "HEAD").path))
    }

    @Test func theCredentialAnswersForAHostHoweverItsNameIsCapitalized() async throws {
        let temporary = try TemporaryDirectory()
        // Stands in for git: asks the helper the way git does, for the URL it was given.
        let script = try temporary.write("""
        #!/bin/sh
        for url; do :; done
        "$GIT_ASKPASS" "Username for '$url': " && "$GIT_ASKPASS" "Password for 'https://x-access-token@${url#https://}': "

        """, to: "git")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let repo = RepoRef(host: "GitHub.Example.com", owner: "o", name: "r")
        let url = GitHubEndpoints(host: repo.host).cloneURL(for: repo)
        #expect(url == "https://github.example.com/o/r.git")
        let answers = try await GitRunner(executable: script.path).run(
            [String(url.dropLast("/o/r.git".count))], credential: GitCredential(host: "GITHUB.example.com", token: "secret")
        )
        #expect(String(decoding: answers, as: UTF8.self) == "x-access-token\nsecret\n")
    }
}

@Suite struct RunArtifactTests {
    @Test func whatTheAgentWritesCannotStandInForTheRecords() throws {
        let temporary = try TemporaryDirectory()
        let worktree = temporary.path("worktree")
        let artifacts = RunArtifacts(temporary.path("run"))
        try FileManager.default.createDirectory(at: artifacts.directory, withIntermediateDirectories: true)
        // Larger than other files are allowed to be.
        let diff = String(repeating: "+a line of the diff\n", count: 600_000)
        try temporary.write(diff, to: "worktree/.prpatrol/context/diff.patch")
        try artifacts.capture(worktree: worktree, redactor: Redactor(), beforeLaunch: true)

        try temporary.write("forged", to: "worktree/.prpatrol/context/diff.patch")
        try temporary.write("forged", to: "worktree/.prpatrol/posted.json")
        try temporary.write("{}", to: "worktree/.prpatrol/findings.json")
        try artifacts.capture(worktree: worktree, redactor: Redactor())

        func read(_ path: String) -> String? {
            try? String(contentsOf: artifacts.directory.appending(path: path), encoding: .utf8)
        }
        #expect(read("context/diff.patch") == diff)
        #expect(read("posted.json") == nil)
        #expect(read("agent-files/posted.json") == "forged")
        #expect(read("findings.json") == "{}")
        #expect(read("agent-files/findings.json") == nil)

        let restored = temporary.path("restored")
        try FileManager.default.createDirectory(at: restored, withIntermediateDirectories: true)
        try artifacts.restore(into: restored)
        #expect(try String(contentsOf: restored.appending(path: ".prpatrol/context/diff.patch"), encoding: .utf8) == diff)
    }
}

extension RunArtifactTests {
    @Test func findingsAreKeptHoweverManyFilesTheAgentLeaves() throws {
        let temporary = try TemporaryDirectory()
        let artifacts = RunArtifacts(temporary.path("run"))
        try FileManager.default.createDirectory(at: artifacts.directory, withIntermediateDirectories: true)
        // More than a listing returns, in a folder that may well be listed first.
        for number in 0..<2100 { try temporary.write("", to: "worktree/.prpatrol/a/\(number)") }
        try temporary.write("{}", to: "worktree/.prpatrol/findings.json")
        try artifacts.capture(worktree: temporary.path("worktree"), redactor: Redactor())
        #expect(artifacts.findingsData == Data("{}".utf8))
    }
}

@Suite struct SanitizerRuleTests {
    @Test(arguments: [
        ("CLAUDE.md", AgentConfigSanitizer.Kind.instructions), ("a/b/Agents.MD", .instructions),
        (".cursor/rules/x.mdc", .instructions), (".claude/CLAUDE.md", .instructions),
        (".github/instructions/a.instructions.md", .instructions), (".cursorrules", .instructions),
        (".cursor/cli.json", .other), (".cursor/rules", .other), (".claude/settings.local.json", .other),
        (".claude/commands/x.md", .other), ("pkg/.mcp.json", .other), (".vscode/mcp.json", .other),
        (".github/hooks/h.json", .other), ("CLAUDE.local.md", .other), (".claude/skills/CLAUDE.md", .other),
        (".cur\u{17F}or/mcp.json", .other), (".mcp.j\u{17F}on", .other),
        (".claude-plugin", .other), (".claude-plugin/plugin.json", .other), ("pkg/.claude-plugin/hooks/hooks.json", .other),
        (".github/lsp.json", .other), ("pkg/.GitHub/LSP.json", .other),
        ("lsp.json", .other), ("LSP.JSON", .other),
        ("AGENT.md", .instructions), ("pkg/Agent.md", .instructions),
        (".grok/rules/style.md", .instructions), (".grok/config.toml", .other), (".grok/hooks/x.json", .other),
        (".grok/skills/s/SKILL.md", .other), (".gr\u{6F}k/plugins/p/plugin.json", .other), (".grok-plugin/plugin.json", .other),
        (".grok", .other),
    ])
    func classifies(path: String, kind: AgentConfigSanitizer.Kind) {
        #expect(AgentConfigSanitizer.classify(path) == kind)
    }

    // Documentation doesn't say these load from a repository, so they are left as they are.
    @Test(arguments: [
        "src/main.swift", ".github/workflows/ci.yml", ".github", ".vscode/settings.json", "docs/claude.mdx",
        "pkg/lsp.json", ".lsp.json", ".github/plugin/plugin.json", ".plugin/plugin.json", ".cursor-plugin/plugin.json",
        ".worktreeinclude", ".github/allowed_models.txt",
    ])
    func ignoresOrdinaryFiles(path: String) {
        #expect(AgentConfigSanitizer.classify(path) == nil)
    }

    @Test func keepsOnlyNetworkSettingsFromGlobalGitConfig() {
        let output = "http.proxy\nhttp://p:8080\0http.https://ghe.example.com/.sslcainfo\n/ca.pem\0http.sslverify\nfalse\0http.extraheader\nsecret\0"
        #expect(GitRunner.networkSettings(from: output) == [
            "http.proxy=http://p:8080", "http.https://ghe.example.com/.sslcainfo=/ca.pem",
        ])
    }
}

@Suite struct DiffSummaryTests {
    @Test func countsFilesAndLinesAndNamesTheSensitiveOnes() {
        let raw = [
            ":100644 100644 aaa bbb M", "src/a.swift",
            ":000000 100644 000 ccc A", ".claude/settings.json",
            ":000000 100644 000 ddd A", ".github/workflows/ci.yml",
            ":100644 000000 eee 000 D", "CLAUDE.md",
            ":100644 100644 fff ggg R090", "old/AGENTS.md", "new/AGENTS.md",
            ":100644 100644 hhh iii M", "image.png",
        ].joined(separator: "\0") + "\0"
        let numstat = ["3\t1\tsrc/a.swift", "5\t0\t.claude/settings.json", "2\t2\t.github/workflows/ci.yml", "0\t4\tCLAUDE.md",
                       "1\t1\t", "old/AGENTS.md", "new/AGENTS.md", "-\t-\timage.png"].joined(separator: "\0") + "\0"
        let summary = DiffFingerprint.summarizeChange(raw: raw, numstat: numstat)
        #expect(summary.files == 6)
        #expect(summary.additions == 11)
        #expect(summary.deletions == 8)
        #expect(summary.binaryFiles == 1)
        #expect(summary.agentConfig == [".claude/settings.json", "CLAUDE.md", "new/AGENTS.md", "old/AGENTS.md"])
        #expect(summary.ci == [".github/workflows/ci.yml"])
        #expect(summary.touchesConfiguration)
    }

    @Test func anOrdinaryChangeTouchesNothingSensitive() {
        let raw = ":100644 100644 aaa bbb M\0src/a.swift\0"
        let summary = DiffFingerprint.summarizeChange(raw: raw, numstat: "1\t1\tsrc/a.swift\0")
        #expect(!summary.touchesConfiguration)
        #expect(summary.files == 1)
    }

    @Test func pipelineFilesAreRecognisedWhateverTheirCase() {
        for path in [".GitHub/Workflows/x.yml", "Jenkinsfile", "pkg/.circleci/config.yml", ".gitlab-ci.yml"] {
            #expect(DiffSummary.isPipeline(path), "\(path)")
        }
        #expect(!DiffSummary.isPipeline(".github/CODEOWNERS"))
    }

    @Test func aPollKeepsTheSummaryAndTheStoreRoundTripsIt() async throws {
        let state = try StateStore()
        let ref = PRRef(repo: RepoRef(host: "github.com", owner: "o", name: "r"), number: 1)
        var pr = PRRecord(ref: ref, summary: PullRequestSummary(number: 1, title: "t", author: "a"), eligibility: Eligibility(isMine: false, exclusion: nil))
        var summary = DiffSummary()
        summary.files = 2
        summary.agentConfig = ["CLAUDE.md"]
        pr.diffSummary = summary
        try await state.save(pr)
        #expect(try await state.pr(ref.key)?.diffSummary == summary)
    }
}
