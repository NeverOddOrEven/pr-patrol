import Foundation
import Testing
@testable import PRPatrolCore

private func decode(_ yaml: String) throws -> Config {
    try ConfigCodec.decode(yaml)
}

@Suite struct AutopilotPermissionConfigTests {
    @Test func autopilotAsksForAutoWithoutASandboxUnlessToldOtherwise() throws {
        let config = try decode("repositories:\n  - name: org/repo\n")
        #expect(config.autopilot.permissions == AutopilotPermissions(mode: .auto, sandbox: false))
        #expect(config.agents.permissions.sandbox == false)
        #expect(config.autopilot(for: config.repositories[0]).permissions == AutopilotPermissions())
    }

    @Test func theRepositoryLayerComesBeforeTheGlobalOneForEachKeyOnItsOwn() throws {
        let config = try decode("""
        autopilot:
          permissions: { mode: standard, sandbox: true }
        repositories:
          - name: org/mode
            autopilot: { enabled: true, permissions: { mode: restricted } }
          - name: org/sandbox
            autopilot: { enabled: true, permissions: { sandbox: false } }
          - name: org/plain
        """)
        #expect(config.autopilot(for: config.repositories[0]).permissions == AutopilotPermissions(mode: .restricted, sandbox: true))
        #expect(config.autopilot(for: config.repositories[1]).permissions == AutopilotPermissions(mode: .standard, sandbox: false))
        #expect(config.autopilot(for: config.repositories[2]).permissions == AutopilotPermissions(mode: .standard, sandbox: true))
    }

    @Test func autopilotsPermissionsHaveNoKeyThatCouldWidenWhatAReviewMayRun() {
        for key in ["allowedCommands: [curl]", "deniedCommands: []", "directories: [/]", "urls: [x.com]"] {
            #expect(throws: (any Error).self, "\(key)") { try decode("autopilot:\n  permissions: { \(key) }\n") }
            #expect(throws: (any Error).self, "\(key)") {
                try decode("repositories:\n  - name: org/repo\n    autopilot: { enabled: true, permissions: { \(key) } }\n")
            }
        }
        #expect(throws: (any Error).self) { try decode("autopilot:\n  permissions: { mode: sometimes }\n") }
    }

    @Test func theSandboxSwitchAndTheAutoModeAreTheUsersOwnPermissionsToo() throws {
        let config = try decode("""
        agents:
          permissions: { mode: auto, sandbox: true }
        repositories:
          - name: org/repo
            permissions: { sandbox: false }
          - name: org/other
        """)
        #expect(config.permissions(for: config.repositories[0]).mode == .auto)
        #expect(config.permissions(for: config.repositories[0]).sandbox == false)
        #expect(config.permissions(for: config.repositories[1]).sandbox)
    }

    @Test func theModesAreOrderedFromTheTightestToTheLoosest() {
        #expect(PermissionMode.allCases == [.restricted, .auto, .standard, .allowAll])
        #expect(PermissionMode.allCases.map(\.looseness) == [0, 1, 2, 3])
    }
}

@Suite struct AutomaticReviewPermissionTests {
    private func manual(_ mode: PermissionMode, sandbox: Bool = false) -> PermissionsConfig {
        var config = PermissionsConfig()
        config.mode = mode
        config.sandbox = sandbox
        config.directories = ["~/go/pkg/mod"]
        config.urls = ["docs.rs"]
        config.allowedCommands = ["rg"]
        config.deniedCommands = ["gh", "curl"]
        return config
    }

    @Test func anAutomaticReviewTakesTheTighterModeAndNeverTheLooser() {
        let table: [(manual: PermissionMode, asked: PermissionMode, applied: PermissionMode, capped: Bool)] = [
            (.standard, .auto, .auto, false), (.allowAll, .auto, .auto, false), (.auto, .auto, .auto, false),
            (.restricted, .auto, .restricted, true), (.auto, .standard, .auto, true), (.standard, .allowAll, .standard, true),
            (.allowAll, .restricted, .restricted, false), (.standard, .standard, .standard, false),
        ]
        for row in table {
            let result = Permissions.forAutomaticReview(manual: manual(row.manual), autopilot: .init(mode: row.asked))
            #expect(result.config.mode == row.applied, "\(row.manual) with \(row.asked)")
            #expect(result.capped == row.capped, "\(row.manual) with \(row.asked)")
        }
    }

    @Test func theCapSaysWhichModeHeldItBack() throws {
        let result = Permissions.forAutomaticReview(manual: manual(.restricted), autopilot: .init(mode: .auto))
        #expect(try #require(result.note).contains("restricted"))
        #expect(try #require(result.note).contains("asked for auto"))
        #expect(Permissions.forAutomaticReview(manual: manual(.standard), autopilot: .init(mode: .auto)).note == nil)
    }

