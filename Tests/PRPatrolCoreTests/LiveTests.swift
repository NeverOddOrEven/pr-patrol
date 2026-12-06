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
