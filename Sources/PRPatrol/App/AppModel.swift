import PRPatrolCore
import SwiftUI

@Observable
final class AppModel {
    private(set) var paths: AppPaths
    private(set) var configState = ConfigState()
    /// A failed startup or user action, shown until dismissed.
    var failure: String?

    @ObservationIgnored private var store: ConfigStore
    @ObservationIgnored private var logger: FileLogger
    @ObservationIgnored private var subscription: Task<Void, Never>?

    /// Also settable for one launch with `-prpatrolHome <path>`.
    private static let homeKey = "prpatrolHome"

    var config: Config { configState.config }

    init() {
        let root = UserDefaults.standard.string(forKey: Self.homeKey)
            .map { URL(filePath: $0, directoryHint: .isDirectory) } ?? AppPaths.defaultRoot
        let paths = AppPaths(root: root)
        self.paths = paths
        store = ConfigStore(paths: paths)
        logger = FileLogger(directory: paths.logs)
    }

    func start() async {
        do {
            let state = try await store.start()
            configState = state
            await logger.log(.info, "PR Patrol started. Home: \(paths.root.path)")
            await report(state)
        } catch {
            await fail("Couldn't open the PR Patrol home at \(paths.root.path): \(error.localizedDescription)")
            return
        }
        let states = await store.states()
        subscription = Task { [weak self] in
            for await state in states {
                guard let self, state != configState else { continue }
                configState = state
                await report(state)
            }
        }
    }

    func update(_ change: @escaping @Sendable (inout Config) -> Void) {
        Task {
            do {
                try await store.update(change)
            } catch {
                // Drops the value a control showed ahead of the save.
                configState = await store.current
                await fail(error.localizedDescription)
            }
        }
    }

    func binding<Value: Sendable>(_ keyPath: any WritableKeyPath<Config, Value> & Sendable) -> Binding<Value> {
        Binding(
            get: { self.config[keyPath: keyPath] },
            set: { value in
                // Shown immediately so a control doesn't snap back while the save is in flight.
                self.configState.config[keyPath: keyPath] = value
                self.update { $0[keyPath: keyPath] = value }
            }
        )
    }

    func changeHome(to destination: URL, movingData: Bool) async {
        subscription?.cancel()
        await store.stop()
        do {
            if movingData {
                try RootRelocator.move(from: paths.root, to: destination)
            }
            paths = AppPaths(root: destination)
            UserDefaults.standard.set(destination.path, forKey: Self.homeKey)
        } catch {
            await fail("Couldn't change the PR Patrol home: \(error.localizedDescription)")
        }
        store = ConfigStore(paths: paths)
        logger = FileLogger(directory: paths.logs)
        configState = ConfigState()
        await start()
    }

    func openConfigFile() {
        NSWorkspace.shared.open(paths.configFile)
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func report(_ state: ConfigState) async {
        if let error = state.error {
            await logger.log(.error, "config.yaml rejected:\n\(error)")
        } else {
            await logger.log(.info, "config.yaml loaded with \(state.config.repositories.count) repositories.")
        }
    }

    private func fail(_ message: String) async {
        failure = message
        await logger.log(.error, message)
    }
}
