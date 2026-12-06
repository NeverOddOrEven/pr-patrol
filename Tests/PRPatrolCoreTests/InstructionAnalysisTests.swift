import Foundation
import Testing
@testable import PRPatrolCore

@Suite struct ImportScannerTests {
    @Test func findsImportsAndSkipsCodeAndMentions() {
        let text = """
        See @docs/style.md and (@other/file.md).
        Email a@b.com or ping @alice, but `@in-a-span.md` is code.
        ```
        @in-a-fence.md
        ```
        Path with spaces: @my\\ docs/notes.md.
        ~~~
        @also-fenced.md
        ~~~
        @~/.claude/personal.md and @/etc/hosts
        """
        #expect(ImportScanner.targets(in: text) == [
            "docs/style.md", "other/file.md", "alice", "my docs/notes.md", "~/.claude/personal.md", "/etc/hosts",
        ])
    }

    @Test func aMentionIsOnlyAnImportIfItNamesAFile() {
        let entry = AgentConfigSanitizer.Entry(mode: "100644", object: "x", path: "docs/style.md", size: 1)
        func kind(_ target: String) -> InstructionAnalysis.ImportTarget? {
            InstructionAnalysis.resolve(
                target, from: "CLAUDE.md", kept: ["CLAUDE.md", ".claude/rules/r.md"], headByPath: ["docs/style.md": entry],
                basePaths: ["docs/style.md", "gone.md"], changedPaths: ["docs/style.md"]
            )?.kind
        }
        #expect(kind("alice") == nil)
        #expect(kind("docs/style.md") == .ordinaryFile)
        #expect(kind("./docs/../docs/style.md") == .ordinaryFile)
        #expect(kind("gone.md") == .notInWorktree)
        #expect(kind(".claude/rules/r.md") == .keptInstruction)
        #expect(kind(".claude/settings.json") == .removedConfiguration)
        #expect(kind("../elsewhere.md") == .outsideRepository)
        #expect(kind("~/x.md") == .outsideRepository)
        #expect(kind("/etc/hosts") == .outsideRepository)
    }

    @Test func importsAreResolvedFromTheImportingFilesFolder() {
        let entry = AgentConfigSanitizer.Entry(mode: "100644", object: "x", path: "app/docs/a.md", size: 1)
        let resolved = InstructionAnalysis.resolve(
            "docs/a.md", from: "app/CLAUDE.md", kept: ["app/CLAUDE.md"], headByPath: ["app/docs/a.md": entry],
            basePaths: [], changedPaths: []
        )
        #expect(resolved?.path == "app/docs/a.md")
        #expect(resolved?.changed == false)
    }
}

