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
        janitor = Janitor(store: state, worktrees: worktrees, report: { await logger.log(.error, $0) })
        engine = SyncEngine(store: state, clients: clients, fingerprinter: mirrors, closedHandler: janitor)
    }
}