    @Test func theSandboxIsOnWhenEitherLayerWantsIt() {
        #expect(Permissions.forAutomaticReview(manual: manual(.standard), autopilot: .init(sandbox: true)).config.sandbox)
        #expect(Permissions.forAutomaticReview(manual: manual(.standard, sandbox: true), autopilot: .init(sandbox: false)).config.sandbox)
        #expect(!Permissions.forAutomaticReview(manual: manual(.standard), autopilot: .init()).config.sandbox)
    }

    @Test func everyListStaysTheManualOnes() {
        let result = Permissions.forAutomaticReview(manual: manual(.standard), autopilot: .init(mode: .auto, sandbox: true))
        let expected = manual(.auto, sandbox: true)
        #expect(result.config == expected)
    }

    @Test func aReviewTheUserStartsKeepsWhatTheirOwnSettingsSay() throws {
        let config = try decode("""
        agents:
          permissions: { mode: standard }
        autopilot:
          permissions: { mode: auto, sandbox: true }
        repositories:
          - name: org/repo
            autopilot: { enabled: true }
        """)
        let repository = config.repositories[0]
        #expect(config.permissions(for: repository, trigger: .manual) == config.permissions(for: repository))
        #expect(config.permissions(for: repository, trigger: .manual).mode == .standard)
        for trigger in [RunTrigger.sweep, .autopilot] {
            let applied = config.permissions(for: repository, trigger: trigger)
            #expect(applied.mode == .auto && applied.sandbox, "\(trigger)")
        }
    }

    @Test func aRepositorysRestrictedModeHoldsAutopilotsAutoBack() throws {
        let config = try decode("""
        agents:
          permissions: { mode: standard }
        repositories:
          - name: org/repo
            permissions: { mode: restricted }
            autopilot: { enabled: true }
        """)
        #expect(config.permissions(for: config.repositories[0], trigger: .autopilot).mode == .restricted)
        #expect(config.permissions(for: nil, trigger: .autopilot).mode == .auto)
    }
}

@Suite struct AutomaticPermissionsShownTests {
    @Test func theCapNamesTheLayerThatHeldAutopilotBack() throws {
        let config = try decode("""
        agents:
          permissions: { mode: standard }
        repositories:
          - name: org/own
            permissions: { mode: restricted }
          - name: org/follows
        autopilot:
          permissions: { mode: auto }
        """)
        let own = config.automaticPermissions(for: config.repositories[0])
        #expect(own.note == "restricted, the repository's; autopilot asked for auto")
        #expect(own.manualFrom == .repository && own.askedFrom == .global)
        // Nothing held it back, so there is no note, only where the mode came from.
        let follows = config.automaticPermissions(for: config.repositories[1])
        #expect(follows.note == nil && follows.manualFrom == .global)
    }

    @Test func aGlobalModeThatHoldsItBackIsNamedAsTheGlobalOne() throws {
        let config = try decode("""
        agents:
          permissions: { mode: restricted }
        """)
        let global = config.automaticPermissions(for: nil)
        #expect(global.note == "restricted, the global one; autopilot asked for auto")
        #expect(global.config.mode == .restricted)
    }

    @Test func allowAllReadsAsWordsInASentence() throws {
        let config = try decode("""
        agents:
          permissions: { mode: auto }
        autopilot:
          permissions: { mode: allowAll }
        """)
        #expect(try #require(config.automaticPermissions(for: nil).note).hasSuffix("autopilot asked for allow all"))
    }

