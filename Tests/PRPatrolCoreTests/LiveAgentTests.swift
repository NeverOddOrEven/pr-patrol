import Foundation
import Testing
@testable import PRPatrolCore

private let environment = ProcessInfo.processInfo.environment

/// Runs a real agent headless on a pull request in a sandbox repository through the same coordinator the app uses,
/// then plans (never sends) what would be posted. GitHub is only read. Needs `PRPATROL_LIVE_SANDBOX_REPO` ending in
/// `-sandbox`, `PRPATROL_LIVE_PR`, and `PRPATROL_LIVE_AGENT_KIND` of `claude`, `cursor` or `copilot`.
/// `PRPATROL_LIVE_BINARY` optionally names the agent's binary, such as a wrapper that tries other permission flags.
@Suite(.enabled(if: (environment["PRPATROL_LIVE_SANDBOX_REPO"] ?? "").hasSuffix("-sandbox") && environment["PRPATROL_LIVE_AGENT_KIND"] != nil))
struct LiveAgentTests {
    @Test func aRealAgentReviewsASandboxPullRequestWithoutPosting() async throws {
        let repository = try #require(environment["PRPATROL_LIVE_SANDBOX_REPO"])
        let number = try #require(environment["PRPATROL_LIVE_PR"].flatMap { Int($0) })
        let kind = try #require(environment["PRPATROL_LIVE_AGENT_KIND"].flatMap { AgentKind(rawValue: $0) })
        let model = environment["PRPATROL_LIVE_MODEL"]
        let temporary = try TemporaryDirectory()
        let paths = AppPaths(root: temporary.path("home"))
        try paths.createDirectories()

        let state = try StateStore(path: paths.stateDatabase)
        let store = ConfigStore(paths: paths)
        try await store.start()
        try await store.update {
            $0.repositories = [RepositoryConfig(name: repository)]
            $0.agents.defaultAgent = kind
            $0.agents[kind].orchestrator.model = model
            $0.agents[kind].timeoutMinutes = 10
            if let binary = environment["PRPATROL_LIVE_BINARY"], !binary.isEmpty { $0.agents[kind].binary = binary }
        }
        let harnesses = HarnessStore(paths: paths)
        try harnesses.create(HarnessTemplate.singleReviewer.harness(id: "single", name: "Single reviewer"))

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
        let key = PRRef(repo: RepoRef(await store.current.config.repositories[0]), number: number).key
        let id = try await coordinator.start(RunRequest(
            prKey: key, harnessID: "single", overrides: SettingsOverride(mode: .headless, postMode: .triage), attended: false
        )).runID
        var run = try #require(try await state.run(id))
        while run.endedAt == nil {
            try await Task.sleep(for: .seconds(2))
            run = try #require(try await state.run(id))
        }
        print("run:", run.status.rawValue, run.error ?? "", "agent:", run.agent.rawValue, "model:", run.modelReported ?? "?")
        let document = try #require(await coordinator.findings(runID: id)?.document)
        print("summary:", document.summary)
        for finding in document.findings { print("finding:", finding.id, finding.severity.rawValue, "\(finding.path):\(finding.line)", finding.finding) }

        let posting = PostingService(paths: paths, state: state, config: store, clients: clients, mirrors: mirrors)
        let preview = try await posting.preview(runID: id)
        for item in preview.plan.findings { print("placed:", item.id, item.placement, "line", item.line, item.anchor?.corrected == true ? "(corrected)" : "") }
        for item in preview.plan.ignored { print("ignored:", item.id, item.reason) }
        #expect(run.status != .failed)
        print("launch:", try? String(contentsOf: paths.runDirectory(for: PRRef(repo: RepoRef(await store.current.config.repositories[0]), number: number), runID: id).appending(path: "launch.json"), encoding: .utf8))
    }
}
