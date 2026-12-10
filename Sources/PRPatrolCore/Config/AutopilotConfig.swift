import Foundation

/// The global defaults for autopilot (SPEC §4): reviews PR Patrol starts on its own, and a sweep's. A repository turns
/// autopilot on, and can replace the settle time, the gate, the harness and the agent.
public struct AutopilotConfig: Codable, Equatable, Sendable {
    /// How long a pull request's content must stay unchanged before it is reviewed, in hours.
    public var settleHours = 4.0
    /// The most automatic reviews started in a local calendar day. Nil is no cap.
    public var dailyLimit: Int?
    /// Hold findings in Ready to Post instead of posting them.
    public var gate = false
    /// Findings with a confidence below this aren't posted with the rest; they wait in Ready to Post. Nil posts all.
    public var confidenceFloor: Double?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case settleHours, dailyLimit, gate, confidenceFloor
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.settleHours, into: &settleHours)
        try values.read(.dailyLimit, into: &dailyLimit)
        try values.read(.gate, into: &gate)
        try values.read(.confidenceFloor, into: &confidenceFloor)
    }
}

/// One repository's autopilot settings. A repository without the block has autopilot off.
public struct RepositoryAutopilot: Codable, Equatable, Sendable {
    public var enabled = false
    public var settleHours: Double?
    public var gate: Bool?
    /// The harness and agent automatic reviews use, for a cheaper first pass. Nil follows the repository's own.
    public var harness: String?
    public var agent: AgentKind?

    public init(enabled: Bool = false) {
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey {
        case enabled, settleHours, gate, harness, agent
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.enabled, into: &enabled)
        try values.read(.settleHours, into: &settleHours)
        try values.read(.gate, into: &gate)
        try values.read(.harness, into: &harness)
        try values.read(.agent, into: &agent)
    }
}

/// What autopilot does in one repository once the repository's settings and the global ones are put together. The
/// repository's value comes first.
public struct EffectiveAutopilot: Equatable, Sendable {
    public var enabled: Bool
    public var settleHours: Double
    public var gate: Bool
    public var confidenceFloor: Double?
    public var dailyLimit: Int?
    /// Nil follows the repository's default harness.
    public var harness: String?
    /// Nil follows the repository's agent settings.
    public var agent: AgentKind?

    public var settleInterval: TimeInterval { settleHours * 3600 }
}

extension Config {
    /// A repository with no autopilot settings of its own uses the global ones, which a sweep relies on.
    public func autopilot(for repository: RepositoryConfig) -> EffectiveAutopilot {
        let own = repository.autopilot
        return EffectiveAutopilot(
            enabled: own.enabled, settleHours: own.settleHours ?? autopilot.settleHours, gate: own.gate ?? autopilot.gate,
            confidenceFloor: autopilot.confidenceFloor, dailyLimit: autopilot.dailyLimit,
            harness: own.harness, agent: own.agent
        )
    }

    public func autopilot(forRepositoryKey key: String) -> EffectiveAutopilot? {
        repositories.first { RepoRef($0).key == key }.map(autopilot(for:))
    }
}
