import Foundation
import Testing
@testable import PRPatrolCore

private func problems(in yaml: String) -> String {
    do {
        _ = try ConfigCodec.decode(yaml)
        return ""
    } catch {
        return error.localizedDescription
    }
}

@Suite struct ConfigCodecTests {
    @Test func firstRunTemplateMatchesTheDefaults() throws {
        #expect(try ConfigCodec.decode(ConfigTemplate.text) == Config())
    }

    @Test func readsEffortRecordsAndTheGrokTool() throws {
        let config = try ConfigCodec.decode("""
        agents:
          default: grok
          grok: { orchestrator: { model: grok-4.7 } }
          copilot:
            modelEfforts:
              - { model: "gpt-7*", efforts: [low, high] }
              - { model: tiny, efforts: [] }
        """)
        #expect(config.agents.defaultAgent == .grok)
        #expect(config.agents.grok.orchestrator.model == "grok-4.7")
        #expect(config.agents.copilot.modelEfforts == [
            ModelEfforts(model: "gpt-7*", efforts: ["low", "high"]), ModelEfforts(model: "tiny", efforts: []),
        ])
        #expect(try ConfigCodec.decode(ConfigCodec.encode(config)) == config)
    }

    @Test func aRepositoryFollowsTheDefaultHarnessUnlessItChoosesItsOwn() throws {
        let config = try ConfigCodec.decode("""
        review: { defaultHarness: recheck }
        repositories:
          - { name: org/follows }
          - { name: org/own, defaultHarness: deep-review }
          - { name: org/same, defaultHarness: recheck }
        """)
        #expect(config.repositories.map(\.defaultHarness) == [nil, "deep-review", "recheck"])
        #expect(config.repositories.map(config.defaultHarness(for:)) == ["recheck", "deep-review", "recheck"])
        #expect(try ConfigCodec.decode(ConfigCodec.encode(config)) == config)
    }

    @Test func aFileFromBeforeTheDefaultHarnessFollowsItWhereItNamedTheOldDefault() throws {
        // Every repository named a harness then, because the whole configuration was written out.
        let config = try ConfigCodec.decode("""
        review: { mode: headless }
        repositories:
          - { name: org/old, defaultHarness: deep-review }
          - { name: org/chosen, defaultHarness: recheck }
        """)
        #expect(config.repositories.map(\.defaultHarness) == [nil, "recheck"])
        // Once written again the file says what the default is, so nothing more is changed on reading it.
        let written = try ConfigCodec.encode(config)
        #expect(written.contains("defaultHarness: deep-review"))
        #expect(try ConfigCodec.decode(written).repositories.map(\.defaultHarness) == [nil, "recheck"])
    }

    @Test func checksTheDefaultHarnessButNotOneARepositoryOnlyFollows() {
        #expect(problems(in: "review: { defaultHarness: '../x' }").contains("review.defaultHarness"))
        #expect(problems(in: "repositories: [ { name: org/r, harnesses: [recheck] } ]").isEmpty)
        #expect(problems(in: "review: { defaultHarness: recheck }\nrepositories: [ { name: org/r, harnesses: [recheck], defaultHarness: deep-review } ]").contains("allow-list"))
    }

    @Test func deniedCommandsFromBeforeThePermissionsBlockAreKept() throws {
        let config = try ConfigCodec.decode("agents: { deniedCommands: [gh, rm] }")
        #expect(config.agents.permissions.deniedCommands == ["gh", "rm"])
        #expect(try ConfigCodec.decode(ConfigCodec.encode(config)) == config)
        let both = try ConfigCodec.decode("agents: { deniedCommands: [rm], permissions: { deniedCommands: [gh] } }")
        #expect(both.agents.permissions.deniedCommands == ["gh"])
    }

    @Test func aRepositoryReplacesOnlyThePartsOfThePermissionsItNames() throws {
        let config = try ConfigCodec.decode("""
        agents: { permissions: { mode: restricted, directories: ["~/cache"], deniedCommands: [gh] } }
        repositories:
          - { name: org/r, permissions: { mode: allowAll, urls: [docs.rs] } }
        """)
        let resolved = config.permissions(for: config.repositories[0])
        #expect(resolved.mode == .allowAll)
        #expect(resolved.directories == ["~/cache"])
        #expect(resolved.urls == ["docs.rs"])
        #expect(resolved.deniedCommands == ["gh"])
        #expect(config.permissions(for: nil).mode == .restricted)
        #expect(LaunchPermissions(resolved, home: URL(filePath: "/Users/x")).directories == ["/Users/x/cache"])
        #expect(try ConfigCodec.decode(ConfigCodec.encode(config)) == config)
    }

    @Test func checksPermissionEntries() {
        #expect(problems(in: "agents: { permissions: { directories: [relative/path] } }").contains("absolute"))
        #expect(problems(in: "agents: { permissions: { allowedCommands: ['a,b'] } }").contains("commas"))
        #expect(problems(in: "agents: { permissions: { deniedCommands: [''] } }").contains("empty"))
        #expect(problems(in: "repositories: [ { name: org/r, permissions: { urls: ['two words'] } } ]").contains("site"))
        #expect(problems(in: "repositories: [ { name: org/r, permissions: { mode: restricted } } ]").isEmpty)
    }

    @Test func rejectsEffortRecordsThatCouldNotBeUsed() {
        #expect(problems(in: "agents: { claude: { modelEfforts: [ { model: x, efforts: [--yolo] } ] } }").contains("hyphen"))
        #expect(problems(in: "agents: { claude: { modelEfforts: [ { model: ' ', efforts: [low] } ] } }").contains("needs a model"))
        #expect(problems(in: "agents: { claude: { modelEfforts: [ { model: x } ] } }").contains("efforts"))
    }

    @Test func readsWhatTheAgentsTextMayCarryAndChecksTheImageDomains() throws {
        let config = try ConfigCodec.decode("review: { allowMentions: false, imageDomains: [img.example.com, Example.org] }")
        #expect(config.review.safeguards == SafeguardPolicy(mentions: false, imageDomains: ["img.example.com", "Example.org"]))
        #expect(Config().review.allowMentions && Config().review.imageDomains.isEmpty)
        for entry in ["https://example.com", "example.com/images", "example.com:443", "*.example.com", ""] {
            #expect(problems(in: "review: { imageDomains: ['\(entry)'] }").contains("review.imageDomains"), "\(entry)")
        }
    }

    @Test func omittedSettingsKeepTheirDefaults() throws {
        let config = try ConfigCodec.decode("""
        pollIntervalMinutes: 5
        repositories:
          - name: org/repo
        """)
        #expect(config.pollIntervalMinutes == 5)
        #expect(config.review == ReviewConfig())
        #expect(config.agents.permissions.deniedCommands == ["gh", "curl", "wget", "git push"])
        let repository = try #require(config.repositories.first)
        #expect(repository.host == "github.com")
        #expect(repository.requiredLabels == ["ready for review"])
        #expect(repository.skipDrafts)
    }

    @Test func readsHostsAndRepositoryOverrides() throws {
        let config = try ConfigCodec.decode("""
        github:
          hosts:
            - host: github.com
            - host: github.example.com
              auth: keychainToken
        agents:
          default: claude
          cursor:
            binary: ~/.local/bin/cursor-agent
            orchestrator: { model: some-slug }
        repositories:
          - name: org/repo
            host: github.example.com
            labelMatch: any
            agentOverrides:
              agent: cursor
              orchestrator: { effort: low }
              postMode: triage
        """)
        #expect(config.github.hosts.map(\.auth) == [.ghCLI, .keychainToken])
        #expect(config.agents.defaultAgent == .claude)
        #expect(config.agents.cursor.orchestrator.model == "some-slug")
        #expect(config.agents.cursor.orchestrator.effort == "high")
        let overrides = try #require(config.repositories.first).agentOverrides
        #expect(overrides.agent == .cursor)
        #expect(overrides.orchestrator?.effort == "low")
        #expect(overrides.postMode == .triage)
    }

    @Test func grokOptInsAreOffUnlessSetAndCheckedWhenRead() throws {
        let plain = try ConfigCodec.decode("repositories:\n  - name: org/repo\n")
        #expect(plain.repositories[0].grok == GrokSettings())
        let set = try ConfigCodec.decode("""
        repositories:
          - name: org/repo
            grok: { trust: true, hardened: true, sandbox: strict }
        """)
        #expect(set.repositories[0].grok == GrokSettings(trust: true, hardened: true, sandbox: "strict"))
        #expect(problems(in: "repositories:\n  - name: org/repo\n    grok: { turst: true }\n").contains("turst"))
        var config = Config()
        var repository = RepositoryConfig(name: "org/repo")
        repository.grok.sandbox = "off; rm"
        config.repositories = [repository]
        #expect(ConfigValidator.problems(in: config).contains { $0.contains("grok.sandbox") })
        repository.grok.sandbox = "workspace"
        config.repositories = [repository]
        #expect(ConfigValidator.problems(in: config).isEmpty)
    }

    @Test func encodingRoundTrips() throws {
        var config = Config()
        config.agents.claude.orchestrator.model = "opus"
        config.agents.copilot.extraArgs = ["--flag", "yes", "1"]
        var repository = RepositoryConfig(name: "org/repo")
        repository.agentOverrides = SettingsOverride(agent: .claude, mode: .headless)
        config.repositories = [repository]
        #expect(try ConfigCodec.decode(ConfigCodec.encode(config)) == config)
    }

    @Test(arguments: [
        ("pollIntervalMinute: 5", "unknown key \"pollIntervalMinute\""),
        ("review: { postmode: triage }", "review: unknown key \"postmode\""),
        ("review: { postMode: approve }", "review.postMode"),
        ("pollIntervalMinutes: soon", "pollIntervalMinutes"),
        ("repositories: [ { host: github.com } ]", "missing required key \"name\""),
        ("review: [", "Invalid YAML"),
        ("", "config.yaml is empty"),
        ("# only a comment", "config.yaml is empty"),
    ])
    func rejectsMalformedFiles(yaml: String, expected: String) {
        #expect(problems(in: yaml).contains(expected))
    }

    @Test(arguments: [
        ("pollIntervalMinutes: 0", "pollIntervalMinutes"),
        ("review: { maxConcurrent: 0 }", "maxConcurrent"),
        ("agents: { cursor: { binary: cursor-agent } }", "agents.cursor.binary"),
        ("github: { hosts: [] }", "at least one host"),
        ("github: { hosts: [ { host: 'https://github.com' } ] }", "bare host name"),
        ("repositories: [ { name: ../escape } ]", "owner/repo"),
        ("repositories: [ { name: org/.. } ]", "owner/repo"),
        ("repositories: [ { name: org/repo, host: other.example.com } ]", "isn't in github.hosts"),
        ("repositories: [ { name: org/repo }, { name: Org/Repo } ]", "listed twice"),
        ("repositories: [ { name: org/repo, defaultHarness: ../x } ]", "valid harness id"),
        ("repositories: [ { name: org/repo, harnesses: [ quick ], defaultHarness: recheck } ]", "allow-list"),
    ])
    func rejectsInvalidSettings(yaml: String, expected: String) {
        #expect(problems(in: yaml).contains(expected))
    }
}
