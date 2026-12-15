import Foundation
import Testing
@testable import PRPatrolCore

// Excerpts of what the CLIs printed on 2026-12-07: Claude Code 2.1.337, Copilot 1.0.122, Grok Build 2.0.13
// and cursor-agent 2026.12.04.
private let claudeHelp = """
    Usage: claude [options] [command] [prompt]

    Options:
      --effort <level>                      Effort level for the current session
                                            (low, medium, high, xhigh, max)
      --environment <environment_id>        Create a new cloud session that runs on
                                            the given self-hosted environment
                                            (ccpool_...).
      --model <model>                       Model for the current session. Use an
                                            alias for the latest model (e.g.
                                            'fable', 'opus', or 'sonnet') or a
                                            model's full name.
      -n, --name <name>                     Set a display name for this session
    """

private let copilotHelp = """
    Options:
          --model <model>
              Set the AI model to use (use 'auto' to let Copilot pick
              automatically)
          --reasoning-effort <level>
              Set the reasoning effort level; supported levels depend on the model [possible values: none, minimal, low, medium, high, xhigh, max]
      -r, --resume [<value>]
              Resume from a previous session (optionally specify existing
              session ID, task ID, ID prefix, or name)
    """

private let copilotConfigHelp = """
    Configuration Settings:

      `logLevel`: log level for CLI; defaults to "default". Set to "all" for debug logging.
        - "none"
        - "error"

      `model`: AI model to use for Copilot CLI, including custom and local models; can be changed with /model command or --model flag option. Refer to `copilot help providers`.
        - "claude-sonnet-5.5"
        - "claude-fable-5.2"
        - "gpt-6.2-sol"

      `contextTier`: context window tier for tiered-pricing models (e.g., "default" or "long_context").
        - "default"
        - "long_context"
    """

private let grokHelp = """
      -m, --model <MODEL>
              Model ID to use
          --reasoning-effort <EFFORT>
              Reasoning effort for reasoning models [aliases: --effort]
          --restore-code
              Restore the original session's repository snapshot when resuming
    """

private let grokModelsSignedOut = """
    You are not authenticated.

    Default model: default

    Available models:
      * default (default)
    """

private let cursorModels = """
    Available models

    auto - Auto (current, default)
    gpt-5.3-codex-low - Codex 5.3 Low
    gpt-5.3-codex - Codex 5.3
    gpt-5.3-codex-fast - Codex 5.3 Fast
    gpt-5.3-codex-high - Codex 5.3 High
    gpt-5.3-codex-high-fast - Codex 5.3 High Fast
    gpt-5.3-codex-xhigh - Codex 5.3 Extra High
    claude-opus-5-5-low - Claude Opus 5.5 1M Low
    claude-opus-5-5-medium - Claude Opus 5.5 1M
    claude-opus-5-5-high - Claude Opus 5.5 1M High
    claude-opus-5-5-xhigh - Claude Opus 5.5 1M Extra High
    claude-opus-5-5-max - Claude Opus 5.5 1M Max
    gpt-5.5-extra-high - GPT-5.5 1M Extra High

    Tip: use --model <id> (or /model <id> in interactive mode) to switch. Parameterized models also accept quoted overrides, e.g. --model 'claude-opus-4-8[context=1m,effort=high,fast=false]'.
    """

private let five = ["low", "medium", "high", "xhigh", "max"]

@Suite struct HelpTextTests {
    @Test func readsTheLevelsAnOptionLists() {
        #expect(HelpText.values(of: "--effort", in: claudeHelp) == five)
        #expect(HelpText.values(of: "--reasoning-effort", in: copilotHelp) == ["none", "minimal", "low", "medium", "high", "xhigh", "max"])
    }

    @Test func saysNothingWhereTheHelpListsNone() {
        #expect(HelpText.values(of: "--reasoning-effort", in: grokHelp) == nil)
        #expect(HelpText.values(of: "--model", in: grokHelp) == nil)
        #expect(HelpText.values(of: "--effort", in: copilotHelp) == nil)
        // A lone bracketed word is an aside, not a list of values.
        #expect(HelpText.values(of: "--environment", in: claudeHelp) == nil)
    }

