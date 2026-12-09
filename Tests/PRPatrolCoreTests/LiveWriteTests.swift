import Foundation
import Testing
@testable import PRPatrolCore

private let environment = ProcessInfo.processInfo.environment

/// Reviews a real pull request and **posts to it**. Skipped unless `PRPATROL_LIVE_WRITE_REPO` names
/// a repository you're willing to have written to. `PRPATROL_LIVE_PR` picks the PR,
/// `PRPATROL_LIVE_HOME` keeps state between runs (so a second run re-reviews), and
/// `PRPATROL_LIVE_AGENT=claude` uses the real Claude Code instead of the fake agent.
@Suite(.enabled(if: environment["PRPATROL_LIVE_WRITE_REPO"] != nil))
struct LiveWriteTests {
    @Test func reviewsAndPosts() async throws {
        let repository = try #require(environment["PRPATROL_LIVE_WRITE_REPO"])
        let number = try #require(environment["PRPATROL_LIVE_PR"].flatMap { Int($0) })
        let real = environment["PRPATROL_LIVE_AGENT"] == "claude"
        let mode = environment["PRPATROL_LIVE_POSTMODE"].flatMap { PostMode(rawValue: $0) } ?? .comment
        let temporary = try TemporaryDirectory()
        let paths = AppPaths(root: environment["PRPATROL_LIVE_HOME"].map { URL(filePath: $0) } ?? temporary.path("home"))
        try paths.createDirectories()

        let state = try StateStore(path: paths.stateDatabase)
        let store = ConfigStore(paths: paths)
        try await store.start()
        let agent = fakeAgent
        try await store.update {
            $0.repositories = [RepositoryConfig(name: repository)]
            $0.agents.defaultAgent = .claude
            $0.agents.claude.binary = real ? "auto" : agent
            $0.agents.claude.orchestrator.model = real ? "sonnet" : nil
            $0.agents.claude.orchestrator.effort = "low"
            $0.agents.claude.timeoutMinutes = 10
        }
        let harnesses = HarnessStore(paths: paths)
        if (try? harnesses.load("single")) == nil {
            try harnesses.create(HarnessTemplate.singleReviewer.harness(id: "single", name: "Single reviewer"))
        }

        let shell = LoginShell()
        let tokens = TokenProvider(shell: shell)
        let clients = ClientRegistry(tokens: tokens)
        let git = await GitRunner.configured(shell: shell)
        let mirrors = MirrorManager(paths: paths, git: git, tokens: tokens)
        let worktrees = WorktreeManager(paths: paths, git: git, mirrors: mirrors)
        let polled = await SyncEngine(store: state, clients: clients, fingerprinter: mirrors).poll(config: await store.current.config)
        #expect(polled.first?.error == nil)

        let coordinator = RunCoordinator(.init(
            paths: paths, state: state, config: store, clients: clients, tokens: tokens, shell: shell,
            mirrors: mirrors, worktrees: worktrees, discovery: AgentDiscovery(shell: shell)
        ))
        let repo = RepoRef(await store.current.config.repositories[0])
        let key = PRRef(repo: repo, number: number).key
        let id = try await coordinator.start(RunRequest(
            prKey: key, harnessID: "single", overrides: SettingsOverride(mode: .headless, postMode: mode), attended: false
        )).runID
        var run = try #require(try await state.run(id))
        while run.endedAt == nil {
            try await Task.sleep(for: .seconds(2))
            run = try #require(try await state.run(id))
        }
        print("run:", run.status.rawValue, run.error ?? "", "model:", run.modelReported ?? "?")
        let document = try #require(await coordinator.findings(runID: id)?.document)
        print("summary:", document.summary)
        for finding in document.findings { print("finding:", finding.id, finding.severity.rawValue, "\(finding.path):\(finding.line)", finding.finding) }
        for resolution in document.resolutions { print("resolution:", resolution.threadId, resolution.status.rawValue, resolution.evidence) }

        let posting = PostingService(paths: paths, state: state, config: store, clients: clients, mirrors: mirrors)
        let preview = try await posting.preview(runID: id)
        for item in preview.plan.findings { print("placed:", item.id, item.placement, "line", item.line, item.anchor?.corrected == true ? "(corrected)" : "") }
        for item in preview.plan.ignored { print("ignored:", item.id, item.reason) }
        print(preview.payload)
        let result = try await posting.post(runID: id, options: PostingOptions(expected: preview.plan))
        print("result:", result.summary, result.reviewURL ?? "", result.warnings)
        #expect(result.warnings.isEmpty)

        let client = await clients.client(for: GitHubHost(host: repo.host))
        let detail = try #require(try await client.pullRequestDetails([number], in: repo).first)
        for thread in detail.threads {
            print("thread:", thread.id, "\(thread.path):\(thread.line ?? 0)", "resolved:", thread.isResolved, "comments:", thread.comments.count)
        }
        for record in try await state.findings(runID: id) {
            print("record:", record.findingId, record.status.rawValue, record.commentId ?? 0, record.threadId ?? "-")
        }
    }

    /// GitHub has to reject a comment outside the diff in the way the retry expects.
    @Test(.enabled(if: environment["PRPATROL_LIVE_BAD_ANCHOR_PR"] != nil))
    func aCommentOutsideTheDiffIsAValidationFailure() async throws {
        let repository = try #require(environment["PRPATROL_LIVE_WRITE_REPO"]).split(separator: "/").map(String.init)
        let number = try #require(environment["PRPATROL_LIVE_BAD_ANCHOR_PR"].flatMap { Int($0) })
        let repo = RepoRef(host: "github.com", owner: repository[0], name: repository[1])
        let client = await ClientRegistry(tokens: TokenProvider(shell: LoginShell())).client(for: GitHubHost(host: repo.host))
        let head = try #require(try await client.openPullRequests(in: repo).pullRequests.first { $0.number == number }).headOid
        let request = ReviewRequest(commitID: head, body: "anchor check", event: "COMMENT", comments: [
            ReviewCommentDraft(path: "no/such/file", line: 1, side: "RIGHT", body: "x"),
        ])
        do {
            _ = try await client.createReview(request, on: PRRef(repo: repo, number: number))
            Issue.record("GitHub accepted it")
        } catch GitHubError.validationFailed(let message) {
            print("422:", message)
        }
    }
}