    @Test func theLinesSayWhatRunsAndWhereAutopilotsModeCameFrom() throws {
        let config = try decode("""
        agents:
          permissions: { mode: standard }
        autopilot:
          permissions: { mode: auto }
        repositories:
          - name: org/own
            autopilot: { enabled: true, permissions: { mode: standard } }
          - name: org/plain
            autopilot: { enabled: true }
        """)
        let own = config.automaticPermissions(for: config.repositories[0])
        #expect(own.lines == [
            "Automatic reviews run in standard mode, with Sandbox commands off.",
            "The mode is this repository's autopilot setting.",
        ])
        let plain = config.automaticPermissions(for: config.repositories[1])
        #expect(plain.lines == [
            "Automatic reviews run in auto mode, with Sandbox commands off.",
            "The mode is autopilot's own setting, in Settings → General.",
        ])
    }

    @Test func aCappedModeIsSaidInPlaceOfItsSource() throws {
        let config = try decode("""
        agents:
          permissions: { mode: restricted }
        repositories:
          - name: org/repo
            autopilot: { enabled: true }
        """)
        let lines = config.automaticPermissions(for: config.repositories[0]).lines
        #expect(lines.first == "Automatic reviews run in restricted mode, with Sandbox commands off.")
        #expect(lines.contains("Held back: restricted, the global one; autopilot asked for auto."))
        #expect(!lines.contains { $0.hasPrefix("The mode is") })
    }

    @Test func aSandboxTheUsersOwnLayerTurnedOnIsSaidToBeTheirs() throws {
        let config = try decode("""
        agents:
          permissions: { mode: standard, sandbox: true }
        repositories:
          - name: org/repo
            autopilot: { enabled: true }
          - name: org/asked
            autopilot: { enabled: true, permissions: { sandbox: true } }
        """)
        let theirs = config.automaticPermissions(for: config.repositories[0])
        #expect(theirs.config.sandbox)
        #expect(theirs.lines.contains("Sandbox commands is on because a review you start has it on."))
        let asked = config.automaticPermissions(for: config.repositories[1])
        #expect(asked.config.sandbox)
        #expect(!asked.lines.contains { $0.contains("because a review you start") })
    }

    @Test func anEditNotYetSavedIsWhatIsResolvedNotWhatTheFileHolds() throws {
        let config = try decode("""
        agents:
          permissions: { mode: standard }
        repositories:
          - name: org/repo
            autopilot: { enabled: true }
        """)
        var draft = config.repositories[0]
        draft.permissions.mode = .restricted
        draft.autopilot.permissions.mode = .allowAll
        #expect(config.automaticPermissions(for: draft).config.mode == .restricted)
        #expect(config.automaticPermissions(for: config.repositories[0]).config.mode == .auto)
    }

    @Test func theLaunchAndTheDisplayAgree() throws {
        let config = try decode("""
        agents:
          permissions: { mode: standard, sandbox: true }
        autopilot:
          permissions: { mode: auto }
        repositories:
          - name: org/repo
            permissions: { mode: restricted }
            autopilot: { enabled: true }
          - name: org/other
            autopilot: { enabled: true }
        """)
        for repository in config.repositories {
            for trigger in [RunTrigger.sweep, .autopilot] {
                #expect(config.permissions(for: repository, trigger: trigger) == config.automaticPermissions(for: repository).config)
            }
        }
    }

    @Test func aToolWithoutWhatWasAskedForSaysSoForAutopilotsOwnMode() throws {
        let config = try decode("""
        agents:
          permissions: { mode: standard }
        autopilot:
          permissions: { mode: auto, sandbox: true }
        """)
        let automatic = config.automaticPermissions(for: nil)
        #expect(automatic.support(for: .claude).notes.isEmpty)
        #expect(try #require(automatic.support(for: .copilot).notes.first).contains("Network not blocked"))
        // Cursor takes its sandbox with auto, so with both it needs no note.
        #expect(automatic.support(for: .cursor).notes.isEmpty)
        let grok = automatic.support(for: .grok)
        #expect(grok.notes.contains("Sandbox not available for Grok Build."))
        #expect(grok.notes.contains { $0.contains("hasn't been verified") })
        // Cursor's auto alone doesn't hold deny rules: where autopilot has no sandbox, it says it runs as standard.
        let bare = try decode("agents:\n  permissions: { mode: standard }\n").automaticPermissions(for: nil)
        #expect(try #require(bare.support(for: .cursor).notes.first).contains("runs as standard"))
    }

    @Test func theNotesLeaveOutTheCommandRulesSettingsToolsAlreadyShows() throws {
        var config = try decode("agents:\n  permissions: { mode: standard }\n")
        config.agents.permissions.deniedCommands = ["gh pr create"]
        let notes = config.automaticPermissions(for: nil).support(for: .copilot).notes
        #expect(!notes.contains { $0.contains("gh pr create") })
    }

    @Test func theToolAnAutomaticReviewRunsIsTheRunsOwnFirstThenTheRepositorysThenTheHarnessesThenTheDefault() throws {
        let config = try decode("""
        agents:
          default: copilot
        repositories:
          - name: org/autopilot
            autopilot: { enabled: true, agent: grok }
            agentOverrides: { agent: cursor }
          - name: org/repo
            autopilot: { enabled: true }
            agentOverrides: { agent: cursor }
          - name: org/default
            autopilot: { enabled: true }
        """)
        let repositories = config.repositories
        #expect(config.automaticAgent(for: repositories[0]) == .grok)
        #expect(config.automaticAgent(for: repositories[1]) == .cursor)
        #expect(config.automaticAgent(for: repositories[2]) == .copilot)
        // A harness's own tool comes after the repository's, so only the default gives way to it.
        let harness = SettingsOverride(agent: .claude)
        #expect(config.automaticAgent(for: repositories[1], harness: harness) == .cursor)
        #expect(config.automaticAgent(for: repositories[2], harness: harness) == .claude)
    }
}