    @Test func anOptionsDescriptionEndsAtTheNextOption() {
        let description = HelpText.description(of: "--model", in: claudeHelp)
        #expect(description?.hasSuffix("model's full name.") == true)
        #expect(HelpText.description(of: "--model", in: grokHelp)?.contains("Reasoning") == false)
    }
}

@Suite struct ModelListTests {
    @Test func claudeNamesItsAliasesInItsHelp() {
        #expect(ClaudeAdapter().models(fromList: claudeHelp) == ["fable", "opus", "sonnet"])
        #expect(ClaudeAdapter().modelListArguments == ClaudeAdapter().helpArguments)
    }

    @Test func copilotListsModelsAsTheValuesOfItsModelSetting() {
        #expect(CopilotAdapter().models(fromList: copilotConfigHelp) == ["claude-sonnet-5.5", "claude-fable-5.2", "gpt-6.2-sol"])
        #expect(CopilotAdapter().models(fromList: copilotHelp).isEmpty)
    }

    @Test func grokBuildListsModelsAndSaysWhenItIsSignedOut() {
        let grok = GrokAdapter()
        #expect(grok.models(fromList: grokModelsSignedOut) == ["default"])
        #expect(grok.modelListNote(grokModelsSignedOut)?.contains("grok login") == true)
        let signedIn = "Default model: grok-4.7\n\nAvailable models:\n  * grok-4.7 (default)\n    grok-4.6\n\nRun grok --model <id>.\n"
        #expect(grok.models(fromList: signedIn) == ["grok-4.7", "grok-4.6"])
        #expect(grok.modelListNote(signedIn) == nil)
        #expect(grok.models(fromList: "error: unknown command").isEmpty)
    }

    @Test func cursorListsSlugsAndNotItsTip() {
        let models = CursorAdapter().models(fromList: cursorModels)
        #expect(models.contains("auto"))
        #expect(models.contains("claude-opus-5-5-max"))
        #expect(models.count == 13)
    }
}

@Suite struct EffortTests {
    private let listed = AgentCapabilities(efforts: five)

    @Test func claudeLevelsFollowTheModel() {
        let claude = ClaudeAdapter()
        #expect(claude.efforts(for: EffortQuery(model: "claude-opus-4-6", capabilities: listed)) == ["low", "medium", "high", "max"])
        #expect(claude.efforts(for: EffortQuery(model: "us.anthropic.claude-sonnet-4-6-v1", capabilities: listed)) == ["low", "medium", "high", "max"])
        #expect(claude.efforts(for: EffortQuery(model: "claude-fable-5-2", capabilities: listed)) == five)
        #expect(claude.efforts(for: EffortQuery(model: "opus[1m]", capabilities: listed)) == five)
        // No model is the CLI's default one.
        #expect(claude.efforts(for: EffortQuery(model: nil, capabilities: listed)) == five)
        #expect(claude.effortNotice("xhigh", for: EffortQuery(model: nil, capabilities: listed)) == nil)
    }

    @Test func aLevelTheInstalledCLIHasDroppedIsNotOffered() {
        let older = AgentCapabilities(efforts: ["low", "medium", "high"])
        #expect(ClaudeAdapter().efforts(for: EffortQuery(model: "opus", capabilities: older)) == ["low", "medium", "high"])
    }

    @Test func aLevelTheModelDoesNotTakeIsAProblemThatSaysWhatHappens() throws {
        let query = EffortQuery(model: "claude-opus-4-6", capabilities: listed)
        let notice = try #require(ClaudeAdapter().effortNotice("xhigh", for: query))
        #expect(notice.isProblem)
        #expect(notice.text.contains("low, medium, high, max"))
        #expect(notice.text.contains("highest level at or below"))
        #expect(notice.text.contains("agents.claude.modelEfforts"))
        #expect(ClaudeAdapter().effortNotice("max", for: query) == nil)
        let deferred = try #require(ClaudeAdapter().effortNotice("default", for: query))
        #expect(deferred.isProblem)
        #expect(deferred.text.contains("your own Claude Code settings"))
    }

