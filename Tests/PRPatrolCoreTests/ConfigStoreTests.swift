import Foundation
import Testing
@testable import PRPatrolCore

private struct TimedOut: Error {}

private func waitForState(
    in store: ConfigStore,
    where matches: @escaping @Sendable (ConfigState) -> Bool
) async throws -> ConfigState {
    let states = await store.states()
    return try await withThrowingTaskGroup(of: ConfigState.self) { group in
        group.addTask {
            for await state in states where matches(state) { return state }
            throw TimedOut()
        }
        group.addTask {
            try await Task.sleep(for: .seconds(10))
            throw TimedOut()
        }
        defer { group.cancelAll() }
        return try #require(try await group.next())
    }
}

@Suite(.serialized) struct ConfigStoreTests {
    private let home: TemporaryDirectory
    private let paths: AppPaths
    private let store: ConfigStore

    init() throws {
        home = try TemporaryDirectory()
        paths = AppPaths(root: home.path("PRPatrol"))
        store = ConfigStore(paths: paths)
    }

    @Test func firstStartCreatesTheHomeAndACommentedConfig() async throws {
        let state = try await store.start()
        #expect(state == ConfigState())
        #expect(try String(contentsOf: paths.configFile, encoding: .utf8) == ConfigTemplate.text)
        for directory in [paths.harnesses, paths.mirrors, paths.worktrees, paths.runs, paths.logs] {
            #expect(FileManager.default.fileExists(atPath: directory.path))
        }
        await store.stop()
    }

    @Test func reloadsAfterAnAtomicReplace() async throws {
        try await store.start()
        for minutes in [3, 4] {
            try Data("pollIntervalMinutes: \(minutes)".utf8).write(to: paths.configFile, options: .atomic)
            _ = try await waitForState(in: store) { $0.config.pollIntervalMinutes == minutes }
        }
        await store.stop()
    }

    @Test func reloadsAfterAnInPlaceWrite() async throws {
        try await store.start()
        for minutes in [7, 8] {
            let handle = try FileHandle(forWritingTo: paths.configFile)
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: Data("pollIntervalMinutes: \(minutes)".utf8))
            try handle.close()
            _ = try await waitForState(in: store) { $0.config.pollIntervalMinutes == minutes }
        }
        await store.stop()
    }

    @Test func keepsTheLastValidConfigWhileTheFileIsBroken() async throws {
        try await store.start()
        try Data("pollIntervalMinutes: 9".utf8).write(to: paths.configFile)
        await store.reload()
        try Data("pollIntervalMinutes: 0".utf8).write(to: paths.configFile)
        await store.reload()

        var state = await store.current
        #expect(state.config.pollIntervalMinutes == 9)
        #expect(state.error?.contains("pollIntervalMinutes") == true)

        try Data("pollIntervalMinutes: 11".utf8).write(to: paths.configFile)
        await store.reload()
        state = await store.current
        #expect(state == ConfigState(config: try ConfigCodec.decode("pollIntervalMinutes: 11")))
        await store.stop()
    }

    @Test func anInvalidFileAtStartupFallsBackToDefaults() async throws {
        try home.write("nonsense: true", to: "PRPatrol/config.yaml")
        let state = try await store.start()
        #expect(state.config == Config())
        #expect(state.error?.contains("nonsense") == true)
        await store.stop()
    }

    @Test func updateKeepsAHandEditThatHasNotBeenReloaded() async throws {
        try await store.start()
        await store.stop()
        try Data("pollIntervalMinutes: 42".utf8).write(to: paths.configFile)

        try await store.update { $0.review.postMode = .triage }

        let saved = try ConfigCodec.decode(String(contentsOf: paths.configFile, encoding: .utf8))
        #expect(saved.pollIntervalMinutes == 42)
        #expect(saved.review.postMode == .triage)
    }

    @Test func updateRefusesToOverwriteABrokenFile() async throws {
        try await store.start()
        await store.stop()
        try Data("review: [".utf8).write(to: paths.configFile)

        await #expect(throws: ConfigError.self) {
            try await store.update { $0.pollIntervalMinutes = 1 }
        }
        #expect(try String(contentsOf: paths.configFile, encoding: .utf8) == "review: [")
    }

    @Test func updateRefusesAnInvalidValue() async throws {
        try await store.start()
        await store.stop()
        await #expect(throws: ConfigError.self) {
            try await store.update { $0.pollIntervalMinutes = 0 }
        }
        #expect(try String(contentsOf: paths.configFile, encoding: .utf8) == ConfigTemplate.text)
    }

    @Test func ignoresAConfigThatLinksOutsideTheHome() async throws {
        let outside = try home.write("pollIntervalMinutes: 2", to: "outside.yaml")
        try paths.createDirectories()
        try FileManager.default.createSymbolicLink(at: paths.configFile, withDestinationURL: outside)

        let state = try await store.start()
        #expect(state.config.pollIntervalMinutes == 15)
        #expect(state.error?.contains("outside") == true)
        await store.stop()
    }
}
