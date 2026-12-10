import PRPatrolCore

/// The long-lived objects that belong to one PR Patrol home.
struct Services {
    let paths: AppPaths
    let logger: FileLogger
    let configStore: ConfigStore
    let state: StateStore
    let shell: LoginShell
    let tokens: TokenProvider
    let clients: ClientRegistry
    let mirrors: MirrorManager
    let worktrees: WorktreeManager
    let janitor: Janitor
    let engine: SyncEngine
    let discovery: AgentDiscovery
    let runs: RunCoordinator
    let autopilot: AutopilotDriver
    let posting: PostingService
    let heldPosts: HeldPosts
    let retries: HeldReviewRetries
    let splitter: StackSplitter
    let afterPush: AfterPush
    let approver: PullRequestApprover

    init(paths: AppPaths, configStore: ConfigStore, logger: FileLogger) async throws {
        self.paths = paths
        self.configStore = configStore
        self.logger = logger
        state = try StateStore(path: paths.stateDatabase)
        shell = LoginShell()
        tokens = TokenProvider(shell: shell, onToken: { await logger.register(secret: $0) })
        clients = ClientRegistry(tokens: tokens)
        let git = await GitRunner.configured(shell: shell)
        mirrors = MirrorManager(paths: paths, git: git, tokens: tokens)
        worktrees = WorktreeManager(paths: paths, git: git, mirrors: mirrors)
        discovery = AgentDiscovery(shell: shell, secrets: { [tokens] in
            await tokens.available(for: await configStore.current.config.github.hosts)
        })
        let runs = RunCoordinator(.init(
            paths: paths, state: state, config: configStore, clients: clients, tokens: tokens, shell: shell,
            mirrors: mirrors, worktrees: worktrees, discovery: discovery
        ))
        self.runs = runs
        let posting = PostingService(paths: paths, state: state, config: configStore, clients: clients, mirrors: mirrors)
        self.posting = posting
        autopilot = AutopilotDriver(
            state: state, config: configStore, starter: runs, hasPendingReview: { await posting.hasPendingReview(prKey: $0) }
        )
        splitter = StackSplitter(paths: paths, state: state, config: configStore, clients: clients, mirrors: mirrors)
        let heldPosts = HeldPosts(state: state, handlers: [
            SplitProposals(paths: paths, state: state, config: configStore, clients: clients),
            ReviewPosts(paths: paths, state: state, config: configStore, posting: posting),
            ReplyAnswers(paths: paths, state: state, config: configStore, clients: clients),
            ResolutionAnswers(paths: paths, state: state, config: configStore, clients: clients, mirrors: mirrors),
        ])
        self.heldPosts = heldPosts
        retries = HeldReviewRetries(state: state, heldPosts: heldPosts, posting: posting)
        afterPush = AfterPush(state: state, mirrors: mirrors)
        approver = PullRequestApprover(shell: shell, tokens: tokens)
        janitor = Janitor(
            store: state, worktrees: worktrees, inUse: { await runs.busyPRs() },
            report: { await logger.log(.error, $0) }
        )
        engine = SyncEngine(store: state, clients: clients, fingerprinter: mirrors, branchChecker: mirrors, closedHandler: janitor, stackFixChecker: mirrors)
    }
}
