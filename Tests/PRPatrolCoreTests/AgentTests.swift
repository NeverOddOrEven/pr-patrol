import Foundation
import Testing
@testable import PRPatrolCore

private let denied = ["gh", "git push"]

private func request(_ mode: SessionMode, model: String? = "m", effort: String = "high", context: String = "default", session: String? = "S") -> LaunchRequest {
    LaunchRequest(
        mode: mode, worktree: "/w", prompt: "go", model: model, effort: effort, context: context,
        deniedCommands: denied, extraArgs: ["--extra"], sessionID: session
    )
}

@Suite struct AdapterTests {
    @Test func claudeInteractivePutsThePromptFirstAndExtrasLast() throws {
        #expect(try ClaudeAdapter().arguments(request(.interactive)) == [
            "go", "--session-id", "S", "--model", "m", "--effort", "high", "--dangerously-skip-permissions",
            "--disallowedTools", "Bash(gh:*)", "Bash(git push:*)", "--extra",
        ])
    }

    @Test func claudeHeadlessAndResume() throws {
        #expect(try ClaudeAdapter().arguments(request(.headless, model: nil, effort: "default")) == [
            "go", "-p", "--output-format", "stream-json", "--verbose", "--session-id", "S",
            "--dangerously-skip-permissions", "--disallowedTools", "Bash(gh:*)", "Bash(git push:*)", "--extra",
        ])
        let resume = try ClaudeAdapter().resumeArguments(sessionID: "OLD", request(.interactive))
        #expect(resume.prefix(2) == ["--resume", "OLD"])
        #expect(!resume.contains("go"))
        #expect(!resume.contains("--session-id"))
    }

    @Test func claudeContextIsAModelSuffix() throws {
        let adapter = ClaudeAdapter()
        #expect(try adapter.composeModel("opus", effort: "high", context: "1m", config: AgentConfig(), available: []) == "opus[1m]")
        #expect(try adapter.composeModel(nil, effort: "high", context: "default", config: AgentConfig(), available: []) == nil)
        #expect(throws: AgentError.self) { try adapter.composeModel(nil, effort: "high", context: "1m", config: AgentConfig(), available: []) }
        #expect(throws: AgentError.self) { try adapter.composeModel("opus", effort: "high", context: "huge", config: AgentConfig(), available: []) }
    }

    @Test func cursorArguments() throws {
        #expect(try CursorAdapter().arguments(request(.interactive, session: nil)) == ["--force", "--model", "m", "--extra", "go"])
        #expect(try CursorAdapter().arguments(request(.headless, session: nil)) == [
            "-p", "--output-format", "stream-json", "--workspace", "/w", "--trust", "--force", "--model", "m", "--extra", "go",
        ])
        #expect(try CursorAdapter().resumeArguments(sessionID: "OLD", request(.interactive)) == ["--resume", "OLD", "--force", "--model", "m", "--extra"])
    }

    @Test func cursorDeniesThroughAProjectFile() throws {
        let file = try #require(try CursorAdapter().worktreeFiles(deniedCommands: denied)[".cursor/cli.json"])
        let json = try #require(try JSONSerialization.jsonObject(with: file) as? [String: [String: [String]]])
        #expect(json["permissions"]?["deny"] == ["Shell(gh)", "Shell(git push)"])
    }

    @Test func cursorComposesSlugsAndBlocksUnlistedOnes() throws {
        var config = AgentConfig()
        config.modelSlugs = [ModelSlug(model: "big", effort: "high", slug: "big-thinking-high")]
        let adapter = CursorAdapter()
        let listed = ["big-thinking-high", "small"]
        #expect(try adapter.composeModel("big", effort: "high", context: "default", config: config, available: listed) == "big-thinking-high")
        #expect(try adapter.composeModel("small", effort: "high", context: "default", config: config, available: listed) == "small")
        #expect(try adapter.composeModel(nil, effort: "high", context: "default", config: config, available: listed) == nil)
        #expect(throws: AgentError.self) { try adapter.composeModel("big", effort: "low", context: "default", config: config, available: listed) }
        // Without a list there is nothing to check against.
        #expect(try adapter.composeModel("big", effort: "low", context: "default", config: config, available: []) == "big")
    }

    @Test func cursorIdentity() {
        let adapter = CursorAdapter()
        #expect(adapter.identityProblem(name: "cursor-agent", version: "2025.10.28-abc", about: "") == nil)
        #expect(adapter.identityProblem(name: "agent", version: "2025.10.28", about: "Cursor CLI") == nil)
        #expect(adapter.identityProblem(name: "agent", version: "3.1", about: "Some other agent")?.contains("doesn't identify") == true)
        #expect(adapter.identityProblem(name: "cursor-agent", version: "2.0.4", about: "")?.contains("Grok Build") == true)
        #expect(adapter.identityProblem(name: "agent", version: "grok 2.0.4", about: "")?.contains("Grok Build") == true)
    }

    @Test func copilotArguments() throws {
        #expect(try CopilotAdapter().arguments(request(.interactive, context: "long_context")) == [
            "--allow-all-tools", "--deny-tool", "shell(gh:*)", "--deny-tool", "shell(git push)", "--model", "m",
            "--effort", "high", "--context", "long_context", "--session-id", "S", "--extra", "-i", "go",
        ])
        let headless = try CopilotAdapter().arguments(request(.headless))
        #expect(headless.suffix(2) == ["-p", "go"])
        #expect(headless.contains("--no-ask-user"))
        #expect(headless.contains("json"))
        #expect(try CopilotAdapter().resumeArguments(sessionID: "OLD", request(.interactive)).first == "--resume=OLD")
    }

    @Test(arguments: AgentKind.allCases)
    func valuesThatLookLikeFlagsAreRefused(kind: AgentKind) {
        #expect(throws: AgentError.self) {
            try AgentAdapters.adapter(for: kind).arguments(request(.interactive, model: "--yolo"))
        }
    }

    @Test func readsTheStream() {
        var outcome = HeadlessOutcome()
        let lines = [
            #"{"type":"system","subtype":"init","session_id":"abc","model":"m-1"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"ls"}}]}}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":"bye","session_id":"abc","permission_denials":[{}]}"#,
        ]
        let shown = lines.compactMap { ClaudeAdapter().consume(Data($0.utf8), into: &outcome) }
        #expect(shown == ["Session started with m-1", "▸ Bash: ls", "Finished"])
        #expect(outcome == {
            var expected = HeadlessOutcome()
            expected.sessionID = "abc"
            expected.modelReported = "m-1"
            expected.finalMessage = "bye"
            expected.deniedCount = 1
            return expected
        }())
        var failed = HeadlessOutcome()
        _ = ClaudeAdapter().consume(Data(#"{"type":"result","subtype":"success","is_error":true,"result":"no such model"}"#.utf8), into: &failed)
        #expect(failed.errorMessage == "no such model")
    }

    @Test func copilotFindsTheBlockWhereverItIs() {
        var outcome = HeadlessOutcome()
        _ = CopilotAdapter().consume(Data(#"{"type":"x","data":{"sessionId":"s1","content":"```prpatrol-findings\n{}\n```"}}"#.utf8), into: &outcome)
        #expect(outcome.sessionID == "s1")
        #expect(outcome.finalMessage.flatMap(FindingsParser.fencedBlock) == "{}")
    }

    @Test func parsesCursorModelLists() {
        let output = "Available models\n\n  auto - Auto\n  gpt-5 - GPT 5\n  sonnet-4.5-thinking (current)\nTip: use --model\n"
        #expect(CursorAdapter().models(fromList: output) == ["auto", "gpt-5", "sonnet-4.5-thinking"])
    }

    @Test func explainsDisabledHeadlessMode() {
        #expect(CursorAdapter().explain(errorOutput: "Headless mode has been disabled by your team admin")?.contains("interactive") == true)
        #expect(CursorAdapter().explain(errorOutput: "network error") == nil)
    }

    @Test func agentEnvironmentCarriesNoTokens() {
        let environment = AgentEnvironment.make(
            base: ["PATH": "/bin", "GH_TOKEN": "a", "GITHUB_TOKEN": "b", "GH_ENTERPRISE_TOKEN": "c",
                   "HOMEBREW_KEY": "xx-secret-token-xx", "CLAUDECODE": "1", "ANTHROPIC_API_KEY": "keep"],
            secrets: ["secret-token"], terminal: true
        )
        #expect(environment["PATH"] == "/bin")
        #expect(environment["ANTHROPIC_API_KEY"] == "keep")
        #expect(environment["TERM"] == "xterm-256color")
        for removed in ["GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "HOMEBREW_KEY", "CLAUDECODE"] {
            #expect(environment[removed] == nil, "\(removed)")
        }
    }

    @Test func theSpecDefaultsDenyPushing() {
        #expect(Config().agents.deniedCommands.contains("git push"))
    }
}

@Suite struct NoWriteBackTests {
    /// PR Patrol never commits or pushes (SPEC §1): no source passes git either verb.
    @Test func noSourceAsksGitToCommitOrPush() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources").standardizedFileURL
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var checked = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            checked += 1
            #expect(text.firstMatch(of: /"(push|commit|send-pack|receive-pack)"/) == nil, "\(file.lastPathComponent)")
        }
        #expect(checked > 30)
    }
}