@Suite struct AgentPermissionSupportTests {
    @Test func claudeKeepsAutoAndTheSandboxWithTheNetworkBlockedAndItsOwnTemp() {
        let plain = AgentPermissionSupport.resolve(.claude, mode: .auto, sandbox: false)
        #expect(plain.mode == .auto && !plain.sandbox && plain.notes.isEmpty)
        let sandboxed = AgentPermissionSupport.resolve(.claude, mode: .auto, sandbox: true)
        #expect(sandboxed.mode == .auto && sandboxed.sandbox && sandboxed.networkBlocked && sandboxed.notes.isEmpty)
        #expect(!sandboxed.ownTemp)
        #expect(AgentPermissionSupport.resolve(.claude, mode: .standard, sandbox: true).sandbox)
    }

    @Test func copilotKeepsAutoAndItsSandboxLeavesTheNetworkOpen() throws {
        let sandboxed = AgentPermissionSupport.resolve(.copilot, mode: .auto, sandbox: true)
        #expect(sandboxed.mode == .auto && sandboxed.sandbox && !sandboxed.networkBlocked && sandboxed.ownTemp)
        #expect(try #require(sandboxed.notes.first).contains("Network not blocked"))
        #expect(AgentPermissionSupport.resolve(.copilot, mode: .auto, sandbox: false).notes.isEmpty)
    }

    @Test func cursorHoldsDenyRulesInAutoOnlyWithTheSandboxSoWithoutOneItRunsAsStandard() throws {
        let alone = AgentPermissionSupport.resolve(.cursor, mode: .auto, sandbox: false)
        #expect(alone.mode == .standard && !alone.sandbox)
        #expect(try #require(alone.notes.first).contains("runs as standard"))
        let both = AgentPermissionSupport.resolve(.cursor, mode: .auto, sandbox: true)
        #expect(both.mode == .auto && both.sandbox && both.networkBlocked && both.ownTemp && both.notes.isEmpty)
        let standard = AgentPermissionSupport.resolve(.cursor, mode: .standard, sandbox: true)
        #expect(standard.mode == .standard && !standard.sandbox)
        #expect(try #require(standard.notes.first).contains("Sandbox not available for Cursor"))
    }

    @Test func grokRunsAutoAsStandardAndHasNoSandboxSwitch() throws {
        let result = AgentPermissionSupport.resolve(.grok, mode: .auto, sandbox: true)
        #expect(result.mode == .standard && !result.sandbox)
        #expect(result.notes.contains("Sandbox not available for Grok Build."))
        #expect(result.notes.contains { $0.contains("hasn't been verified") })
        #expect(AgentPermissionSupport.resolve(.grok, mode: .standard, sandbox: false).notes.isEmpty)
    }

    @Test func restrictedAndAllowAllAreEveryToolsOwnWhateverTheSandbox() {
        for kind in AgentKind.allCases {
            #expect(AgentPermissionSupport.resolve(kind, mode: .restricted, sandbox: false).mode == .restricted)
            #expect(AgentPermissionSupport.resolve(kind, mode: .allowAll, sandbox: false).mode == .allowAll)
        }
    }
}

@Suite struct AutoAndSandboxFlagTests {
    private func request(_ mode: SessionMode, permissions: LaunchPermissions) -> LaunchRequest {
        var request = LaunchRequest(
            mode: mode, worktree: "/w", prompt: "go", model: nil, effort: "default", context: "default",
            deniedCommands: ["gh"], extraArgs: [], sessionID: "S"
        )
        request.permissions = permissions
        return request
    }

    private func permissions(_ mode: PermissionMode, sandbox: Bool = false) -> LaunchPermissions {
        var permissions = LaunchPermissions(mode: mode)
        permissions.sandbox = sandbox
        return permissions
    }

    @Test func claudeAutoNamesItsModeAndInAHeadlessRunRefusesWhatItWouldAsk() throws {
        let headless = try ClaudeAdapter().arguments(request(.headless, permissions: permissions(.auto)))
        #expect(headless.contains(["--permission-mode", "auto", "--permission-prompts", "none"]))
        #expect(!headless.contains("--dangerously-skip-permissions"))
        #expect(headless.contains("--disallowedTools"))
        let terminal = try ClaudeAdapter().arguments(request(.interactive, permissions: permissions(.auto)))
        #expect(terminal.contains(["--permission-mode", "auto"]))
        #expect(!terminal.contains("--permission-prompts"))
        #expect(!headless.contains("--settings"))
    }

