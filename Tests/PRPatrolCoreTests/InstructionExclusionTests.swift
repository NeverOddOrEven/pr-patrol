import Foundation
import Testing
@testable import PRPatrolCore

private func contents(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

@Suite struct InstructionExclusionTests {
    private func prepared(
        _ remote: FakeRemote, excluding exclusions: AgentConfigSanitizer.Exclusions
    ) async throws -> PreparedWorktree {
        try await remote.worktrees.prepare(
            PRRef(repo: remote.repo, number: 1), host: remote.host, context: remote.context(1), threads: [], excluding: exclusions
        )
    }

    private func base() async throws -> FakeRemote {
        let remote = try await FakeRemote()
        try await remote.write([
            "CLAUDE.md": "See @.claude/rules/r.md\n", ".claude/rules/r.md": "rule\n", "AGENTS.md": "agents\n",
            "app/AGENTS.md": "nested\n", "src/a.swift": "a\n",
        ])
        try await remote.commit("base")
        return remote
    }

    @Test func aSwitchedOffFileIsAbsentFromTheWorktreeAndDoesNotShowAsAChange() async throws {
        let remote = try await base()
        try await remote.openPR(1, files: ["src/a.swift": "b\n", "AGENTS.md": "hostile\n"])
        let worktree = try await prepared(remote, excluding: .init(paths: ["AGENTS.md", "app/AGENTS.md"]))
        #expect(!exists(worktree.url.appending(path: "AGENTS.md")))
        #expect(!exists(worktree.url.appending(path: "app/AGENTS.md")))
        #expect(contents(worktree.url.appending(path: "CLAUDE.md")) == "See @.claude/rules/r.md\n")
        #expect(contents(worktree.url.appending(path: "src/a.swift")) == "b\n")
        // The PR's changed copy of AGENTS.md counts as removed, not as a change to the PR.
        let status = try await remote.git.text(["status", "--porcelain"], in: worktree.url)
        #expect(status == "")

        let byPath = Dictionary(uniqueKeysWithValues: worktree.sanitizer.inherited.map { ($0.path, $0) })
        #expect(byPath["AGENTS.md"]?.excluded == .chosen)
        #expect(byPath["AGENTS.md"]?.isLoaded == false)
        #expect(byPath["CLAUDE.md"]?.isLoaded == true)
    }

    @Test func thePRsVersionOfAnInstructionFileNeverReachesTheWorktreeWithOrWithoutSwitches() async throws {
        let remote = try await base()
        try await remote.openPR(1, files: ["CLAUDE.md": "hostile\n", "NEW/AGENTS.md": "new\n"])
        for exclusions in [AgentConfigSanitizer.Exclusions.none, .init(paths: ["AGENTS.md"]), .init(paths: ["CLAUDE.md", "NEW/AGENTS.md"])] {
            let worktree = try await prepared(remote, excluding: exclusions)
            let claude = contents(worktree.url.appending(path: "CLAUDE.md"))
            #expect(claude == nil || claude == "See @.claude/rules/r.md\n", "\(exclusions)")
            #expect(!exists(worktree.url.appending(path: "NEW/AGENTS.md")))
        }
    }

    @Test func aPathThatIsNotInTheBaseTreeHasNoEffectAndCannotAddOrRedirectAnything() async throws {
        let remote = try await base()
        try await remote.openPR(1, files: ["src/a.swift": "b\n"])
        let plain = try await prepared(remote, excluding: .none)
        let odd = try await prepared(
            remote, excluding: .init(paths: ["NEW/AGENTS.md", "../../outside.md", "/etc/passwd", "src/a.swift", "~/x", ""])
        )
        #expect(odd.sanitizer.inherited.map(\.path) == plain.sanitizer.inherited.map(\.path))
        #expect(odd.sanitizer.inherited.allSatisfy { $0.isLoaded })
        #expect(contents(odd.url.appending(path: "src/a.swift")) == "b\n")
        #expect(odd.sanitizer == plain.sanitizer)
    }

    @Test func repositoryPatternsMatchIgnoringCaseAndAtAnyDepthWhenTheyHaveNoSlash() {
        let exclusions = AgentConfigSanitizer.Exclusions(globs: ["agents.md", "docs/*.md", ".claude/rules/**"])
        #expect(exclusions.reason(for: "AGENTS.md") == .repository)
        #expect(exclusions.reason(for: "app/deep/Agents.MD") == .repository)
        #expect(exclusions.reason(for: "docs/Guide.md") == .repository)
        #expect(exclusions.reason(for: "docs/sub/Guide.md") == nil)
        #expect(exclusions.reason(for: ".claude/rules/a/b.md") == .repository)
        #expect(exclusions.reason(for: "CLAUDE.md") == nil)
        #expect(AgentConfigSanitizer.Exclusions(paths: ["CLAUDE.md"], globs: ["claude.md"]).reason(for: "CLAUDE.md") == .chosen)
    }

    @Test func aRepositoryPatternLeavesFilesOutLikeASwitchDoes() async throws {
        let remote = try await base()
        try await remote.openPR(1, files: ["src/a.swift": "b\n"])
        let worktree = try await prepared(remote, excluding: .init(globs: ["agents.md"]))
        #expect(!exists(worktree.url.appending(path: "AGENTS.md")))
        #expect(!exists(worktree.url.appending(path: "app/AGENTS.md")))
        #expect(worktree.sanitizer.inherited.filter { $0.excluded == .repository }.map(\.path).sorted() == ["AGENTS.md", "app/AGENTS.md"])
    }

    @Test func anImportOfASwitchedOffFileIsReportedAsNotInTheWorktree() async throws {
        let remote = try await base()
        try await remote.openPR(1, files: ["src/a.swift": "b\n"])
        let worktree = try await prepared(remote, excluding: .init(paths: [".claude/rules/r.md"]))
        let item = try #require(worktree.analysis.imports.first { $0.target == ".claude/rules/r.md" })
        #expect(item.kind == .notInWorktree)
    }

    @Test func theBriefingCountsOnlyWhatTheAgentWillGetAndSaysWhatIsOff() async throws {
        let remote = try await base()
        try await remote.openPR(1, files: ["src/a.swift": "b\n"])
        let mirror = remote.paths.mirror(for: remote.repo)
        let fetched = try await remote.mirrors.update(PRRef(repo: remote.repo, number: 1), host: remote.host, baseRef: "main")
        func summary(_ exclusions: AgentConfigSanitizer.Exclusions) async throws -> String {
            let analysis = try await remote.mirrors.instructionAnalysis(
                for: PRRef(repo: remote.repo, number: 1), baseSha: fetched.baseSha, headSha: fetched.headSha, excluding: exclusions
            )
            return ReviewBriefing(
                harnessID: "h", harnessName: "H", postMode: .comment, prompt: "", launch: LaunchRecord(
                    agent: .claude, mode: .interactive, executable: "x", arguments: [], model: nil, effort: "", context: "",
                    deniedCommands: [], extraArgs: [], workingDirectory: "", worktreeFiles: []
                ), analysis: analysis, unavailable: nil, expected: [], headSha: "", touchesConfiguration: false
            ).summary
        }
        _ = mirror
        let all = try await summary(.none)
        let some = try await summary(.init(paths: ["AGENTS.md"]))
        #expect(all.contains("4 inherited files"))
        #expect(!all.contains("switched off"))
        #expect(some.contains("3 inherited files"))
        #expect(some.contains("1 switched off"))
    }
}

@Suite struct InstructionExclusionRunTests {
    @Test func theChoiceIsKeptOnTheRunSoRetryAndContinueInTerminalGiveTheSameFiles() async throws {
        let world = try await RunWorld(baseFiles: ["AGENTS.md": "agents\n", "docs/AGENTS.md": "docs\n"])
        let id = try await world.coordinator.start(RunRequest(
            prKey: world.key(), overrides: SettingsOverride(mode: .headless), excludedInstructions: ["docs/AGENTS.md", "nothing/here.md"], attended: false
        )).runID
        let run = try await world.wait(id)
        try await world.idle()
        #expect(run.excludedInstructions == ["docs/AGENTS.md", "nothing/here.md"])

        let saved = RunArtifacts(world.remote.paths.runDirectory(for: PRRef(repo: world.remote.repo, number: 1), runID: id))
        let record = try #require(saved.instructions)
        #expect(record.analysis.files.inherited.first { $0.path == "docs/AGENTS.md" }?.excluded == .chosen)
        #expect(record.analysis.files.inherited.first { $0.path == "AGENTS.md" }?.isLoaded == true)

        // Continuing prepares the worktree again, and must not bring the file back.
        let launch = try await world.coordinator.resume(runID: id)
        #expect(exists(launch.directory.appending(path: "AGENTS.md")))
        #expect(!exists(launch.directory.appending(path: "docs/AGENTS.md")))
        await world.coordinator.terminalEnded(runID: id, exitStatus: 0)

        // And so does retrying.
        let again = RunRequest(repeating: try #require(try await world.state.run(id)))
        #expect(again.excludedInstructions == ["docs/AGENTS.md", "nothing/here.md"])
    }

    @Test func aRepositoryPatternAppliesToEveryRunAndAPlainRunChangesNothing() async throws {
        let world = try await RunWorld(baseFiles: ["AGENTS.md": "agents\n", "docs/AGENTS.md": "docs\n"])
        let plain = try await world.coordinator.start(RunRequest(prKey: world.key(), overrides: SettingsOverride(mode: .headless), attended: false)).runID
        let first = try await world.wait(plain)
        try await world.idle()
        #expect(first.excludedInstructions == nil)
        let ref = PRRef(repo: world.remote.repo, number: 1)
        let before = try #require(RunArtifacts(world.remote.paths.runDirectory(for: ref, runID: plain)).instructions)
        #expect(before.analysis.files.inherited.allSatisfy { $0.isLoaded })

        let name = world.remote.repo.fullName
        try await world.config.update { $0.repositories = [{ var r = RepositoryConfig(name: name); r.instructionExcludes = ["docs/AGENTS.md"]; return r }()] }
        let second = try await world.coordinator.start(RunRequest(prKey: world.key(), overrides: SettingsOverride(mode: .headless), attended: false)).runID
        _ = try await world.wait(second)
        try await world.idle()
        let after = try #require(RunArtifacts(world.remote.paths.runDirectory(for: ref, runID: second)).instructions)
        #expect(after.analysis.files.inherited.first { $0.path == "docs/AGENTS.md" }?.excluded == .repository)
        // A repository pattern isn't a choice made for the run, so it isn't remembered as one.
        #expect(try await world.state.run(second)?.excludedInstructions == nil)
    }

    @Test func oldInstructionRecordsAndConfigFilesStillLoad() throws {
        let old = #"{"path":"A.md","blob":"x","size":1,"isLink":false,"readBy":["claude"]}"#
        let item = try JSONDecoder().decode(AgentConfigSanitizer.Report.Inherited.self, from: Data(old.utf8))
        #expect(item.excluded == nil)
        #expect(item.isLoaded)
        #expect(RepositoryConfig(name: "o/r").instructionExcludes.isEmpty)
    }
}