    @Test func aModelNobodyHasARecordOfIsOfferedTheCLIsLevelsAndFlaggedAsUnchecked() throws {
        let query = EffortQuery(model: "claude-opus-9", capabilities: listed)
        #expect(ClaudeAdapter().efforts(for: query) == five)
        let unchecked = try #require(ClaudeAdapter().effortNotice("high", for: query))
        #expect(!unchecked.isProblem)
        #expect(unchecked.text.contains("can't tell which effort levels \"claude-opus-9\""))
        let unlisted = try #require(ClaudeAdapter().effortNotice("ultra", for: query))
        #expect(unlisted.isProblem)
        #expect(unlisted.text.contains("isn't one of them"))
    }

    @Test func theUsersOwnRecordComesFirst() throws {
        var config = AgentConfig()
        config.modelEfforts = [
            ModelEfforts(model: "claude-opus-9*", efforts: ["low", "ultra"]),
            ModelEfforts(model: "OPUS", efforts: ["low"]),
        ]
        let claude = ClaudeAdapter()
        let new = EffortQuery(model: "claude-opus-9-1", capabilities: listed, config: config)
        // Not cut down to what the CLI's help lists: the record is there to say what the help doesn't.
        #expect(claude.efforts(for: new) == ["low", "ultra"])
        #expect(claude.effortNotice("ultra", for: new) == nil)
        let notice = try #require(claude.effortNotice("high", for: new))
        #expect(notice.isProblem)
        #expect(notice.text.contains("That is what agents.claude.modelEfforts in config.yaml says."))
        #expect(claude.efforts(for: EffortQuery(model: "opus", capabilities: listed, config: config)) == ["low"])
    }

    @Test func aModelRecordedAsTakingNoEffortSaysSo() throws {
        var config = AgentConfig()
        config.modelEfforts = [ModelEfforts(model: "tiny", efforts: [])]
        let query = EffortQuery(model: "tiny", capabilities: listed, config: config)
        #expect(ClaudeAdapter().efforts(for: query).isEmpty)
        #expect(try #require(ClaudeAdapter().effortNotice("low", for: query)).text.hasPrefix("\"tiny\" takes no effort setting in Claude Code."))
    }

    @Test func copilotTakesNoEffortWhenItPicksTheModelAndCannotBeCheckedOtherwise() throws {
        let copilot = CopilotAdapter()
        let levels = AgentCapabilities(efforts: ["none", "minimal", "low", "medium", "high", "xhigh", "max"])
        for model in [nil, "", "auto"] as [String?] {
            #expect(copilot.efforts(for: EffortQuery(model: model, capabilities: levels)).isEmpty)
            let notice = try #require(copilot.effortNotice("high", for: EffortQuery(model: model, capabilities: levels)))
            #expect(notice.text.hasPrefix("Not sent"))
            #expect(!notice.isProblem)
            #expect(copilot.effortNotice("default", for: EffortQuery(model: model, capabilities: levels)) == nil)
        }
        let chosen = EffortQuery(model: "gpt-6.2-sol", capabilities: levels)
        #expect(copilot.efforts(for: chosen) == levels.efforts)
        let unchecked = try #require(copilot.effortNotice("high", for: chosen))
        #expect(!unchecked.isProblem)
        #expect(unchecked.text.contains("/model picker"))
        #expect(unchecked.text.contains("agents.copilot.modelEfforts"))
    }

    @Test func grokBuildLevelsComeFromTheRecordBecauseItsHelpListsNone() throws {
        let grok = GrokAdapter()
        #expect(grok.efforts(for: EffortQuery(model: "grok-4.5")) == ["low", "medium", "high"])
        #expect(grok.efforts(for: EffortQuery(model: "grok-4.7-fast")) == ["low", "medium", "high", "xhigh"])
        #expect(try #require(grok.effortNotice("xhigh", for: EffortQuery(model: "grok-4.5"))).isProblem)
        // Its own default model isn't one PR Patrol can name.
        #expect(grok.efforts(for: EffortQuery(model: nil)) == grok.knownEfforts)
        let unchecked = try #require(grok.effortNotice("high", for: EffortQuery(model: nil)))
        #expect(!unchecked.isProblem)
        #expect(unchecked.text.contains("which model Grok Build will pick"))
    }

