import Testing
@testable import PRPatrolCore

private func config() -> Config {
    var config = Config()
    config.agents.defaultAgent = .cursor
    config.agents.cursor.orchestrator.model = "cursor-global"
    config.agents.claude.orchestrator.model = "claude-global"
    return config
}

@Suite struct SettingsResolverTests {
    @Test func globalDefaultsApplyOnTheirOwn() {
        let settings = SettingsResolver.resolve(config: config())
        #expect(settings.agent == Resolved(.cursor, .global))
        #expect(settings.model == Resolved("cursor-global", .global))
        #expect(settings.mode == Resolved(.interactive, .global))
        #expect(settings.postMode == Resolved(.comment, .global))
    }

    @Test func laterLayersWinAndReportTheirSource() {
        let settings = SettingsResolver.resolve(
            config: config(),
            harness: SettingsOverride(
                orchestrator: .init(model: "from-harness", effort: "low", context: "long"),
                mode: .headless,
                postMode: .pending
            ),
            repository: SettingsOverride(orchestrator: .init(model: "from-repo", effort: "medium")),
            run: SettingsOverride(orchestrator: .init(model: "from-run"), postMode: .triage)
        )
        #expect(settings.model == Resolved("from-run", .run))
        #expect(settings.effort == Resolved("medium", .repository))
        #expect(settings.context == Resolved("long", .harness))
        #expect(settings.mode == Resolved(.headless, .harness))
        #expect(settings.postMode == Resolved(.triage, .run))
    }

    @Test func modelSettingsForAnotherAgentAreIgnored() {
        let settings = SettingsResolver.resolve(
            config: config(),
            harness: SettingsOverride(agent: .cursor, orchestrator: .init(model: "cursor-slug", effort: "low")),
            repository: SettingsOverride(agent: .claude)
        )
        #expect(settings.agent == Resolved(.claude, .repository))
        #expect(settings.model == Resolved("claude-global", .global))
        #expect(settings.effort == Resolved("high", .global))
    }

    @Test func aLayerWithoutAnAgentBelongsToTheOneBelowIt() {
        // The repository's model was written with the harness's agent in effect.
        let kept = SettingsResolver.resolve(
            config: config(),
            harness: SettingsOverride(agent: .claude),
            repository: SettingsOverride(orchestrator: .init(model: "claude-repo"))
        )
        #expect(kept.model == Resolved("claude-repo", .repository))

        let dropped = SettingsResolver.resolve(
            config: config(),
            repository: SettingsOverride(orchestrator: .init(model: "cursor-repo")),
            run: SettingsOverride(agent: .claude)
        )
        #expect(dropped.model == Resolved("claude-global", .global))
    }

    @Test func returningToAnAgentRestoresItsEarlierSettings() {
        let settings = SettingsResolver.resolve(
            config: config(),
            harness: SettingsOverride(agent: .claude, orchestrator: .init(model: "claude-harness")),
            repository: SettingsOverride(agent: .cursor),
            run: SettingsOverride(agent: .claude)
        )
        #expect(settings.model == Resolved("claude-harness", .harness))
    }
}
