import Testing
@testable import PRPatrolCore

@Suite struct AgentInstructionFilesTests {
    @Test(arguments: AgentKind.allCases)
    func everyFileAnAgentReadsIsOneThePRCannotChange(agent: AgentKind) {
        for entry in AgentInstructionFiles.sources(for: agent).repository {
            // Instruction files come from the base branch; anything else the sanitizer knows about is removed.
            // Nothing an agent reads may be left alone, or a PR's version would reach it.
            let kind = AgentConfigSanitizer.classify(entry.example)
            #expect(kind != nil, "\(agent): \(entry.pattern) (\(entry.example)) is not covered by the sanitizer")
        }
    }

    @Test(arguments: AgentKind.allCases)
    func theFilesTheTableCallInstructionsAreKeptFromTheBase(agent: AgentKind) {
        // The fidelity gap is only ever in one direction: a file may be dropped, never taken from the PR.
        let dropped: Set<String> = [".claude/AGENTS.md", "CLAUDE.local.md"]
        for entry in AgentInstructionFiles.sources(for: agent).repository where !dropped.contains(entry.example) {
            #expect(AgentConfigSanitizer.classify(entry.example) == .instructions, "\(agent): \(entry.example)")
        }
    }

    @Test func claudeAndCopilotReadImportsAndTheNewCursorCLIDoesNot() {
        #expect(AgentInstructionFiles.sources(for: .claude).imports?.marker == "@")
        #expect(AgentInstructionFiles.sources(for: .copilot).imports?.inFiles?.contains("GEMINI.md") == false)
        #expect(AgentInstructionFiles.sources(for: .cursor).imports == nil)
    }

    @Test func onlyClaudeReadsParentFoldersAboveTheRepository() {
        #expect(AgentInstructionFiles.sources(for: .claude).parents == .toFilesystemRoot)
        #expect(AgentInstructionFiles.sources(for: .cursor).parents == .toGitRoot)
        #expect(AgentInstructionFiles.sources(for: .copilot).parents == .toGitRoot)
    }

    @Test func nothingTheTableNamesNeedsATokenOrAPRStringToLocate() {
        for sources in AgentInstructionFiles.all {
            for path in sources.userLevel { #expect(path.hasPrefix("~/") || path.hasPrefix("/"), "\(path)") }
        }
    }
}
