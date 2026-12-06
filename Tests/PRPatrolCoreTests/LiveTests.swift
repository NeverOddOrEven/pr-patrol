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
}
