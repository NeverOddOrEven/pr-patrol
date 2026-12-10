import CryptoKit
import Foundation
import Testing
@testable import PRPatrolCore

@Suite struct ExpectedFilesTests {
    @Test func listsWhereAnAgentLooksOutsideTheRepositoryWithoutKeepingContents() throws {
        let temporary = try TemporaryDirectory()
        let home = temporary.path("home")
        let worktree = temporary.path("PRPatrol/worktrees/org/repo/pr-1")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appending(path: ".claude/rules/sub"), withIntermediateDirectories: true)
        try Data("personal\n".utf8).write(to: home.appending(path: ".claude/CLAUDE.md"))
        try Data("rule\n".utf8).write(to: home.appending(path: ".claude/rules/sub/a.md"))
        try Data("not markdown\n".utf8).write(to: home.appending(path: ".claude/rules/notes.txt"))
        try Data("above\n".utf8).write(to: temporary.path("PRPatrol/CLAUDE.md"))
        try FileManager.default.createSymbolicLink(
            at: temporary.path("PRPatrol/worktrees/CLAUDE.local.md"), withDestinationURL: home.appending(path: ".claude/CLAUDE.md")
        )

        let files = ExpectedInstructionFiles.scan(agent: .claude, worktree: worktree, home: home)
        let byPath = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let personal = try #require(byPath[home.appending(path: ".claude/CLAUDE.md").standardizedFileURL.path])
        #expect(personal.scope == .user)
        #expect(personal.sha256 == SHA256.hash(data: Data("personal\n".utf8)).map { String(format: "%02x", $0) }.joined())
        #expect(personal.size == 9)
        #expect(byPath[home.appending(path: ".claude/rules/sub/a.md").standardizedFileURL.path]?.scope == .user)
        #expect(!byPath.keys.contains { $0.hasSuffix("notes.txt") })
        #expect(byPath[temporary.path("PRPatrol/CLAUDE.md").standardizedFileURL.path]?.scope == .parentFolder)
        let link = try #require(byPath[temporary.path("PRPatrol/worktrees/CLAUDE.local.md").standardizedFileURL.path])
        #expect(link.isLink)
        #expect(link.sha256 == nil)
        // A record of this can't hold what the files say.
        let encoded = String(decoding: try JSONEncoder().encode(files), as: UTF8.self)
        #expect(!encoded.contains("personal"))
        #expect(!encoded.contains("above"))
    }

    @Test func otherAgentsDoNotLookInParentFoldersAboveTheRepository() throws {
        let temporary = try TemporaryDirectory()
        let worktree = temporary.path("PRPatrol/worktrees/org/repo/pr-1")
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try Data("above\n".utf8).write(to: temporary.path("PRPatrol/CLAUDE.md"))
        for agent in [AgentKind.cursor, .copilot] {
            let files = ExpectedInstructionFiles.scan(agent: agent, worktree: worktree, home: temporary.path("home"))
            #expect(!files.contains { $0.scope == .parentFolder }, "\(agent)")
        }
    }
}

@Suite struct BriefingTests {
    private func record(_ remote: FakeRemote, prepared: PreparedWorktree, config: Config) -> PRRecord {
        var pr = PRRecord(
            ref: PRRef(repo: remote.repo, number: 1),
            summary: PullRequestSummary(number: 1, title: "t", author: "a", headOid: prepared.fetched.headSha, baseRefName: "main", baseOid: prepared.fetched.baseSha),
            eligibility: Eligibility(isMine: false, exclusion: nil)
        )
        pr.headSha = prepared.fetched.headSha
        return pr
    }