    @Test func claudesEffortIsPinnedInTheOneSettingsBlockSoNoVariableOrUserSettingBeatsIt() throws {
        var chosen = request(.headless, permissions: permissions(.auto, sandbox: true))
        chosen.effort = "high"
        for arguments in [try ClaudeAdapter().arguments(chosen), try ClaudeAdapter().resumeArguments(sessionID: "S", chosen)] {
            #expect(arguments.count { $0 == "--settings" } == 1)
            let index = try #require(arguments.firstIndex(of: "--settings"))
            let json = try #require(JSONSerialization.jsonObject(with: Data(arguments[index + 1].utf8)) as? [String: [String: Any]])
            #expect(json["env"] as? [String: String] == ["CLAUDE_CODE_EFFORT_LEVEL": "high"])
            #expect(json["sandbox"]?["enabled"] as? Bool == true)
            #expect(arguments.contains(["--effort", "high"]))
        }
        // Without the sandbox the block holds the effort alone, and with neither there is none.
        chosen.permissions = permissions(.standard)
        let plain = try ClaudeAdapter().arguments(chosen)
        let index = try #require(plain.firstIndex(of: "--settings"))
        #expect(plain[index + 1] == #"{"env":{"CLAUDE_CODE_EFFORT_LEVEL":"high"}}"#)
        #expect(!(try ClaudeAdapter().arguments(request(.headless, permissions: permissions(.standard)))).contains("--settings"))
    }

    @Test func claudesSandboxIsASettingsBlockThatBlocksTheNetworkAndTheWayOut() throws {
        let arguments = try ClaudeAdapter().arguments(request(.headless, permissions: permissions(.auto, sandbox: true)))
        let index = try #require(arguments.firstIndex(of: "--settings"))
        let json = try #require(JSONSerialization.jsonObject(with: Data(arguments[index + 1].utf8)) as? [String: [String: Any]])
        let sandbox = try #require(json["sandbox"])
        #expect(sandbox["enabled"] as? Bool == true)
        #expect(sandbox["allowUnsandboxedCommands"] as? Bool == false)
        #expect(sandbox["failIfUnavailable"] as? Bool == true)
        #expect((sandbox["network"] as? [String: [String]])?["deniedDomains"] == ["*"])
        #expect(arguments.contains(["--permission-mode", "auto"]))
        let standard = try ClaudeAdapter().arguments(request(.headless, permissions: permissions(.standard, sandbox: true)))
        #expect(standard.contains("--dangerously-skip-permissions") && standard.contains("--settings"))
    }

    @Test func copilotAutoIsAssistedApprovalInAHeadlessRunAndAskingInATerminal() throws {
        let headless = try CopilotAdapter().arguments(request(.headless, permissions: permissions(.auto)))
        #expect(headless.contains("--allow-all-tools") && headless.contains("--assisted-approval"))
        let terminal = try CopilotAdapter().arguments(request(.interactive, permissions: permissions(.auto)))
        #expect(!terminal.contains("--allow-all-tools") && !terminal.contains("--assisted-approval") && !terminal.contains("--allow-all"))
        #expect(terminal.contains(["--deny-tool", "shell(gh:*)"]))
        #expect(!headless.contains("--sandbox"))
        #expect(try CopilotAdapter().arguments(request(.headless, permissions: permissions(.auto, sandbox: true))).contains("--sandbox"))
    }

    @Test func cursorAutoIsItsClassifierWithoutForceAndTheSandboxOnlyWithIt() throws {
        let both = try CursorAdapter().arguments(request(.headless, permissions: permissions(.auto, sandbox: true)))
        #expect(both.contains("--auto-review") && !both.contains("--force"))
        #expect(both.contains(["--sandbox", "enabled"]))
        let alone = try CursorAdapter().arguments(request(.headless, permissions: permissions(.auto)))
        #expect(alone.contains("--force") && !alone.contains("--auto-review") && !alone.contains("--sandbox"))
        let standard = try CursorAdapter().arguments(request(.headless, permissions: permissions(.standard, sandbox: true)))
        #expect(standard.contains("--force") && !standard.contains("--sandbox"))
        #expect(try CursorAdapter().arguments(request(.headless, permissions: permissions(.restricted))).contains("--force") == false)
    }

    @Test func grokAutoRunsAsStandardAndNeverGetsAGenericSandboxFlag() throws {
        let arguments = try GrokAdapter().arguments(request(.headless, permissions: permissions(.auto, sandbox: true)))
        #expect(arguments.contains("--always-approve"))
        #expect(!arguments.contains("--sandbox"))
        #expect(!arguments.contains("auto"))
    }

    @Test func aResumedSessionIsStartedTheSameWay() throws {
        let claude = try ClaudeAdapter().resumeArguments(sessionID: "OLD", request(.interactive, permissions: permissions(.auto, sandbox: true)))
        #expect(claude.contains(["--permission-mode", "auto"]) && claude.contains("--settings"))
        let cursor = try CursorAdapter().resumeArguments(sessionID: "OLD", request(.interactive, permissions: permissions(.auto, sandbox: true)))
        #expect(cursor.contains("--auto-review") && cursor.contains(["--sandbox", "enabled"]))
    }