@Suite struct InstructionAnalysisTests {
    @Test func reportsWhatThePRDoesToAgentConfigurationAndWhereImportsLead() async throws {
        let remote = try await FakeRemote()
        try await remote.write([
            "CLAUDE.md": "Follow @docs/style.md and @.claude/rules/r.md and @~/secret.md and @docs/more.md.\n",
            ".claude/rules/r.md": "rule\n", "docs/style.md": "base style\n", "docs/more.md": "more\n",
            "AGENTS.md": "agents\n", "src/a.swift": "a\n",
        ])
        try await remote.commit("base")
        try await remote.openPR(1, files: [
            "CLAUDE.md": "hostile\n", "docs/style.md": "hostile style\n", ".claude/settings.json": "{}\n",
            ".mcp.json": "{}\n", "AGENTS.md": "hostile\n", "NEW/AGENTS.md": "new\n", "src/a.swift": "b\n",
        ])
        let prepared = try await remote.prepare(1)
        let mirror = remote.paths.mirror(for: remote.repo)
        let analysis = try await InstructionAnalysis.analyze(
            git: remote.git, gitDirectory: mirror, headSha: prepared.fetched.headSha, baseSha: prepared.fetched.baseSha,
            mergeBase: prepared.fetched.mergeBase
        )

        // Instruction files the PR changes: the base version is what the worktree gets.
        let instructions = Dictionary(uniqueKeysWithValues: analysis.changedInstructions.map { ($0.path, $0) })
        #expect(Set(instructions.keys) == ["CLAUDE.md", "AGENTS.md", "NEW/AGENTS.md"])
        #expect(instructions["CLAUDE.md"]?.change == .modified)
        #expect(instructions["CLAUDE.md"]?.inBase == true)
        #expect(instructions["NEW/AGENTS.md"]?.change == .added)
        #expect(instructions["NEW/AGENTS.md"]?.inBase == false)
        // Everything else is removed.
        #expect(Set(analysis.removedConfiguration.map(\.path)) == [".claude/settings.json", ".mcp.json"])

        // The inherited files are the base branch's, with who reads them.
        let inherited = Dictionary(uniqueKeysWithValues: analysis.files.inherited.map { ($0.path, $0) })
        #expect(Set(inherited.keys) == ["CLAUDE.md", "AGENTS.md", ".claude/rules/r.md"])
        #expect(inherited["CLAUDE.md"]?.readBy.contains(.claude) == true)
        #expect(inherited["CLAUDE.md"]?.size == "Follow @docs/style.md and @.claude/rules/r.md and @~/secret.md and @docs/more.md.\n".utf8.count)
        #expect(analysis.files.removed.contains(".mcp.json"))

        // Imports are read from the base file and judged against the PR.
        let byTarget = Dictionary(uniqueKeysWithValues: analysis.imports.map { ($0.target, $0) })
        #expect(byTarget["docs/style.md"]?.kind == .ordinaryFile)
        #expect(byTarget["docs/style.md"]?.changedByPR == true)
        #expect(byTarget["docs/more.md"]?.changedByPR == false)
        #expect(byTarget[".claude/rules/r.md"]?.kind == .keptInstruction)
        #expect(byTarget["~/secret.md"]?.kind == .outsideRepository)
        #expect(Set(analysis.riskyImports.map(\.target)) == ["docs/style.md", "~/secret.md"])
        #expect(byTarget["docs/style.md"]?.agents == [.claude, .copilot])
    }

    @Test func theBriefingMatchesWhatPreparingTheWorktreeDid() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["CLAUDE.md": "base\n", "app/AGENTS.md": "nested\n", ".cursor/rules/r.mdc": "r\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["CLAUDE.md": "hostile\n", ".claude/settings.json": "{}\n"])
        let prepared = try await remote.prepare(1)
        let mirror = remote.paths.mirror(for: remote.repo)
        let before = try await AgentConfigSanitizer.report(
            git: remote.git, gitDirectory: mirror, headSha: prepared.fetched.headSha, baseSha: prepared.fetched.baseSha
        )
        #expect(prepared.sanitizer == before)
        for file in before.inherited where file.skipped == nil {
            let written = try? String(contentsOf: prepared.url.appending(path: file.path), encoding: .utf8)
            #expect(written != nil, "\(file.path) should be in the worktree")
        }
        for path in before.removed where !before.inherited.contains(where: { $0.path == path }) {
            #expect(!FileManager.default.fileExists(atPath: prepared.url.appending(path: path).path), "\(path) should be gone")
        }
    }

    @Test func aFileTooLargeOrALinkOutOfTheTreeIsReportedAsSkippedNotLoaded() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["CLAUDE.md": String(repeating: "x", count: 2_000_001), "ok/AGENTS.md": "fine\n"])
        try remote.link("ESC/CLAUDE.md", to: "../../outside.md")
        try await remote.commit("base")
        try await remote.openPR(1, files: ["a": "1\n"])
        let prepared = try await remote.prepare(1)
        let report = prepared.sanitizer
        let byPath = Dictionary(uniqueKeysWithValues: report.inherited.map { ($0.path, $0) })
        #expect(byPath["CLAUDE.md"]?.skipped == .tooLarge)
        #expect(byPath["ESC/CLAUDE.md"]?.skipped == .brokenLink)
        #expect(byPath["ok/AGENTS.md"]?.skipped == nil)
        #expect(!FileManager.default.fileExists(atPath: prepared.url.appending(path: "CLAUDE.md").path))
    }
}