    @Test func showsThePromptTheLaunchLineAndTheInheritedFilesBeforeAnythingRuns() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["CLAUDE.md": "base\n", "app/AGENTS.md": "nested\n", "src/a.swift": "a\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["CLAUDE.md": "hostile\n", ".claude/settings.json": "{}\n"])
        let prepared = try await remote.prepare(1)
        var config = Config()
        config.agents.defaultAgent = .claude
        config.agents.claude.extraArgs = ["--verbose"]
        let harness = Harness(id: "deep", name: "Deep review", body: "Review it.")
        let settings = SettingsResolver.resolve(config: config)
        let briefing = await BriefingBuilder.make(
            pr: record(remote, prepared: prepared, config: config), harness: harness, settings: settings, config: config,
            paths: remote.paths, mirrors: remote.mirrors, home: URL(filePath: "/nonexistent")
        )
        #expect(briefing.analysis != nil, "\(briefing.unavailable ?? "")")
        #expect(briefing.prompt.contains("Review it."))
        #expect(briefing.prompt.contains(prepared.fetched.headSha))
        #expect(briefing.prompt.contains(remote.paths.worktree(for: PRRef(repo: remote.repo, number: 1)).path))
        #expect(briefing.launch.executable == "claude")
        #expect(briefing.launch.arguments.first == PromptRenderer.initialPrompt)
        #expect(briefing.launch.arguments.contains("--dangerously-skip-permissions"))
        #expect(briefing.launch.arguments.last == "--verbose")
        #expect(briefing.launch.deniedCommands == config.agents.permissions.deniedCommands)
        #expect(briefing.summary == "Deep review + contract v\(PromptRenderer.contractVersion) · 2 inherited files (2 read by claude) · PR changes agent files")
        // The worktree is what the briefing described.
        #expect(briefing.analysis?.files == prepared.sanitizer)
    }

    @Test func saysWhetherTheChangeSinceTheLastReviewAndWaitingRepliesAreGiven() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a": "1\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["a": "2\n"])
        let prepared = try await remote.prepare(1)
        let config = Config()
        let harness = Harness(id: "h", name: "H", body: "x")
        func briefing(reviewed: String?, waiting: Int) async -> ReviewBriefing {
            var pr = record(remote, prepared: prepared, config: config)
            pr.lastReviewedSha = reviewed
            return await BriefingBuilder.make(
                pr: pr, harness: harness, settings: SettingsResolver.resolve(config: config), config: config,
                paths: remote.paths, mirrors: remote.mirrors, waitingReplies: waiting, home: URL(filePath: "/nonexistent")
            )
        }

        let plain = await briefing(reviewed: nil, waiting: 0)
        #expect(!plain.summary.contains("since your review") && !plain.summary.contains("to answer"))
        #expect(!plain.prompt.contains(PromptRenderer.sinceReviewSection) && !plain.prompt.contains(PromptRenderer.answersSection))
        // The head hasn't moved since: nothing to give.
        #expect(await briefing(reviewed: prepared.fetched.headSha, waiting: 0).sinceReview == nil)

        let earlier = String(repeating: "c", count: 40)
        let moved = await briefing(reviewed: earlier, waiting: 2)
        #expect(moved.sinceReview == earlier)
        #expect(moved.summary.contains("change since your review at ccccccc given"))
        #expect(moved.summary.hasSuffix("2 replies to answer"))
        #expect(moved.prompt.contains(PromptRenderer.sinceReviewSection) && moved.prompt.contains(PromptRenderer.answersSection))
        #expect(await briefing(reviewed: nil, waiting: 1).summary.hasSuffix("1 reply to answer"))
    }

    @Test func saysSoWhenThePRHasNotBeenFetchedYet() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a": "1\n"])
        try await remote.commit("base")
        let pr = PRRecord(
            ref: PRRef(repo: remote.repo, number: 1),
            summary: PullRequestSummary(number: 1, title: "t", author: "a", headOid: String(repeating: "a", count: 40), baseRefName: "main", baseOid: String(repeating: "b", count: 40)),
            eligibility: Eligibility(isMine: false, exclusion: nil)
        )
        let config = Config()
        let briefing = await BriefingBuilder.make(
            pr: pr, harness: Harness(id: "h", name: "H", body: "x"), settings: SettingsResolver.resolve(config: config),
            config: config, paths: remote.paths, mirrors: remote.mirrors, home: URL(filePath: "/nonexistent")
        )
        #expect(briefing.analysis == nil)
        #expect(briefing.unavailable != nil)
        #expect(briefing.summary.contains("not fetched yet"))
    }
}