    @Test func theLaunchTakesTheSandboxSwitchFromTheConfig() {
        var config = PermissionsConfig()
        #expect(!LaunchPermissions(config).sandbox)
        config.sandbox = true
        #expect(LaunchPermissions(config).sandbox)
    }
}

@Suite struct ReviewContractPermissionTests {
    private let harness = Harness(id: "h", name: "H", body: "\nDo the review.\n\n")

    /// The prompt with each run of white space as one space, as it reads: the sections wrap their lines.
    private func prompt(refusals: Bool = false, sandbox: PromptRenderer.Parameters.Sandbox? = nil, brief: Bool = true) -> String {
        var parameters = PromptRenderer.Parameters.sample
        parameters.refusals = refusals
        parameters.sandbox = sandbox
        parameters.brief = brief
        return PromptRenderer.render(harness, parameters).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @Test func aReviewWithNeitherGetsNeitherSection() {
        let text = prompt()
        #expect(!text.contains("## Refused commands") && !text.contains("## Sandbox"))
    }

    @Test func inAutoTheReviewIsToldNotToWorkAroundARefusal() {
        let text = prompt(refusals: true)
        #expect(text.contains("## Refused commands"))
        #expect(text.contains("A safety check may refuse a command. Don't retry it in another form or work around it."))
        #expect(!text.contains("## Sandbox"))
    }

    @Test func theSandboxSectionSaysNoNetworkOnlyWhereTheSandboxBlocksIt() {
        let blocked = prompt(sandbox: .init(networkBlocked: true))
        #expect(blocked.contains("Shell commands run in a sandbox: no network, writes only inside this worktree and in `$TMPDIR`, which is a scratch"))
        #expect(blocked.contains("Put temporary files there, never in `/tmp`."))
        let open = prompt(sandbox: .init(networkBlocked: false))
        #expect(open.contains("Shell commands run in a sandbox: writes only inside this worktree and in `$TMPDIR`, which is a scratch"))
        #expect(!open.contains("no network"))
    }

    @Test func aToolWhoseTempFolderIsNotThereAlonesIsNotToldItIsAScratchFolderForTheReview() {
        let text = prompt(sandbox: .init(networkBlocked: true, ownTemp: false))
        #expect(text.contains("writes only inside this worktree and in `$TMPDIR`. Put temporary files there."))
        #expect(!text.contains("scratch folder for this review") && !text.contains("never in `/tmp`"))
    }

    @Test func theSectionsFollowTheBriefAndComeBeforeTheFindingsFile() throws {
        let text = prompt(refusals: true, sandbox: .init(networkBlocked: true))
        let pieces = ["## Change Brief", "## Refused commands", "## Sandbox", "## Findings file"]
        let starts = try pieces.map { try #require(text.range(of: $0)).lowerBound }
        #expect(starts == starts.sorted())
        let noBrief = prompt(refusals: true, sandbox: .init(networkBlocked: true), brief: false)
        #expect(!noBrief.contains("## Change Brief"))
        #expect(noBrief.contains("## Refused commands") && noBrief.contains("## Sandbox"))
        #expect(text.contains("If a command fails because of the sandbox, don't work around it."))
        #expect(text.contains("Say in the summary what you couldn't check, and review from the code."))
    }
}

@Suite(.serialized) struct SandboxedRunTests {
    private func world(
        agent: AgentKind, mode: PermissionMode, sandbox: Bool, autopilot: AutopilotPermissions? = nil, repository: PermissionsOverride? = nil
    ) async throws -> RunWorld {
        let world = try await RunWorld()
        try await world.config.update {
            $0.agents.defaultAgent = agent
            switch agent {
            case .copilot: $0.agents.copilot.binary = fakeAgent
            case .cursor: $0.agents.cursor.binary = fakeAgent
            case .claude: $0.agents.claude.binary = fakeAgent
            case .grok: $0.agents.grok.binary = fakeAgent
            }
            $0.agents.permissions.mode = mode
            $0.agents.permissions.sandbox = sandbox
            if let autopilot { $0.autopilot.permissions = autopilot }
            if let repository { $0.repositories[0].permissions = repository }
        }
        return world
    }

    private func terminal(_ world: RunWorld, trigger: RunTrigger = .manual) async throws -> TerminalLaunch {
        var request = RunRequest(prKey: world.key())
        request.trigger = trigger
        guard case .terminal(let launch) = try await world.coordinator.start(request) else {
            throw RunError("expected a terminal launch")
        }
        return launch
    }

    private func prompt(_ world: RunWorld, _ launch: TerminalLaunch) throws -> String {
        let text = try String(contentsOf: world.directory(launch.runID).appending(path: "prompt.md"), encoding: .utf8)
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @Test func aToolThatTakesTMPDIRGetsAScratchFolderOfTheRunsOwnWithItsRealPath() async throws {
        let world = try await world(agent: .copilot, mode: .auto, sandbox: true)
        let launch = try await terminal(world)
        let temp = try #require(launch.environment["TMPDIR"])
        let folder = world.directory(launch.runID).appending(path: "scratch")
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(temp == folder.resolvingSymlinksInPath().path)
        #expect(launch.arguments.contains("--sandbox"))
        let text = try prompt(world, launch)
        #expect(text.contains("## Sandbox"))
        #expect(!text.contains("no network"))
        #expect(text.contains("which is a scratch folder for this review"))
    }

    @Test func theScratchFolderGoesWhenTheRunEnds() async throws {
        let world = try await world(agent: .copilot, mode: .auto, sandbox: true)
        let launch = try await terminal(world)
        let folder = world.directory(launch.runID).appending(path: "scratch")
        try Data("x".utf8).write(to: folder.appending(path: "tool-temp"))
        await world.coordinator.terminalEnded(runID: launch.runID, exitStatus: 0)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func claudeSetsItsOwnTMPDIRSoNoScratchFolderIsMadeAndThePromptDoesntSayThereIsOne() async throws {
        let world = try await world(agent: .claude, mode: .auto, sandbox: true)
        let launch = try await terminal(world)
        #expect(launch.environment["TMPDIR"] == nil)
        #expect(!FileManager.default.fileExists(atPath: world.directory(launch.runID).appending(path: "scratch").path))
        #expect(launch.arguments.contains("--settings"))
        let text = try prompt(world, launch)
        #expect(text.contains("## Sandbox") && text.contains("no network"))
        #expect(!text.contains("scratch folder for this review"))
    }

    @Test func withoutTheSandboxThereIsNoScratchFolderTMPDIRIsLeftAloneAndThePromptHasNoSandboxSection() async throws {
        let world = try await world(agent: .copilot, mode: .standard, sandbox: false)
        let launch = try await terminal(world)
        #expect(launch.environment["TMPDIR"] == nil)
        #expect(!FileManager.default.fileExists(atPath: world.directory(launch.runID).appending(path: "scratch").path))
        let text = try prompt(world, launch)
        #expect(!text.contains("## Sandbox") && !text.contains("## Refused commands"))
    }

    @Test func aToolThatTakesTheSandboxOnlyInAutoIsNotToldItsCommandsAreSandboxedOutsideIt() async throws {
        let world = try await world(agent: .cursor, mode: .standard, sandbox: true)
        let launch = try await terminal(world)
        #expect(!launch.arguments.contains("--sandbox") && launch.arguments.contains("--force"))
        #expect(launch.environment["TMPDIR"] == nil)
        let text = try prompt(world, launch)
        #expect(!text.contains("## Sandbox") && !text.contains("## Refused commands"))
    }

    @Test func autoGivesTheReviewTheRefusedCommandsSection() async throws {
        let world = try await world(agent: .claude, mode: .auto, sandbox: false)
        let launch = try await terminal(world)
        #expect(launch.arguments.contains(["--permission-mode", "auto"]))
        #expect(try prompt(world, launch).contains("## Refused commands"))
    }

    @Test func anAutomaticReviewIsCappedByTheRepositorysOwnMode() async throws {
        let world = try await world(
            agent: .claude, mode: .standard, sandbox: false, autopilot: .init(mode: .auto),
            repository: PermissionsOverride(mode: .restricted)
        )
        let launch = try await terminal(world, trigger: .autopilot)
        #expect(launch.arguments.contains(["--permission-mode", "default"]))
        #expect(!launch.arguments.contains("auto"))
        #expect(!(try prompt(world, launch)).contains("## Refused commands"))
    }

    @Test func anAutomaticReviewAsksForAutoWhereTheUsersOwnIsStandard() async throws {
        let world = try await world(agent: .claude, mode: .standard, sandbox: false, autopilot: .init(mode: .auto, sandbox: true))
        let manual = try await terminal(world)
        #expect(manual.arguments.contains("--dangerously-skip-permissions") && !manual.arguments.contains { $0.contains(#""sandbox""#) })
        await world.coordinator.terminalEnded(runID: manual.runID, exitStatus: 0)
        let automatic = try await terminal(world, trigger: .autopilot)
        #expect(automatic.arguments.contains(["--permission-mode", "auto"]) && automatic.arguments.contains { $0.contains(#""sandbox""#) })
    }
}

@Suite(.serialized) struct TakeOverTests {
    @Test func aRunningBackgroundReviewContinuesInATerminalAndCountsAsAttendedFromThen() async throws {
        let world = try await RunWorld()
        try await world.fake("lingers")
        let request = RunRequest(prKey: world.key(), overrides: SettingsOverride(mode: .headless), attended: false, trigger: .autopilot)
        let id = try await world.coordinator.start(request).runID
        _ = try await world.wait(id) { $0.status == .running && $0.sessionId != nil }
        let launch = try await world.coordinator.takeOver(runID: id)
        #expect(launch.runID == id)
        #expect(launch.arguments.prefix(1) == ["--resume"])
        let run = try #require(try await world.state.run(id))
        #expect(run.isResumed && run.wasAttended)
        #expect(run.trigger == .autopilot)
        #expect(run.beforeResume?.status == .cancelled)
        #expect(await world.coordinator.openSessions().map(\.runID) == [id])
        await world.coordinator.terminalEnded(runID: id, exitStatus: 0)
    }

    @Test func aReviewThatIsntRunningCantBeTakenOver() async throws {
        let world = try await RunWorld()
        let id = try await world.headless()
        _ = try await world.wait(id)
        try await world.idle()
        await #expect(throws: RunError.self) { try await world.coordinator.takeOver(runID: id) }
        await #expect(throws: RunError.self) { try await world.coordinator.takeOver(runID: "nope") }
    }

    @Test func untilTheToolHasGivenASessionThereIsNothingToContinue() async throws {
        let world = try await RunWorld()
        try await world.fake("slow")
        let id = try await world.headless()
        // The model is only known from the stream's first line, which gives the session in the same step. Until it is
        // read, the run would take the session back after it is cleared here.
        _ = try await world.wait(id) { $0.status == .running && $0.modelReported != nil }
        _ = try await world.state.modifyRun(id) { $0.sessionId = nil }
        await #expect(throws: RunError.self) { try await world.coordinator.takeOver(runID: id) }
        // Nothing was stopped by the refusal.
        #expect(try await world.state.run(id)?.status == .running)
        await world.coordinator.cancel(runID: id)?.value
    }
}

private let copilotStream = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../Fixtures/copilot-stream.jsonl")
    .standardizedFileURL

/// A headless Copilot 1.0.124 run that made one shell call, captured with `--output-format json` and trimmed of what has no
/// bearing here (the loaded skills, instructions and servers).
@Suite struct CopilotHeadlessViewTests {
    private func lines() throws -> [Data] {
        try String(contentsOf: copilotStream, encoding: .utf8).split(separator: "\n").map { Data($0.utf8) }
    }

    @Test func theViewHasTheAnswerAndOneLineForTheToolCallAndNothingElse() throws {
        var outcome = HeadlessOutcome()
        let shown = try lines().compactMap { CopilotAdapter().consume($0, into: &outcome) }
        #expect(shown == [
            "Session started",
            "▸ bash: ls && git status --short",
            "I saw `a.txt` in the folder and `a.txt` as an untracked file.",
            "Finished",
        ])
    }

    @Test func theViewKeepsTheSessionTheModelAndTheFinalAnswer() throws {
        var outcome = HeadlessOutcome()
        for line in try lines() { _ = CopilotAdapter().consume(line, into: &outcome) }
        #expect(outcome.sessionID == "56fcdb0a-ebb7-43ee-990c-c80751fcef95")
        #expect(outcome.modelReported == "mai-code-2-flash")
        #expect(outcome.finalMessage == "I saw `a.txt` in the folder and `a.txt` as an untracked file.")
        #expect(outcome.deniedCount == 0)
    }

    @Test func aFencedFindingsBlockInTheAnswerIsStillTheFinalMessage() {
        var outcome = HeadlessOutcome()
        let block = "```prpatrol-findings\\n{}\\n```"
        let line = #"{"type":"assistant.message","data":{"model":"m","content":"Done.\n\#(block)"}}"#
        #expect(CopilotAdapter().consume(Data(line.utf8), into: &outcome)?.hasPrefix("Done.") == true)
        #expect(outcome.finalMessage?.contains("prpatrol-findings") == true)
    }

    @Test func aRefusedAndAFailedToolEachGetALineAndOnlyARefusalCounts() {
        var outcome = HeadlessOutcome()
        let refused = #"{"type":"tool.execution_complete","data":{"success":false,"error":{"message":"Permission denied because no interactive user response was available"}}}"#
        let failed = #"{"type":"tool.execution_complete","data":{"success":false,"error":{"message":"exit 1"}}}"#
        #expect(CopilotAdapter().consume(Data(refused.utf8), into: &outcome)?.hasPrefix("A command was refused") == true)
        #expect(CopilotAdapter().consume(Data(failed.utf8), into: &outcome) == "✗ exit 1")
        #expect(outcome.deniedCount == 1)
    }

    @Test func aLineThatIsNotJSONIsShownAsItIs() {
        var outcome = HeadlessOutcome()
        #expect(CopilotAdapter().consume(Data("warning: something".utf8), into: &outcome) == "warning: something")
    }
}
