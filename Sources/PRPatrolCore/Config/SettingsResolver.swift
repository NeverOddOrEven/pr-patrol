public enum SettingSource: String, Sendable, Equatable {
    case global, harness, repository, run
}

public struct Resolved<Value: Equatable & Sendable>: Equatable, Sendable {
    public var value: Value
    public var source: SettingSource

    public init(_ value: Value, _ source: SettingSource) {
        self.value = value
        self.source = source
    }
}

public struct ResolvedSettings: Equatable, Sendable {
    public var agent: Resolved<AgentKind>
    public var model: Resolved<String?>
    public var effort: Resolved<String>
    public var context: Resolved<String>
    public var mode: Resolved<SessionMode>
    public var postMode: Resolved<PostMode>
}

/// Precedence (SPEC §4): run override, then repository, then harness defaults, then global.
public enum SettingsResolver {
    public static func resolve(
        config: Config,
        harness: SettingsOverride? = nil,
        repository: SettingsOverride? = nil,
        run: SettingsOverride? = nil
    ) -> ResolvedSettings {
        let layers: [(SettingSource, SettingsOverride)] = [
            (.harness, harness), (.repository, repository), (.run, run),
        ].compactMap { source, layer in layer.map { (source, $0) } }

        var agent = Resolved(config.agents.defaultAgent, .global)
        var mode = Resolved(config.review.mode, .global)
        var postMode = Resolved(config.review.postMode, .global)
        // The agent each layer's model settings were written for.
        var owners: [AgentKind] = []
        for (source, layer) in layers {
            if let value = layer.agent { agent = Resolved(value, source) }
            if let value = layer.mode { mode = Resolved(value, source) }
            if let value = layer.postMode { postMode = Resolved(value, source) }
            owners.append(agent.value)
        }

        let defaults = config.agents[agent.value].orchestrator
        var model = Resolved(defaults.model, .global)
        var effort = Resolved(defaults.effort, .global)
        var context = Resolved(defaults.context, .global)
        for ((source, layer), owner) in zip(layers, owners) where owner == agent.value {
            if let value = layer.orchestrator?.model { model = Resolved(value, source) }
            if let value = layer.orchestrator?.effort { effort = Resolved(value, source) }
            if let value = layer.orchestrator?.context { context = Resolved(value, source) }
        }

        return ResolvedSettings(
            agent: agent, model: model, effort: effort, context: context, mode: mode, postMode: postMode
        )
    }
}