@Suite struct TranscriptTests {
    @Test func aBreakInsideAHeaderIsNotUsed() throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.path("t.log")
        let writer = try TranscriptWriter(file, redactor: Redactor())
        // No line end, and the last space before the cut is the one ahead of the value.
        let tail = #"\r\n"# + String(repeating: "y", count: 480)
        writer.append(Data("start Authorization: Bearer \(String(repeating: "A", count: 40))\(tail)".utf8))
        writer.close()
        #expect(try String(contentsOf: file, encoding: .utf8) == "start Authorization: Bearer [redacted]\(tail)")
    }


    @Test func aValueStillArrivingIsNotJudgedByHalf() throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.path("t.log")
        let writer = try TranscriptWriter(file, redactor: Redactor())
        let filler = String(repeating: "line\n", count: 200)
        writer.append(Data("\(filler)Authorization: Bearer AAAAAAAAAAAAAAAAAAAA".utf8))
        writer.append(Data("BBBBBBBBBBBBBBBBBBBB\n\(filler)".utf8))
        writer.close()
        #expect(try String(contentsOf: file, encoding: .utf8) == "\(filler)Authorization: Bearer [redacted]\n\(filler)")
    }


    @Test func redactsTokensSplitAcrossChunks() throws {
        let temporary = try TemporaryDirectory()
        let file = temporary.path("t.log")
        var redactor = Redactor()
        redactor.register(secret: "0123456789abcdef0123456789abcdef01234567")
        let writer = try TranscriptWriter(file, redactor: redactor)
        let filler = String(repeating: "é-", count: 700)
        writer.append(Data("\(filler)ghp_ABCDEFGHIJ".utf8))
        writer.append(Data("KLMNOPQRSTUVWXYZ0123 0123456789abcdef".utf8))
        writer.append(Data("0123456789abcdef01234567 end\(filler)".utf8))
        writer.close()
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text == "\(filler)[redacted] [redacted] end\(filler)")
    }
}
