import Foundation
import Testing
@testable import PRPatrolCore

/// Checks against a real repository. Skipped unless `PRPATROL_LIVE_REPO` is set to `owner/repo`
/// and `gh` is signed in. Reading only.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PRPATROL_LIVE_REPO"] != nil))
struct LiveReadTests {
    private let repository = ProcessInfo.processInfo.environment["PRPATROL_LIVE_REPO"] ?? ""

    @Test func pollsARealRepository() async throws {
        var config = Config()
        config.repositories = [RepositoryConfig(name: repository)]
        let tokens = TokenProvider(shell: LoginShell())
        let store = try StateStore()
        let engine = SyncEngine(store: store, clients: ClientRegistry(tokens: tokens))

        let result = try #require(await engine.poll(config: config).first)
        #expect(result.error == nil)
        #expect((result.rateLimit?.remaining ?? 0) > 0)
        let overviews = try await store.overviews()
        for overview in overviews {
            let pr = overview.pr
            print("#\(pr.number) mine=\(pr.isMine) eligible=\(pr.eligible) \(pr.exclusion ?? "") draft=\(pr.isDraft) labels=\(pr.labels) detail=\(pr.detail != nil)")
        }
        print("repo:", try await store.repos().map { "\($0.name) \($0.viewerPermission ?? "?")" })
        // A second poll with nothing changed is silent.
        #expect(try #require(await engine.poll(config: config).first).events.isEmpty)
    }

    @Test func clonesFingerprintsAndChecksOutARealPR() async throws {
        let temporary = try TemporaryDirectory()
        let paths = AppPaths(root: temporary.path("home"))
        try paths.createDirectories()
        let shell = LoginShell()
        let tokens = TokenProvider(shell: shell)
        let git = await GitRunner.configured(shell: shell)
        let mirrors = MirrorManager(paths: paths, git: git, tokens: tokens)
        let worktrees = WorktreeManager(paths: paths, git: git, mirrors: mirrors)
        let host = GitHubHost(host: "github.com")
        let client = await ClientRegistry(tokens: tokens).client(for: host)
        let parts = repository.split(separator: "/").map(String.init)
        let repo = RepoRef(host: host.host, owner: parts[0], name: parts[1])
        let summary = try #require(try await client.openPullRequests(in: repo).pullRequests.min { $0.number < $1.number })
        let pr = PRRef(repo: repo, number: summary.number)

        let fingerprint = try await mirrors.fingerprint(for: pr, host: host, baseRef: summary.baseRefName, headSha: summary.headOid)
        #expect(fingerprint.count == 64)
        let context = PRContext(
            repository: repo.fullName, number: pr.number, title: summary.title, author: summary.author,
            url: summary.url, isDraft: summary.isDraft, labels: summary.labels, description: "",
            baseRef: summary.baseRefName, baseSha: "", mergeBase: "", headSha: ""
        )
        let prepared = try await worktrees.prepare(pr, host: host, context: context, threads: [])
        #expect(prepared.fetched.headSha == summary.headOid)
        let diff = try String(contentsOf: prepared.url.appending(path: ".prpatrol/context/diff.patch"), encoding: .utf8)
        #expect(diff.contains("diff --git"))
        #expect(try await git.text(["status", "--porcelain"], in: prepared.url) == "")

        // The token is nowhere on disk.
        let token = try await tokens.token(for: host)
        let scan = try await SystemProcessRunner().run(ProcessSpec(
            executable: "/usr/bin/grep", arguments: ["-rlF", "-f", "-", paths.root.path], input: Data(token.utf8)
        ))
        #expect(scan.status == 1, "\(scan.outputText)")
        try await worktrees.remove(pr)
        #expect(!worktrees.hasWorktree(pr))
    }
}

/// Writes to a real repository, so it runs only when `PRPATROL_LIVE_SANDBOX_REPO` names one whose name ends in `-sandbox`.
/// It leaves one resolved comment thread behind on the pull request named by `PRPATROL_LIVE_SANDBOX_PR`.
@Suite(.enabled(if: (ProcessInfo.processInfo.environment["PRPATROL_LIVE_SANDBOX_REPO"] ?? "").hasSuffix("-sandbox")))
struct LiveSandboxWriteTests {
    private let repository = ProcessInfo.processInfo.environment["PRPATROL_LIVE_SANDBOX_REPO"] ?? ""
    private let number = Int(ProcessInfo.processInfo.environment["PRPATROL_LIVE_SANDBOX_PR"] ?? "") ?? 0

    @Test func repliesToAndResolvesARealThread() async throws {
        let host = GitHubHost(host: "github.com")
        let client = await ClientRegistry(tokens: TokenProvider(shell: LoginShell())).client(for: host)
        let parts = repository.split(separator: "/").map(String.init)
        let repo = RepoRef(host: host.host, owner: parts[0], name: parts[1])
        let pr = PRRef(repo: repo, number: number)
        let summary = try #require(try await client.openPullRequests(in: repo).pullRequests.first { $0.number == number })
        let path = try #require(ProcessInfo.processInfo.environment["PRPATROL_LIVE_SANDBOX_PATH"])

        let review = try await client.createReview(
            ReviewRequest(
                commitID: summary.headOid, body: "", event: "COMMENT",
                comments: [ReviewCommentDraft(path: path, line: 1, side: "RIGHT", body: "PR Patrol live check: thread to reply to and resolve.")]
            ),
            on: pr
        )
        let comment = try #require(try await client.comments(inReview: review.databaseId, on: pr).first)
        let thread = try #require(
            try await client.pullRequestDetails([number], in: repo).first?.threads.first { $0.comments.first?.databaseId == comment.databaseId }
        )
        let reply = try await client.reply(toComment: comment.databaseId, body: "Live check reply.", on: pr)
        #expect(reply.body == "Live check reply.")
        try await client.resolveThread(id: thread.id)
        let after = try #require(try await client.pullRequestDetails([number], in: repo).first?.threads.first { $0.id == thread.id })
        #expect(after.isResolved)
        #expect(after.comments.count == 2)
    }
}
