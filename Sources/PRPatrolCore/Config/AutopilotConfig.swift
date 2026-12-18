import Foundation

/// The global defaults for autopilot (SPEC §4): reviews PR Patrol starts on its own, and a sweep's. A repository turns
/// autopilot on, and can replace the settle time, the gate, the harness and the agent.
public struct AutopilotConfig: Codable, Equatable, Sendable {
    /// How long a pull request's content must stay unchanged before it is reviewed, in hours.
    public var settleHours = 4.0
    /// How long a reply to one of PR Patrol's threads must have waited before a follow-up run answers it, in minutes.
    public var replySettleMinutes = 30.0
    /// The most automatic reviews started in a local calendar day. Nil is no cap.
    public var dailyLimit: Int?
    /// Hold findings in Ready to Post instead of posting them.
    public var gate = false
    /// Findings with a confidence below this aren't posted with the rest; they wait in Ready to Post. Nil posts all.
    public var confidenceFloor: Double?
    /// What automatic reviews may do, as far as a review of the same repository the user starts may.
    public var permissions = AutopilotPermissions()

    public init() {}

    enum CodingKeys: String, CodingKey {
        case settleHours, replySettleMinutes, dailyLimit, gate, confidenceFloor, permissions
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.settleHours, into: &settleHours)
        try values.read(.replySettleMinutes, into: &replySettleMinutes)
        try values.read(.dailyLimit, into: &dailyLimit)
        try values.read(.gate, into: &gate)
        try values.read(.confidenceFloor, into: &confidenceFloor)
        try values.read(.permissions, into: &permissions)
    }
}

/// How much of the permissions an automatic review is given. Only these two: the lists of commands, folders and sites
/// are the repository's and the global ones, and an automatic review never has more than a manual one. A key besides
/// these is an error, not a way to widen anything.
public struct AutopilotPermissions: Codable, Equatable, Sendable {
    public var mode = PermissionMode.auto
    public var sandbox = false

    public init(mode: PermissionMode = .auto, sandbox: Bool = false) {
        self.mode = mode
        self.sandbox = sandbox
    }

    enum CodingKeys: String, CodingKey {
        case mode, sandbox
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.mode, into: &mode)
        try values.read(.sandbox, into: &sandbox)
    }
}

/// A repository's replacements for parts of autopilot's permissions.
public struct AutopilotPermissionsOverride: Codable, Equatable, Sendable {
    public var mode: PermissionMode?
    public var sandbox: Bool?

    public init(mode: PermissionMode? = nil, sandbox: Bool? = nil) {
        self.mode = mode
        self.sandbox = sandbox
    }

    enum CodingKeys: String, CodingKey {
        case mode, sandbox
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.mode, into: &mode)
        try values.read(.sandbox, into: &sandbox)
    }
}

/// One repository's autopilot settings. A repository without the block has autopilot off.
public struct RepositoryAutopilot: Codable, Equatable, Sendable {
    public var enabled = false
    public var settleHours: Double?
    public var replySettleMinutes: Double?
    public var gate: Bool?
    /// The harness and agent automatic reviews use, for a cheaper first pass. Nil follows the repository's own.
    public var harness: String?
    public var agent: AgentKind?
    public var permissions = AutopilotPermissionsOverride()

    public init(enabled: Bool = false) {
        self.enabled = enabled
    }

    enum CodingKeys: String, CodingKey {
        case enabled, settleHours, replySettleMinutes, gate, harness, agent, permissions
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.enabled, into: &enabled)
        try values.read(.settleHours, into: &settleHours)
        try values.read(.replySettleMinutes, into: &replySettleMinutes)
        try values.read(.gate, into: &gate)
        try values.read(.harness, into: &harness)
        try values.read(.agent, into: &agent)
        try values.read(.permissions, into: &permissions)
    }
}

/// What autopilot does in one repository once the repository's settings and the global ones are put together. The
/// repository's value comes first.
public struct EffectiveAutopilot: Equatable, Sendable {
    public var enabled: Bool
    public var settleHours: Double
    public var replySettleMinutes: Double
    public var gate: Bool
    public var confidenceFloor: Double?
    public var dailyLimit: Int?
    public var permissions: AutopilotPermissions
    /// Nil follows the repository's default harness.
    public var harness: String?
    /// Nil follows the repository's agent settings.
    public var agent: AgentKind?

    public var settleInterval: TimeInterval { settleHours * 3600 }
    public var replySettleInterval: TimeInterval { replySettleMinutes * 60 }
}

extension Config {
    /// A repository with no autopilot settings of its own uses the global ones, which a sweep relies on.
    public func autopilot(for repository: RepositoryConfig) -> EffectiveAutopilot {
        let own = repository.autopilot
        return EffectiveAutopilot(
            enabled: own.enabled, settleHours: own.settleHours ?? autopilot.settleHours,
            replySettleMinutes: own.replySettleMinutes ?? autopilot.replySettleMinutes, gate: own.gate ?? autopilot.gate,
            confidenceFloor: autopilot.confidenceFloor, dailyLimit: autopilot.dailyLimit,
            permissions: AutopilotPermissions(
                mode: own.permissions.mode ?? autopilot.permissions.mode,
                sandbox: own.permissions.sandbox ?? autopilot.permissions.sandbox
            ),
            harness: own.harness, agent: own.agent
        )
    }

    /// The tool an automatic review of the repository runs, as the run resolves it: autopilot's own choice, then the
    /// repository's, then the harness's, then the global default.
    /// - Parameter harness: The defaults of the harness it reviews with, which the caller finds in the library.
    public func automaticAgent(for repository: RepositoryConfig, harness: SettingsOverride? = nil) -> AgentKind {
        SettingsResolver.resolve(
            config: self, harness: harness, repository: repository.agentOverrides,
            run: SettingsOverride(agent: autopilot(for: repository).agent)
        ).agent.value
    }

    public func autopilot(forRepositoryKey key: String) -> EffectiveAutopilot? {
        repositories.first { RepoRef($0).key == key }.map(autopilot(for:))
    }

    /// Rounds on one of PR Patrol's threads before it stops drafting answers and says to talk to the author.
    public func talkToAuthorAfter(for repository: RepositoryConfig) -> Int {
        repository.talkToAuthorAfter ?? review.talkToAuthorAfter
    }

    public func talkToAuthorAfter(forRepositoryKey key: String) -> Int {
        repositories.first { RepoRef($0).key == key }.map(talkToAuthorAfter(for:)) ?? review.talkToAuthorAfter
    }
}
