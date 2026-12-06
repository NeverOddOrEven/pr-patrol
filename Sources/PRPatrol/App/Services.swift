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
    let engine: SyncEngine

    init(paths: AppPaths, configStore: ConfigStore, logger: FileLogger) throws {
        self.paths = paths
        self.configStore = configStore
        self.logger = logger
        state = try StateStore(path: paths.stateDatabase)
        shell = LoginShell()
        tokens = TokenProvider(shell: shell, onToken: { await logger.register(secret: $0) })
        clients = ClientRegistry(tokens: tokens)
        engine = SyncEngine(store: state, clients: clients)
    }
}
