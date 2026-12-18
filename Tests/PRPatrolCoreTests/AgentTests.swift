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
            "--settings", #"{"env":{"CLAUDE_CODE_EFFORT_LEVEL":"high"}}"#,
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
        #expect(try adapter.composeModel(nil, effort: "high", context: "default", config: AgentConfig(), available: []) == "default")
        #expect(throws: AgentError.self) { try adapter.composeModel(nil, effort: "high", context: "1m", config: AgentConfig(), available: []) }
        #expect(throws: AgentError.self) { try adapter.composeModel("default", effort: "high", context: "1m", config: AgentConfig(), available: []) }
        #expect(throws: AgentError.self) { try adapter.composeModel("opus", effort: "high", context: "huge", config: AgentConfig(), available: []) }
    }

    @Test func legacyCursorArguments() throws {
        let legacy = CursorAdapter()
        #expect(try legacy.arguments(request(.interactive, session: nil)) == ["--force", "--model", "m", "--extra", "go"])
        #expect(try legacy.arguments(request(.headless, session: nil)) == [
            "-p", "--output-format", "stream-json", "--workspace", "/w", "--trust", "--force", "--model", "m", "--extra", "go",
        ])
        #expect(try legacy.resumeArguments(sessionID: "OLD", request(.interactive)) == ["--resume", "OLD", "--force", "--model", "m", "--extra"])
    }

    @Test func grokBuildArgumentsKeepThePromptAwayFromFlagsThatTakeOptionalValues() throws {
        let grok = GrokAdapter()
        #expect(grok.preassignsSessionID)
        #expect(try grok.arguments(request(.interactive)) == [
            "go", "--session-id", "S", "--always-approve", "--model", "m", "--effort", "high",
            "--deny", "Bash(gh *)", "--deny", "Bash(git push *)", "--deny", "Bash(git push)", "--extra",
        ])
        #expect(try grok.arguments(request(.headless, model: nil, effort: "default")) == [
            "-p", "go", "--output-format", "streaming-messages-json", "--cwd", "/w", "--session-id", "S",
            "--always-approve", "--deny", "Bash(gh *)", "--deny", "Bash(git push *)", "--deny", "Bash(git push)", "--extra",
        ])
        // `--resume` could otherwise read what follows it as the session to resume.
        let resume = try grok.resumeArguments(sessionID: "OLD", request(.interactive))
        #expect(resume.first == "--resume=OLD")
        #expect(!resume.contains("--session-id"))
        #expect(!resume.contains("go"))
    }

    @Test func grokBuildNeverTrustsAPullRequestsFolder() throws {
        for mode in [SessionMode.interactive, .headless] {
            let arguments = try GrokAdapter().arguments(request(mode))
            #expect(!arguments.contains("--trust"))
            #expect(!arguments.contains("--trust-folder"))
        }
    }

    @Test func grokBuildTakesTrustHardeningAndASandboxOnlyWhenAsked() throws {
        let grok = GrokAdapter()
        var asked = request(.headless)
        asked.grok = GrokSettings(trust: true, hardened: true, sandbox: "strict")
        for arguments in [try grok.arguments(asked), try grok.resumeArguments(sessionID: "OLD", asked)] {
            #expect(arguments.contains("--trust"))
            #expect(arguments.contains("--no-memory"))
            let deny = arguments.indices.filter { arguments[$0] == "--deny" }.map { arguments[$0 + 1] }
            #expect(deny.contains("Read(**/.grok/auth.json)"))
            let sandbox = try #require(arguments.firstIndex(of: "--sandbox"))
            #expect(arguments[sandbox + 1] == "strict")
        }
        asked.grok = GrokSettings(sandbox: "--yolo")
        #expect(throws: AgentError.self) { try grok.arguments(asked) }
    }

    @Test func theLegacyAndOtherAgentsIgnoreGrokSettings() throws {
        var asked = request(.headless)
        asked.grok = GrokSettings(trust: true, hardened: true, sandbox: "strict")
        #expect(try CursorAdapter().arguments(asked) == (try CursorAdapter().arguments(request(.headless))))
        #expect(try ClaudeAdapter().arguments(asked) == (try ClaudeAdapter().arguments(request(.headless))))
    }

    @Test func grokBuildRefusesADeniedCommandItWouldSplitOrCannotExpress() {
        var asked = request(.headless)
        asked.deniedCommands = ["a,b"]
        #expect(throws: AgentError.self) { try GrokAdapter().arguments(asked) }
        asked.deniedCommands = ["a\nb"]
        #expect(throws: AgentError.self) { try GrokAdapter().arguments(asked) }
    }

    @Test func grokBuildLeavesOutTheBareDenyRuleThatWouldStopASessionsOwnPush() throws {
        func denied(_ commands: [String], pushes: Bool) throws -> [String] {
            var launch = request(.interactive)
            launch.deniedCommands = commands
            launch.pushes = pushes
            let arguments = try GrokAdapter().arguments(launch)
            return arguments.indices.filter { arguments[$0] == "--deny" }.map { arguments[$0 + 1] }
        }
        #expect(try denied(["git push --force", "gh pr create"], pushes: false) == [
            "Bash(git push --force *)", "Bash(git push --force)", "Bash(gh pr create *)", "Bash(gh pr create)",
        ])
        #expect(try denied(["git push --force", "gh pr create"], pushes: true) == [
            "Bash(git push --force *)", "Bash(gh pr create *)", "Bash(gh pr create)",
        ])
        let target = PushTarget(url: "https://github.com/o/r.git", branch: "b")
        #expect(target.forceCommand(expecting: "abc").hasPrefix(GrokAdapter.leasePush))
        #expect(target.leaseCommand(for: "b", expecting: "abc").hasPrefix(GrokAdapter.leasePush))
    }

    @Test func grokBuildRefusesValuesThatLookLikeFlags() {
        #expect(throws: AgentError.self) { try GrokAdapter().arguments(request(.headless, model: "--yolo")) }
        #expect(throws: AgentError.self) { try GrokAdapter().arguments(request(.headless, effort: "--yolo")) }
        #expect(throws: AgentError.self) { try GrokAdapter().resumeArguments(sessionID: "--yolo", request(.interactive)) }
    }

    @Test func grokBuildHasNoContextAndDeniesThroughFlagsNotAProjectFile() throws {
        let grok = GrokAdapter()
        #expect(try grok.composeModel("grok-4.6", effort: "high", context: "default", config: AgentConfig(), available: []) == "grok-4.6")
        #expect(try grok.composeModel(nil, effort: "high", context: "default", config: AgentConfig(), available: []) == "default")
        #expect(throws: AgentError.self) { try grok.composeModel("grok-4.6", effort: "high", context: "1m", config: AgentConfig(), available: []) }
        #expect(try grok.worktreeFiles(deniedCommands: denied, permissions: .init()).isEmpty)
        #expect(grok.authArguments == nil)
        #expect(grok.modelListArguments == ["models"])
    }

    @Test func grokBuildMessageStreamsGiveTheModelSessionAndFinalText() {
        let grok = GrokAdapter()
        var outcome = HeadlessOutcome()
        _ = grok.consume(Data(#"{"type":"system","subtype":"init","session_id":"abc","model":"grok-4.6"}"#.utf8), into: &outcome)
        _ = grok.consume(Data(#"{"type":"result","subtype":"success","is_error":false,"result":"done","session_id":"abc"}"#.utf8), into: &outcome)
        #expect(outcome.sessionID == "abc")
        #expect(outcome.modelReported == "grok-4.6")
        #expect(outcome.finalMessage == "done")
        #expect(outcome.errorMessage == nil)
        _ = grok.consume(Data(#"{"type":"result","subtype":"error_max_turns","is_error":true,"result":null,"session_id":"abc"}"#.utf8), into: &outcome)
        #expect(outcome.errorMessage == "error_max_turns")
    }

    @Test func grokBuildIsToldFromCursorByTheVersionTheCLIReports() {
        #expect(GrokAdapter.isGrokBuild(version: "grok 2.0.9 (a43f92cc35ed, public 1.0.100) [unified]"))
        #expect(GrokAdapter.isGrokBuild(version: "2.1.0"))
        #expect(!GrokAdapter.isGrokBuild(version: "2025.10.28-abc"))
        #expect(!GrokAdapter.isGrokBuild(version: "2026.12.04-3564be9"))
        #expect(!GrokAdapter.isGrokBuild(version: ""))
        #expect(AgentAdapters.adapter(for: .cursor) is CursorAdapter)
        #expect(AgentAdapters.adapter(for: .grok) is GrokAdapter)
        #expect(AgentAdapters.adapter(for: .cursor).executableNames == ["cursor-agent", "agent"])
        #expect(AgentAdapters.adapter(for: .grok).executableNames.first == "grok")
    }

    @Test func cursorDeniesThroughAProjectFile() throws {
        let file = try #require(try CursorAdapter().worktreeFiles(deniedCommands: denied, permissions: .init())[".cursor/cli.json"])
        let json = try #require(try JSONSerialization.jsonObject(with: file) as? [String: [String: [String]]])
        #expect(json["permissions"]?["deny"] == ["Shell(gh)", "Shell(git push)"])
        #expect(json["permissions"]?["allow"] == [])
    }

    @Test func extraFoldersAndSitesReachEveryToolThatTakesThem() throws {
        var standard = request(.headless)
        standard.permissions = LaunchPermissions(directories: ["/extra"], urls: ["docs.rs"])
        let claude = try ClaudeAdapter().arguments(standard)
        #expect(claude.contains("--dangerously-skip-permissions"))
        #expect(claude.contains(["--add-dir", "/extra"]))
        let copilot = try CopilotAdapter().arguments(standard)
        #expect(copilot.contains("--allow-all-tools"))
        #expect(copilot.contains(["--add-dir", "/extra"]))
        #expect(copilot.contains(["--allow-url", "docs.rs"]))
        let cursor = try CursorAdapter().arguments(standard)
        #expect(cursor.contains("--force"))
        #expect(cursor.contains(["--add-dir", "/extra"]))
        let grok = try GrokAdapter().arguments(standard)
        #expect(grok.contains("--always-approve"))
        #expect(grok.contains(["--add-dir", "/extra"]))
    }

    @Test func allowAllOpensCopilotsFoldersAndSitesButKeepsItsDenials() throws {
        var all = request(.headless)
        all.permissions = LaunchPermissions(mode: .allowAll, urls: ["docs.rs"])
        let copilot = try CopilotAdapter().arguments(all)
        #expect(copilot.contains("--allow-all"))
        #expect(!copilot.contains("--allow-all-tools"))
        #expect(!copilot.contains("--allow-url"))
        #expect(copilot.contains(["--deny-tool", "shell(gh:*)"]))
        #expect(try ClaudeAdapter().arguments(all).contains("--dangerously-skip-permissions"))
        #expect(try GrokAdapter().arguments(all).contains("--always-approve"))
    }

    @Test func restrictedModeAllowsOnlyTheListedCommandsAndPRPatrolsOwnFiles() throws {
        var restricted = request(.headless)
        restricted.permissions = LaunchPermissions(mode: .restricted, urls: ["https://docs.rs/x", "pkg.go.dev/std"], allowedCommands: ["rg", "git log"])
        var terminal = restricted
        terminal.mode = .interactive

        let claude = try ClaudeAdapter().arguments(restricted)
        #expect(!claude.contains("--dangerously-skip-permissions"))
        #expect(claude.contains(["--permission-mode", "dontAsk"]))
        #expect(claude.contains(["--allowedTools", "Bash(rg:*)", "Bash(git log:*)", "Bash(mv:*)", "Edit(//w/.prpatrol/**)", "WebFetch(domain:docs.rs)", "WebFetch(domain:pkg.go.dev)"]))
        #expect(try ClaudeAdapter().arguments(terminal).contains(["--permission-mode", "default"]))

        let copilot = try CopilotAdapter().arguments(restricted)
        #expect(!copilot.contains("--allow-all-tools"))
        for rule in ["shell(rg:*)", "shell(git log)", "shell(mv:*)", "write(/w/.prpatrol/**)"] {
            #expect(copilot.contains(["--allow-tool", rule]), "\(rule)")
        }
        #expect(copilot.contains(["--allow-url", "https://docs.rs/x"]))

        #expect(!(try CursorAdapter().arguments(restricted)).contains("--force"))
        let file = try #require(try CursorAdapter().worktreeFiles(deniedCommands: denied, permissions: restricted.permissions)[".cursor/cli.json"])
        let json = try #require(try JSONSerialization.jsonObject(with: file) as? [String: [String: [String]]])
        #expect(json["permissions"]?["allow"] == ["Shell(rg)", "Shell(git log)", "Shell(mv)", "Write(.prpatrol/**)"])

        let grok = try GrokAdapter().arguments(restricted)
        #expect(!grok.contains("--always-approve"))
        #expect(grok.contains(["--permission-mode", "dontAsk"]))
        #expect(grok.contains(["--allow", "Bash(git log *)"]))
        // No allow rule is a bare prefix, which would also allow `git logx` or, for `ls`, `lsof`.
        let allowed = grok.indices.filter { grok[$0] == "--allow" }.map { grok[$0 + 1] }
        #expect(allowed.filter { $0.hasPrefix("Bash(") }.allSatisfy { $0.hasSuffix(" *)") })
        #expect(grok.contains(["--allow", "Edit(.prpatrol/**)"]))
        #expect(try GrokAdapter().arguments(terminal).contains(["--permission-mode", "default"]))
        restricted.permissions.allowedCommands = ["a,b"]
        #expect(throws: AgentError.self) { try GrokAdapter().arguments(restricted) }
    }

    @Test func cursorComposesSlugsAndBlocksUnlistedOnes() throws {
        var config = AgentConfig()
        config.modelSlugs = [ModelSlug(model: "big", effort: "high", slug: "big-thinking-high")]
        let adapter = CursorAdapter()
        let listed = ["big-thinking-high", "small"]
        #expect(try adapter.composeModel("big", effort: "high", context: "default", config: config, available: listed) == "big-thinking-high")
        #expect(try adapter.composeModel("small", effort: "high", context: "default", config: config, available: listed) == "small")
        #expect(try adapter.composeModel(nil, effort: "high", context: "default", config: config, available: listed) == "auto")
        #expect(throws: AgentError.self) { try adapter.composeModel("big", effort: "low", context: "default", config: config, available: listed) }
        // Without a list there is nothing to check against.
        #expect(try adapter.composeModel("big", effort: "low", context: "default", config: config, available: []) == "big")
    }

    @Test func cursorAndGrokBuildEachClaimOnlyTheirOwnCLI() {
        let cursor = CursorAdapter()
        #expect(cursor.identityProblem(name: "cursor-agent", version: "2025.10.28-abc", about: "") == nil)
        #expect(cursor.identityProblem(name: "agent", version: "2025.10.28", about: "Cursor CLI") == nil)
        #expect(cursor.identityProblem(name: "agent", version: "3.1", about: "Some other agent")?.contains("doesn't identify") == true)
        #expect(cursor.identityProblem(name: "agent", version: "grok 2.0.4", about: "")?.contains("is Grok Build") == true)
        let grok = GrokAdapter()
        #expect(grok.identityProblem(name: "grok", version: "grok 2.0.9", about: "") == nil)
        #expect(grok.identityProblem(name: "grok", version: "1.4", about: "")?.contains("isn't the Grok Build") == true)
        #expect(grok.identityProblem(name: "cursor-agent", version: "2026.12.04-3564be9", about: "")?.contains("isn't the Grok Build") == true)
        // After the migration the old name can be the new program.
        #expect(grok.identityProblem(name: "cursor-agent", version: "grok 2.0.4", about: "") == nil)
        #expect(cursor.identityProblem(name: "cursor-agent", version: "grok 2.0.4", about: "")?.contains("is Grok Build") == true)
    }

    @Test func copilotArguments() throws {
        #expect(try CopilotAdapter().arguments(request(.interactive, context: "long_context")) == [
            "--allow-all-tools", "--disable-builtin-mcps", "--deny-tool", "shell(gh:*)", "--deny-tool", "shell(git push)", "--model", "m",
            "--reasoning-effort", "high", "--context", "long_context", "--session-id", "S", "--mode", "interactive", "--extra", "-i", "go",
        ])
        let headless = try CopilotAdapter().arguments(request(.headless))
        #expect(headless.suffix(2) == ["-p", "go"])
        #expect(headless.contains("--no-ask-user"))
        #expect(headless.contains("json"))
        #expect(!headless.contains("--mode"))
        #expect(try CopilotAdapter().resumeArguments(sessionID: "OLD", request(.interactive)).prefix(3) == ["--resume=OLD", "--mode", "interactive"])
    }

    @Test func anUnrestrictedSessionKeepsCopilotsOwnServers() throws {
        var open = request(.interactive)
        open.unrestricted = true
        #expect(!(try CopilotAdapter().arguments(open)).contains("--disable-builtin-mcps"))
        #expect(try CopilotAdapter().arguments(request(.interactive)).contains("--disable-builtin-mcps"))
    }

    @Test func aReviewStackSessionMayWriteEachMembersScratchFolderWhenRestricted() throws {
        var restricted = request(.interactive)
        restricted.permissions = LaunchPermissions(mode: .restricted, directories: ["/v"])
        restricted.permissions.otherWorktrees = ["/v"]
        let claude = try ClaudeAdapter().arguments(restricted)
        #expect(claude.contains("Edit(//w/.prpatrol/**)"))
        #expect(claude.contains("Edit(//v/.prpatrol/**)"))
        #expect(try CopilotAdapter().arguments(restricted).contains("write(/v/.prpatrol/**)"))
    }

    @Test func copilotAlwaysNamesTheContextTierOfAChosenModel() throws {
        let chosen = try CopilotAdapter().arguments(request(.headless, context: ""))
        #expect(chosen.contains(["--context", "default"]))
        for model in ["auto", nil] as [String?] {
            #expect(!(try CopilotAdapter().arguments(request(.headless, model: model, context: "default"))).contains("--context"))
        }
    }

    @Test(arguments: AgentKind.allCases)
    func aRunAlwaysNamesItsModel(kind: AgentKind) throws {
        let adapter = AgentAdapters.adapter(for: kind)
        let listed = kind == .cursor ? ["auto", "gpt-5"] : []
        for empty in [nil, ""] as [String?] {
            let model = try adapter.composeModel(empty, effort: "high", context: "default", config: AgentConfig(), available: listed)
            #expect(model == adapter.unpinnedModel)
        }
        #expect(try adapter.composeModel("gpt-5", effort: "high", context: "default", config: AgentConfig(), available: listed) == "gpt-5")
    }

    @Test func aRunRefusesAnEffortThatWouldBeLeftToPersonalSettings() throws {
        for adapter in [ClaudeAdapter(), GrokAdapter()] as [any AgentAdapter] {
            for effort in ["default", ""] {
                #expect(throws: AgentError.self) {
                    try adapter.composeModel("m", effort: effort, context: "default", config: AgentConfig(), available: [])
                }
            }
        }
        let copilot = CopilotAdapter()
        #expect(throws: AgentError.self) { try copilot.composeModel("gpt-6.2-sol", effort: "default", context: "default", config: AgentConfig(), available: []) }
        // Copilot sends no effort when it picks the model, and Cursor's effort is part of the model's name.
        #expect(try copilot.composeModel(nil, effort: "default", context: "default", config: AgentConfig(), available: []) == "auto")
        #expect(try CursorAdapter().composeModel("gpt-5", effort: "default", context: "default", config: AgentConfig(), available: []) == "gpt-5")
    }

    @Test func modelsThatCanChangeBetweenReviewsAreFlagged() throws {
        let claude = ClaudeAdapter()
        #expect(try #require(claude.modelNotice(nil)).text.hasPrefix("Sends default: your account's default model"))
        #expect(try #require(claude.modelNotice("default")).text.hasPrefix("Sends default:"))
        #expect(try #require(claude.modelNotice("opus")).text.contains("newest model of its kind"))
        #expect(claude.modelNotice("Sonnet[1m]") != nil)
        #expect(claude.modelNotice("claude-opus-5-5") == nil)
        #expect(try #require(CopilotAdapter().modelNotice("auto")).text.contains("Copilot picks the model"))
        #expect(CopilotAdapter().modelNotice("gpt-6.2-sol") == nil)
        #expect(CursorAdapter().modelNotice("") != nil)
        #expect(GrokAdapter().modelNotice("grok-4.7") == nil)
        #expect(claude.modelNotice("opus").map(\.isProblem) == false)
    }

    @Test func copilotReadsTheFinalAnswerAndDenialsFromItsStream() {
        var outcome = HeadlessOutcome()
        let lines = [
            #"{"type":"tool.execution_complete","data":{"success":false,"model":"m1","error":{"message":"Permission to run this tool was denied due to the following rules: `shell(curl:*)`"}}}"#,
            #"{"type":"tool.execution_complete","data":{"success":false,"error":{"message":"Permission denied because no interactive user response was available"}}}"#,
            #"{"type":"tool.execution_complete","data":{"success":false,"error":{"message":"exit 1"}}}"#,
            #"{"type":"assistant.message","data":{"model":"m1","content":"","toolRequests":[]}}"#,
            #"{"type":"assistant.message","data":{"model":"m1","content":"REFUSED"}}"#,
            #"{"type":"result","sessionId":"s1","exitCode":0}"#,
        ]
        for line in lines { _ = CopilotAdapter().consume(Data(line.utf8), into: &outcome) }
        #expect(outcome.finalMessage == "REFUSED")
        #expect(outcome.deniedCount == 2)
        #expect(outcome.sessionID == "s1")
        #expect(outcome.modelReported == "m1")
    }

    @Test func copilotLeavesEffortOutWhenItWouldPickTheModelItself() throws {
        for model in [nil, "auto"] as [String?] {
            #expect(!(try CopilotAdapter().arguments(request(.headless, model: model))).contains("--reasoning-effort"))
        }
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
        #expect(outcome.finalMessage.flatMap { FindingsParser.fencedBlock(in: $0) } == "{}")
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

    @Test func agentEnvironmentCarriesNothingThatOverridesAPermissionOrSetting() {
        let overrides = [
            "COPILOT_ALLOW_ALL", "COPILOT_ASSISTED_APPROVAL", "GITHUB_COPILOT_PROMPT_MODE_REPO_HOOKS",
            "GITHUB_COPILOT_PROMPT_MODE_WORKSPACE_MCP", "CLAUDE_CODE_EFFORT_LEVEL", "CLAUDE_CODE_DISABLE_1M_CONTEXT",
            "CLAUDE_CODE_EVEN_MORE_DANGEROUSLY_SKIP_PERMISSIONS", "CLAUDE_CODE_DISABLE_DANGEROUS_RM_TIMEOUT",
            "CLAUDE_CODE_DISABLE_INLINE_SHELL_RM_PROMPT", "CLAUDE_CODE_DISABLE_MOUNTED_DRIVE_RM_PROMPT",
            "CLAUDE_CODE_DISABLE_SUBSTITUTION_RM_PROMPT", "CLAUDE_CODE_DISABLE_POWERSHELL_CMD_RM_DENY",
            "GROK_SANDBOX_AUTO_ALLOW_BASH", "GROK_FOLDER_TRUST", "GROK_WEB_FETCH",
        ]
        let kept = [
            "ANTHROPIC_API_KEY", "ANTHROPIC_MODEL", "COPILOT_HOME", "COPILOT_MODEL", "GROK_HOME", "GROK_SANDBOX",
            "CLAUDE_CODE_SAFE_MODE", "CLAUDE_CODE_DISABLE_TELEMETRY", "XAI_API_KEY",
        ]
        var base = ["PATH": "/bin", "COPILOT_DISABLE_LOGIN_SHELL_ENV": "0"]
        for name in overrides + kept { base[name] = "1" }
        for terminal in [false, true] {
            let environment = AgentEnvironment.make(base: base, terminal: terminal)
            for name in overrides { #expect(environment[name] == nil, "\(name)") }
            for name in kept { #expect(environment[name] == "1", "\(name)") }
            #expect(environment["COPILOT_DISABLE_LOGIN_SHELL_ENV"] == "1")
        }
    }

    @Test func copilotDeniesTheBroaderCommandWhereItCannotNameTheRule() throws {
        func denied(_ commands: [String], pushes: Bool = false) throws -> [String] {
            var launch = request(.headless)
            launch.deniedCommands = commands
            launch.pushes = pushes
            let arguments = try CopilotAdapter().arguments(launch)
            return arguments.indices.filter { arguments[$0] == "--deny-tool" }.map { arguments[$0 + 1] }
        }
        #expect(try denied(["gh", "git push", "gh pr create", "git push --force", "rm -rf", "python -c", "cargo  publish --dry-run"]) == [
            "shell(gh:*)", "shell(git push)", "shell(gh pr)", "shell(git push)", "shell(rm:*)", "shell(python:*)", "shell(cargo publish)",
        ])
        // A session on the branch keeps pushing: the rule it can't have is left out, not widened.
        #expect(try denied(["gh pr create", "git push --force", "git -c x push"], pushes: true) == ["shell(gh pr)"])

        let notes = AgentPermissionSupport.resolve(
            .copilot, mode: .standard, sandbox: false, denied: ["gh", "git push", "gh pr create", "docker run"]
        ).notes
        #expect(notes.count == 2)
        #expect(notes[0] == "Copilot can't deny `gh pr create` alone, so it denies every `gh pr` command.")
        #expect(notes[1].contains("may not hold the deny rule `docker run`"))
        let onBranch = AgentPermissionSupport.resolve(.copilot, mode: .standard, sandbox: false, denied: ["git push --force"], pushes: true).notes
        #expect(onBranch.count == 1 && onBranch[0].contains("doesn't hold there"))
        for kind in AgentKind.allCases where kind != .copilot {
            #expect(AgentPermissionSupport.resolve(kind, mode: .standard, sandbox: false, denied: ["gh pr create"], allowed: ["a b c"]).notes.isEmpty)
        }
    }

    @Test func copilotNeverWidensAnAllowRule() throws {
        var launch = request(.headless)
        launch.permissions = LaunchPermissions(mode: .restricted, allowedCommands: ["rg", "git log", "gh pr view", "ls -la"])
        let arguments = try CopilotAdapter().arguments(launch)
        let allowed = arguments.indices.filter { arguments[$0] == "--allow-tool" }.map { arguments[$0 + 1] }
        #expect(allowed.filter { $0.hasPrefix("shell") } == ["shell(rg:*)", "shell(git log)", "shell(mv:*)"])
        let notes = AgentPermissionSupport.resolve(.copilot, mode: .restricted, sandbox: false, allowed: ["rg", "gh pr view", "ls -la"]).notes
        #expect(notes.count == 2 && notes.allSatisfy { $0.contains("left out") })
        // Outside restricted mode the allow rules aren't used, so there is nothing to say.
        #expect(AgentPermissionSupport.resolve(.copilot, mode: .standard, sandbox: false, allowed: ["gh pr view"]).notes.isEmpty)
    }

    @Test func theSpecDefaultsDenyPushing() {
        #expect(Config().agents.permissions.deniedCommands.contains("git push"))
    }
}

@Suite struct NoWriteBackTests {
    /// PR Patrol never commits, rebases or pushes with git itself (SPEC §1): Rebase asks GitHub to do it, and anything
    /// more is the agent's, in a session the user opens.
    @Test func noSourceAsksGitToCommitRebaseOrPush() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources").standardizedFileURL
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var checked = 0
        var rebases: [String] = []
        var pushes: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            checked += 1
            #expect(text.firstMatch(of: /"(commit|send-pack|receive-pack)"/) == nil, "\(file.lastPathComponent)")
            rebases += text.matches(of: /"rebase"/).map { _ in file.lastPathComponent }
            pushes += text.matches(of: /"push"/).map { _ in file.lastPathComponent }
        }
        #expect(checked > 30)
        #expect(rebases.isEmpty)
        #expect(pushes.isEmpty)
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
