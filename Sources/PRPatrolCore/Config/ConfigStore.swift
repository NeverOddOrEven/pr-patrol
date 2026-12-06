import Foundation

public struct ConfigState: Equatable, Sendable {
    /// The last configuration that loaded successfully, or the defaults if none has.
    public var config: Config
    /// Why the file on disk isn't in use.
    public var error: String?

    public init(config: Config = Config(), error: String? = nil) {
        self.config = config
        self.error = error
    }
}

/// Owns `config.yaml`: creation, loading, hot reload, and in-app saves.
public actor ConfigStore {
    private let paths: AppPaths
    private var state = ConfigState()
    private var watcher: FileWatcher?
    private var subscribers: [UUID: AsyncStream<ConfigState>.Continuation] = [:]

    public init(paths: AppPaths) {
        self.paths = paths
    }

    public var current: ConfigState { state }

    @discardableResult
    public func start() throws -> ConfigState {
        try paths.createDirectories()
        if !FileManager.default.fileExists(atPath: paths.configFile.path) {
            try Data(ConfigTemplate.text.utf8).write(to: paths.configFile, options: .withoutOverwriting)
        }
        let watcher = FileWatcher(file: paths.configFile) { [weak self] in
            Task { await self?.reload() }
        }
        watcher.start()
        self.watcher = watcher
        reload()
        return state
    }

    public func stop() {
        watcher?.stop()
        watcher = nil
        for continuation in subscribers.values { continuation.finish() }
        subscribers = [:]
    }

    /// The current state, followed by every change to it.
    public func states() -> AsyncStream<ConfigState> {
        let (stream, continuation) = AsyncStream.makeStream(of: ConfigState.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        continuation.yield(state)
        return stream
    }

    public func reload() {
        var next = state
        do {
            next = ConfigState(config: try load())
        } catch {
            next.error = error.localizedDescription
        }
        publish(next)
    }

    /// Applies a change to what is on disk now, so a hand edit made a moment ago isn't overwritten.
    /// Refuses while the file is invalid, because saving would discard the edit in progress.
    public func update(_ change: @Sendable (inout Config) -> Void) throws {
        var config: Config
        do {
            config = try load()
        } catch {
            reload()
            throw ConfigError("Fix config.yaml before changing settings here.\n\(error.localizedDescription)")
        }
        change(&config)
        let text = try ConfigCodec.encode(config)
        try Data(text.utf8).write(to: try containedConfigFile(), options: .atomic)
        publish(ConfigState(config: config))
    }

    private func load() throws -> Config {
        let file = try containedConfigFile()
        guard let data = FileManager.default.contents(atPath: file.path) else {
            throw ConfigError("config.yaml is missing or unreadable.")
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ConfigError("config.yaml isn't valid UTF-8.")
        }
        return try ConfigCodec.decode(text)
    }

    /// The file to read and write, with any symlink followed. It has to stay inside the home directory.
    private func containedConfigFile() throws -> URL {
        let file = paths.configFile
        guard AppPaths.isContained(file, in: paths.root),
              let components = AppPaths.resolvedComponents(file)
        else {
            throw ConfigError("config.yaml points outside the PR Patrol home.")
        }
        return URL(filePath: NSString.path(withComponents: components))
    }

    private func publish(_ next: ConfigState) {
        guard next != state else { return }
        state = next
        for continuation in subscribers.values { continuation.yield(next) }
    }

    private func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
    }
}