    @Test func cursorLevelsAreTheOnesItsModelNamesCarry() throws {
        let cursor = CursorAdapter()
        let capabilities = AgentCapabilities(models: cursor.models(fromList: cursorModels))
        let listed = try #require(capabilities.models)
        #expect(cursor.efforts(for: EffortQuery(model: "claude-opus-5-5", capabilities: capabilities)) == five)
        #expect(cursor.efforts(for: EffortQuery(model: "gpt-5.3-codex", capabilities: capabilities)) == ["low", "high", "xhigh"])
        #expect(cursor.efforts(for: EffortQuery(model: "claude-opus-5-5-high", capabilities: capabilities)).isEmpty)
        #expect(cursor.efforts(for: EffortQuery(model: nil, capabilities: capabilities)).isEmpty)

        #expect(cursor.effortNotice("high", for: EffortQuery(model: "claude-opus-5-5", capabilities: capabilities)) == nil)
        #expect(try cursor.composeModel("claude-opus-5-5", effort: "high", context: "default", config: AgentConfig(), available: listed) == "claude-opus-5-5-high")
        #expect(try cursor.composeModel("gpt-5.3-codex", effort: "default", context: "default", config: AgentConfig(), available: listed) == "gpt-5.3-codex")

        let missing = try #require(cursor.effortNotice("max", for: EffortQuery(model: "gpt-5.3-codex", capabilities: capabilities)))
        #expect(missing.isProblem)
        #expect(missing.text.contains("low, high, xhigh"))
        #expect(try cursor.composeModel("gpt-5.3-codex", effort: "max", context: "default", config: AgentConfig(), available: listed) == "gpt-5.3-codex")

        let carried = try #require(cursor.effortNotice("high", for: EffortQuery(model: "claude-opus-5-5-low", capabilities: capabilities)))
        #expect(!carried.isProblem)
        #expect(carried.text.hasPrefix("Not used"))
        #expect(try cursor.composeModel("claude-opus-5-5-low", effort: "high", context: "default", config: AgentConfig(), available: listed) == "claude-opus-5-5-low")
    }

    @Test func aMappedCursorSlugStillWinsOverANamedOne() throws {
        var config = AgentConfig()
        config.modelSlugs = [ModelSlug(model: "claude-opus-5-5", effort: "high", slug: "claude-opus-5-5-max")]
        let listed = CursorAdapter().models(fromList: cursorModels)
        #expect(try CursorAdapter().composeModel("claude-opus-5-5", effort: "high", context: "default", config: config, available: listed) == "claude-opus-5-5-max")
    }

    @Test func modelPatternsMatchWholeNamesWithoutRegardToCase() {
        #expect(ModelPattern.matches("grok-4.7*", ModelPattern.name("Grok-4.7-fast")))
        #expect(!ModelPattern.matches("grok-4.7*", ModelPattern.name("xgrok-4.7")))
        // A dot is a dot, not any character.
        #expect(!ModelPattern.matches("grok-4.7*", ModelPattern.name("grok-4x7")))
        #expect(ModelPattern.matches("default", ModelPattern.name(nil)))
        #expect(ModelPattern.matches("default", ModelPattern.name("")))
        #expect(ModelPattern.name("opus[1m]") == "opus")
    }
}

/// Answers each command with canned output, by its arguments.
private struct CannedRunner: ProcessRunning {
    var outputs: [[String]: String]

    func run(_ spec: ProcessSpec, timeout: Duration?) async throws -> ProcessResult {
        let output = outputs[spec.arguments]
        return ProcessResult(status: output == nil ? 1 : 0, standardOutput: Data((output ?? "").utf8), standardError: Data(), timedOut: false)
    }
}

@Suite struct CapabilityDiscoveryTests {
    private func capabilities(_ kind: AgentKind, _ outputs: [[String]: String]) async -> AgentCapabilities {
        let runner = CannedRunner(outputs: outputs)
        let discovery = AgentDiscovery(shell: LoginShell(runner: runner, fallback: ["PATH": "/usr/bin"]), runner: runner)
        return await discovery.capabilities(kind, location: AgentLocation(path: "/bin/tool", version: "1"))
    }

    @Test func claudeIsAskedOnceForItsHelp() async {
        let found = await capabilities(.claude, [["--help"]: claudeHelp])
        #expect(found == AgentCapabilities(models: ["fable", "opus", "sonnet"], efforts: five))
    }

    @Test func copilotIsAskedForItsSettingsAndItsHelp() async {
        let found = await capabilities(.copilot, [["help", "config"]: copilotConfigHelp, ["--help"]: copilotHelp])
        #expect(found.models == ["claude-sonnet-5.5", "claude-fable-5.2", "gpt-6.2-sol"])
        #expect(found.efforts?.first == "none")
    }

    @Test func grokBuildReportsItsModelsAndThatItIsSignedOut() async {
        let found = await capabilities(.grok, [["models"]: grokModelsSignedOut, ["--help"]: grokHelp])
        #expect(found.models == ["default"])
        #expect(found.modelsNote != nil)
        #expect(found.efforts == nil)
    }

    @Test func aCLIThatAnswersNothingReportsNothing() async {
        #expect(await capabilities(.cursor, [:]) == AgentCapabilities())
        #expect(await capabilities(.claude, [["--help"]: "usage: claude"]) == AgentCapabilities())
    }
}

/// A link that is pointed at another program keeps its path, so what was found there is asked again before a session.
@Suite struct SwitchedBinaryTests {
    private func script(_ temporary: TemporaryDirectory, _ name: String, version: String) throws -> URL {
        let file = try temporary.write("#!/bin/sh\ncase \"$1\" in\n--version) echo '\(version)' ;;\nstatus) echo 'Logged in' ;;\nesac\n", to: name)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    private func point(_ link: URL, at target: URL) throws {
        try? FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    }

    private func discovery() -> AgentDiscovery {
        AgentDiscovery(shell: LoginShell(shell: "/usr/bin/false", fallback: ["PATH": "/usr/bin:/bin"]))
    }

    @Test func aCursorAgentSwitchedToGrokBuildIsRefusedBeforeTheNextSessionAndTheReverse() async throws {
        let temporary = try TemporaryDirectory()
        let cursor = try script(temporary, "real-cursor", version: "2026.12.04-3564be9")
        let grok = try script(temporary, "real-grok", version: "grok 2.0.13 (c886b8920efa)")
        let link = temporary.path("cursor-agent")
        var config = AgentConfig()
        config.binary = link.path

        try point(link, at: cursor)
        let asCursor = discovery()
        #expect(try await asCursor.preflight(.cursor, config: config).version == "2026.12.04-3564be9")
        try point(link, at: grok)
        do {
            _ = try await asCursor.preflight(.cursor, config: config)
            Issue.record("Grok Build was taken for cursor-agent")
        } catch {
            #expect(error.localizedDescription.contains("is Grok Build") && error.localizedDescription.contains("--channel cursor"))
        }
        #expect(await asCursor.known(.cursor, config: config) == nil)

        let asGrok = discovery()
        #expect(try await asGrok.preflight(.grok, config: config).version.hasPrefix("grok 2.0.13"))
        try point(link, at: cursor)
        await #expect(throws: AgentError.self) { try await asGrok.preflight(.grok, config: config) }
    }

    @Test func anUnchangedBinaryStillPassesAndAnUpdatedOneReportsItsNewVersion() async throws {
        let temporary = try TemporaryDirectory()
        let link = temporary.path("cursor-agent")
        try point(link, at: try script(temporary, "one", version: "2026.12.04-aaa"))
        var config = AgentConfig()
        config.binary = link.path
        let discovery = discovery()
        for _ in 0..<2 { #expect(try await discovery.preflight(.cursor, config: config).version == "2026.12.04-aaa") }
        try point(link, at: try script(temporary, "two", version: "2026.12.10-bbb"))
        #expect(try await discovery.preflight(.cursor, config: config).version == "2026.12.10-bbb")
        #expect(await discovery.known(.cursor, config: config)?.version == "2026.12.10-bbb")
    }
}
