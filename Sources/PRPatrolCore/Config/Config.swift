import Foundation

// MARK: - Enumerations

public enum AgentKind: String, Codable, Sendable, CaseIterable {
    case cursor, claude, copilot, grok
}

public enum SessionMode: String, Codable, Sendable, CaseIterable {
    case interactive, headless
}

public enum PostMode: String, Codable, Sendable, CaseIterable {
    case comment, pending, triage
}

public enum InteractivePost: String, Codable, Sendable, CaseIterable {
    case confirm, auto
}

public enum Severity: String, Codable, Sendable, CaseIterable {
    case critical, high, medium, low, nit
}

public enum SleepPolicy: String, Codable, Sendable, CaseIterable {
    case whileRunning, whileReviewing, never
}

public enum AuthMethod: String, Codable, Sendable, CaseIterable {
    case ghCLI, keychainToken
}

public enum LabelMatch: String, Codable, Sendable, CaseIterable {
    case all, any
}

// MARK: - config.yaml (SPEC §4)

public struct Config: Codable, Equatable, Sendable {
    public var pollIntervalMinutes = 15
    public var power = PowerConfig()
    public var notifications = NotificationConfig()
    public var github = GitHubConfig()
    public var ownPRs = OwnPRConfig()
    public var agents = AgentsConfig()
    public var review = ReviewConfig()
    public var autopilot = AutopilotConfig()
    public var storage = StorageConfig()
    public var repositories: [RepositoryConfig] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case pollIntervalMinutes, power, notifications, github, ownPRs, agents, review, autopilot, storage, repositories
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.pollIntervalMinutes, into: &pollIntervalMinutes)
        try values.read(.power, into: &power)
        try values.read(.notifications, into: &notifications)
        try values.read(.github, into: &github)
        try values.read(.ownPRs, into: &ownPRs)
        try values.read(.agents, into: &agents)
        try values.read(.review, into: &review)
        try values.read(.autopilot, into: &autopilot)
        try values.read(.storage, into: &storage)
        try values.read(.repositories, into: &repositories)
        // A file written before review.defaultHarness existed names a harness in every repository, so one that
        // names today's default is taken to follow it rather than to have chosen it.
        let review = try? values.nestedContainer(keyedBy: ReviewConfig.CodingKeys.self, forKey: .review)
        if review?.contains(.defaultHarness) != true {
            for index in repositories.indices where repositories[index].defaultHarness == self.review.defaultHarness {
                repositories[index].defaultHarness = nil
            }
        }
    }

    /// The harness Review uses in a repository.
    public func defaultHarness(for repository: RepositoryConfig) -> String {
        repository.defaultHarness ?? review.defaultHarness
    }

    public func permissions(for repository: RepositoryConfig?) -> PermissionsConfig {
        repository?.permissions.applied(to: agents.permissions) ?? agents.permissions
    }

    /// What a review a run's trigger started may do: for the user's own, what `permissions(for:)` says; for an automatic
    /// one, the same capped by autopilot's own layer, so that it never runs looser than the user's would.
    public func permissions(for repository: RepositoryConfig?, trigger: RunTrigger) -> PermissionsConfig {
        guard trigger.isAutomatic else { return permissions(for: repository) }
        return automaticPermissions(for: repository).config
    }

    /// What an automatic review of the repository (or, with none, of any) runs with, and where its mode came from, for
    /// Settings and Run Options to say. The repository is taken as given, so that Settings can show an edit not yet saved.
    public func automaticPermissions(for repository: RepositoryConfig?) -> Permissions.Automatic {
        let own = repository.map { autopilot(for: $0).permissions } ?? autopilot.permissions
        var result = Permissions.forAutomaticReview(manual: permissions(for: repository), autopilot: own)
        result.askedFrom = repository?.autopilot.permissions.mode != nil ? .repository : .global
        result.manualFrom = repository?.permissions.mode != nil ? .repository : .global
        return result
    }
}

public struct PowerConfig: Codable, Equatable, Sendable {
    public var preventIdleSleep = SleepPolicy.whileReviewing

    public init() {}

    enum CodingKeys: String, CodingKey {
        case preventIdleSleep
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.preventIdleSleep, into: &preventIdleSleep)
    }
}

public enum DockBadgeCounts: String, Codable, Sendable {
    /// Pull requests that need me.
    case yourMove
    /// Pull requests with activity I haven't looked at: what the badge counted before there was a choice.
    case unseen
}

public struct NotificationConfig: Codable, Equatable, Sendable {
    public var dockBadge = true
    public var dockBadgeCounts = DockBadgeCounts.yourMove
    public var dockBounce = false
    public var systemNotifications = false
    public var menuBarExtra = false
    public var events = NotificationEvents()

    public init() {}

    enum CodingKeys: String, CodingKey {
        case dockBadge, dockBadgeCounts, dockBounce, systemNotifications, menuBarExtra, events
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.dockBadge, into: &dockBadge)
        try values.read(.dockBadgeCounts, into: &dockBadgeCounts)
        try values.read(.dockBounce, into: &dockBounce)
        try values.read(.systemNotifications, into: &systemNotifications)
        try values.read(.menuBarExtra, into: &menuBarExtra)
        try values.read(.events, into: &events)
    }
}

public struct NotificationEvents: Codable, Equatable, Sendable {
    public var newPR = true
    public var prUpdated = true
    public var threadReply = true
    public var threadResolved = true
    public var mentioned = true
    public var reviewFinished = true
    public var reviewFailed = true
    /// For interactive sessions, which are attended and so quiet by default.
    public var findingsReady = false
    /// Absent means "follow `threadReply`", which is what governed these before they had keys.
    public var reviewSubmitted: Bool?
    public var newFeedback: Bool?
    /// A fix a finding was posted as waiting for, higher in the stack, may be gone.
    public var stackFixLost = true
    /// A review autopilot or a sweep posted on its own.
    public var autopilotPosted = true
    /// A review autopilot or a sweep made waits in Ready to Post.
    public var autopilotHeld = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case newPR, prUpdated, threadReply, threadResolved, mentioned, reviewFinished, reviewFailed, findingsReady
        case reviewSubmitted, newFeedback, stackFixLost, autopilotPosted, autopilotHeld
    }

    /// What the setting means now, for a control: changing it stores a value of its own.
    public var notifiesOnReviewSubmitted: Bool {
        get { reviewSubmitted ?? threadReply }
        set { reviewSubmitted = newValue }
    }

    public var notifiesOnNewFeedback: Bool {
        get { newFeedback ?? threadReply }
        set { newFeedback = newValue }
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.newPR, into: &newPR)
        try values.read(.prUpdated, into: &prUpdated)
        try values.read(.threadReply, into: &threadReply)
        try values.read(.threadResolved, into: &threadResolved)
        try values.read(.mentioned, into: &mentioned)
        try values.read(.reviewFinished, into: &reviewFinished)
        try values.read(.reviewFailed, into: &reviewFailed)
        try values.read(.findingsReady, into: &findingsReady)
        try values.read(.reviewSubmitted, into: &reviewSubmitted)
        try values.read(.newFeedback, into: &newFeedback)
        try values.read(.stackFixLost, into: &stackFixLost)
        try values.read(.autopilotPosted, into: &autopilotPosted)
        try values.read(.autopilotHeld, into: &autopilotHeld)
    }
}

public struct GitHubConfig: Codable, Equatable, Sendable {
    public var hosts = [GitHubHost(host: "github.com")]

    public init() {}

    enum CodingKeys: String, CodingKey {
        case hosts
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.hosts, into: &hosts)
    }
}

public struct GitHubHost: Codable, Equatable, Sendable {
    public var host: String
    public var auth = AuthMethod.ghCLI

    public init(host: String, auth: AuthMethod = .ghCLI) {
        self.host = host
        self.auth = auth
    }

    enum CodingKeys: String, CodingKey {
        case host, auth
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        host = try values.decode(String.self, forKey: .host)
        try values.read(.auth, into: &auth)
    }
}

public struct OwnPRConfig: Codable, Equatable, Sendable {
    public var enabled = true
    public var requireLabel = false
    public var includeDrafts = true
    public var trackAllFeedback = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case enabled, requireLabel, includeDrafts, trackAllFeedback
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.enabled, into: &enabled)
        try values.read(.requireLabel, into: &requireLabel)
        try values.read(.includeDrafts, into: &includeDrafts)
        try values.read(.trackAllFeedback, into: &trackAllFeedback)
    }
}

public struct AgentsConfig: Codable, Equatable, Sendable {
    public var defaultAgent = AgentKind.cursor
    public var claude = AgentConfig()
    public var cursor = AgentConfig()
    public var copilot = AgentConfig()
    public var grok = AgentConfig()
    public var permissions = PermissionsConfig()

    public init() {}

    public subscript(kind: AgentKind) -> AgentConfig {
        get {
            switch kind {
            case .claude: claude
            case .cursor: cursor
            case .copilot: copilot
            case .grok: grok
            }
        }
        set {
            switch kind {
            case .claude: claude = newValue
            case .cursor: cursor = newValue
            case .copilot: copilot = newValue
            case .grok: grok = newValue
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case defaultAgent = "default"
        case claude, cursor, copilot, grok, permissions
    }

    /// `deniedCommands` sat here before `permissions` held it.
    private enum DecodingKeys: String, CodingKey {
        case defaultAgent = "default"
        case claude, cursor, copilot, grok, permissions, deniedCommands
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: DecodingKeys.self)
        try values.read(.defaultAgent, into: &defaultAgent)
        try values.read(.claude, into: &claude)
        try values.read(.cursor, into: &cursor)
        try values.read(.copilot, into: &copilot)
        try values.read(.grok, into: &grok)
        try values.read(.permissions, into: &permissions)
        if let legacy = try values.decodeIfPresent([String].self, forKey: .deniedCommands) {
            let given = try? values.nestedContainer(keyedBy: PermissionsConfig.CodingKeys.self, forKey: .permissions)
            if given?.contains(.deniedCommands) != true { permissions.deniedCommands = legacy }
        }
    }
}

/// In order from the tightest to the loosest, which `Permissions.forAutomaticReview` relies on.
public enum PermissionMode: String, Codable, Sendable, CaseIterable {
    /// Only the allowed commands run without asking: a terminal session asks about the rest, and a headless run
    /// refuses them.
    case restricted
    /// The tool's own safety classifier decides, and a command it refuses is refused, not asked about. A tool without a
    /// classifier PR Patrol has checked runs as `standard` (`AgentPermissionSupport`).
    case auto
    /// Every command but the denied ones runs without asking.
    case standard
    /// Every folder and website too, where a tool would otherwise ask.
    case allowAll

    /// How loose the mode is: 0 is the tightest.
    public var looseness: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    /// The mode in the middle of a sentence ("allow all", where the setting's own name is `allowAll`).
    public var phrase: String { self == .allowAll ? "allow all" : rawValue }
}

/// What a reviewing agent may do without asking, set once for every tool. A repository can replace any part.
public struct PermissionsConfig: Codable, Equatable, Sendable {
    public var mode = PermissionMode.standard
    /// Sandbox commands: the agent's shell commands run in the tool's own OS sandbox, where it has one PR Patrol has
    /// checked. A tool without one runs unsandboxed, and Settings say so.
    public var sandbox = false
    /// Folders outside the worktree the agent may use: absolute or `~/` paths.
    public var directories: [String] = []
    /// Websites the agent may fetch without asking, in the tools that would ask.
    public var urls: [String] = []
    /// The commands that run without asking in restricted mode.
    public var allowedCommands = ["git diff", "git log", "git show", "git blame", "rg", "ls"]
    public var deniedCommands = ["gh", "curl", "wget", "git push"]

    public init() {}

    enum CodingKeys: String, CodingKey {
        case mode, sandbox, directories, urls, allowedCommands, deniedCommands
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.mode, into: &mode)
        try values.read(.sandbox, into: &sandbox)
        try values.read(.directories, into: &directories)
        try values.read(.urls, into: &urls)
        try values.read(.allowedCommands, into: &allowedCommands)
        try values.read(.deniedCommands, into: &deniedCommands)
    }
}

/// A repository's replacements for parts of `agents.permissions`. A part left out follows the global one.
public struct PermissionsOverride: Codable, Equatable, Sendable {
    public var mode: PermissionMode?
    public var sandbox: Bool?
    public var directories: [String]?
    public var urls: [String]?
    public var allowedCommands: [String]?
    public var deniedCommands: [String]?

    public init(
        mode: PermissionMode? = nil, directories: [String]? = nil, urls: [String]? = nil,
        allowedCommands: [String]? = nil, deniedCommands: [String]? = nil, sandbox: Bool? = nil
    ) {
        self.mode = mode
        self.sandbox = sandbox
        self.directories = directories
        self.urls = urls
        self.allowedCommands = allowedCommands
        self.deniedCommands = deniedCommands
    }

    public func applied(to base: PermissionsConfig) -> PermissionsConfig {
        var result = base
        if let mode { result.mode = mode }
        if let sandbox { result.sandbox = sandbox }
        if let directories { result.directories = directories }
        if let urls { result.urls = urls }
        if let allowedCommands { result.allowedCommands = allowedCommands }
        if let deniedCommands { result.deniedCommands = deniedCommands }
        return result
    }

    enum CodingKeys: String, CodingKey {
        case mode, sandbox, directories, urls, allowedCommands, deniedCommands
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.mode, into: &mode)
        try values.read(.sandbox, into: &sandbox)
        try values.read(.directories, into: &directories)
        try values.read(.urls, into: &urls)
        try values.read(.allowedCommands, into: &allowedCommands)
        try values.read(.deniedCommands, into: &deniedCommands)
    }
}

public struct AgentConfig: Codable, Equatable, Sendable {
    /// `auto`, or an absolute or `~/` path.
    public var binary = "auto"
    public var orchestrator = OrchestratorConfig()
    public var extraArgs: [String] = []
    public var timeoutMinutes = 60
    /// Cursor only: the model slug that stands for a model at a given effort and context.
    public var modelSlugs: [ModelSlug] = []
    /// The effort levels models take, read before PR Patrol's own record of them.
    public var modelEfforts: [ModelEfforts] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case binary, orchestrator, extraArgs, timeoutMinutes, modelSlugs, modelEfforts
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.binary, into: &binary)
        try values.read(.orchestrator, into: &orchestrator)
        try values.read(.extraArgs, into: &extraArgs)
        try values.read(.timeoutMinutes, into: &timeoutMinutes)
        try values.read(.modelSlugs, into: &modelSlugs)
        try values.read(.modelEfforts, into: &modelEfforts)
    }
}

public struct ModelEfforts: Codable, Equatable, Sendable {
    /// A model name, in which `*` stands for any run of characters. `default` is the model the CLI picks.
    public var model: String
    /// Empty for a model that takes no effort setting.
    public var efforts: [String]

    public init(model: String, efforts: [String]) {
        self.model = model
        self.efforts = efforts
    }

    enum CodingKeys: String, CodingKey {
        case model, efforts
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        model = try values.decode(String.self, forKey: .model)
        efforts = try values.decode([String].self, forKey: .efforts)
    }
}

public struct ModelSlug: Codable, Equatable, Sendable {
    public var model: String
    public var effort = "default"
    public var context = "default"
    public var slug: String

    public init(model: String, effort: String = "default", context: String = "default", slug: String) {
        self.model = model
        self.effort = effort
        self.context = context
        self.slug = slug
    }

    enum CodingKeys: String, CodingKey {
        case model, effort, context, slug
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        model = try values.decode(String.self, forKey: .model)
        slug = try values.decode(String.self, forKey: .slug)
        try values.read(.effort, into: &effort)
        try values.read(.context, into: &context)
    }
}

public struct OrchestratorConfig: Codable, Equatable, Sendable {
    /// Nil sends the agent's own name for its default model, `default` or `auto`.
    public var model: String?
    public var effort = "high"
    public var context = "default"

    public init() {}

    enum CodingKeys: String, CodingKey {
        case model, effort, context
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.model, into: &model)
        try values.read(.effort, into: &effort)
        try values.read(.context, into: &context)
    }
}

public struct ReviewConfig: Codable, Equatable, Sendable {
    public var mode = SessionMode.interactive
    public var maxConcurrent = 2
    public var postMode = PostMode.comment
    public var interactivePost = InteractivePost.confirm
    public var minSeverity = Severity.low
    public var maxInlineComments = 30
    /// The harness Review uses where a repository doesn't choose its own.
    public var defaultHarness = "deep-review"
    public var attributionFooter = true
    public var resolveFixed = true
    /// Whether an @-mention in the agent's prose notifies whoever it names. Off, it reads the same and notifies nobody.
    public var allowMentions = true
    /// Domains an image in the agent's text may load from, each with its subdomains.
    public var imageDomains: [String] = []
    /// Rounds on one of PR Patrol's threads before it stops drafting answers to it: a round is a reply from someone
    /// else, and the user's answer to it.
    public var talkToAuthorAfter = ThreadRounds.defaultLimit
    /// An application to open a finding's file in, such as `Zed` or `/Applications/Xcode.app`. Absent means the
    /// system's plain-text editor, never the file's own handler.
    public var editorApp: String?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case mode, maxConcurrent, postMode, interactivePost, minSeverity, maxInlineComments, defaultHarness
        case attributionFooter, resolveFixed, allowMentions, imageDomains, talkToAuthorAfter, editorApp
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.mode, into: &mode)
        try values.read(.maxConcurrent, into: &maxConcurrent)
        try values.read(.postMode, into: &postMode)
        try values.read(.interactivePost, into: &interactivePost)
        try values.read(.minSeverity, into: &minSeverity)
        try values.read(.maxInlineComments, into: &maxInlineComments)
        try values.read(.defaultHarness, into: &defaultHarness)
        try values.read(.attributionFooter, into: &attributionFooter)
        try values.read(.resolveFixed, into: &resolveFixed)
        try values.read(.allowMentions, into: &allowMentions)
        try values.read(.imageDomains, into: &imageDomains)
        try values.read(.talkToAuthorAfter, into: &talkToAuthorAfter)
        try values.read(.editorApp, into: &editorApp)
    }
}

public struct StorageConfig: Codable, Equatable, Sendable {
    public var runRetentionDays = 90

    public init() {}

    enum CodingKeys: String, CodingKey {
        case runRetentionDays
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.runRetentionDays, into: &runRetentionDays)
    }
}

public struct RepositoryConfig: Codable, Equatable, Sendable {
    /// `owner/repo`.
    public var name: String
    public var host = "github.com"
    public var enabled = true
    public var requiredLabels = ["ready for review"]
    public var labelMatch = LabelMatch.all
    public var excludedLabels: [String] = []
    public var skipDrafts = true
    public var skipAuthors: [String] = []
    /// Nil uses `review.defaultHarness`.
    public var defaultHarness: String?
    /// Allow-list; empty allows every harness.
    public var harnesses: [String] = []
    public var agentOverrides = SettingsOverride()
    public var permissions = PermissionsOverride()
    public var pathExcludes = ["**/*.lock", "vendor/**", "**/*.generated.*"]
    /// Stays listed, with no badge and no notification.
    public var muted = false
    /// Base-branch instruction files never given to the agent in this repository. A pattern with no `/` matches at any depth.
    public var instructionExcludes: [String] = []
    /// Opt-ins for Grok Build in this repository; every one is off by default.
    public var grok = GrokSettings()
    /// Tell a review of a stacked pull request about the ones above it, and post what they fix as fixed later.
    public var stackAware = true
    /// Reviews PR Patrol starts on its own here. Off unless the block says otherwise.
    public var autopilot = RepositoryAutopilot()
    /// Nil uses `review.talkToAuthorAfter`.
    public var talkToAuthorAfter: Int?

    public init(name: String, host: String = "github.com") {
        self.name = name
        self.host = host
    }

    enum CodingKeys: String, CodingKey {
        case name, host, enabled, requiredLabels, labelMatch, excludedLabels, skipDrafts, skipAuthors
        case defaultHarness, harnesses, agentOverrides, permissions, pathExcludes, muted, instructionExcludes, grok
        case stackAware, autopilot, talkToAuthorAfter
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        try values.read(.host, into: &host)
        try values.read(.enabled, into: &enabled)
        try values.read(.requiredLabels, into: &requiredLabels)
        try values.read(.labelMatch, into: &labelMatch)
        try values.read(.excludedLabels, into: &excludedLabels)
        try values.read(.skipDrafts, into: &skipDrafts)
        try values.read(.skipAuthors, into: &skipAuthors)
        try values.read(.defaultHarness, into: &defaultHarness)
        try values.read(.harnesses, into: &harnesses)
        try values.read(.agentOverrides, into: &agentOverrides)
        try values.read(.permissions, into: &permissions)
        try values.read(.pathExcludes, into: &pathExcludes)
        try values.read(.muted, into: &muted)
        try values.read(.instructionExcludes, into: &instructionExcludes)
        try values.read(.grok, into: &grok)
        try values.read(.stackAware, into: &stackAware)
        try values.read(.autopilot, into: &autopilot)
        try values.read(.talkToAuthorAfter, into: &talkToAuthorAfter)
    }
}

/// What Grok Build is allowed to do beyond its defaults for one repository. Documented behaviour only; not yet run against a real review.
public struct GrokSettings: Codable, Equatable, Sendable {
    public static let sandboxProfiles = ["workspace", "read-only", "strict"]

    /// Pass `--trust`, so Grok loads the base branch's instruction files. It records a grant for the worktree folder.
    public var trust = false
    /// Pass `--no-memory` and deny reads of `auth.json` under `.grok`.
    public var hardened = false
    /// A built-in `--sandbox` profile, or empty for none.
    public var sandbox = ""

    public init(trust: Bool = false, hardened: Bool = false, sandbox: String = "") {
        self.trust = trust
        self.hardened = hardened
        self.sandbox = sandbox
    }

    enum CodingKeys: String, CodingKey { case trust, hardened, sandbox }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.trust, into: &trust)
        try values.read(.hardened, into: &hardened)
        try values.read(.sandbox, into: &sandbox)
    }
}

/// One layer of settings precedence: harness defaults, a repository, or a single run.
public struct SettingsOverride: Codable, Equatable, Sendable {
    public var agent: AgentKind?
    public var orchestrator: OrchestratorOverride?
    public var mode: SessionMode?
    public var postMode: PostMode?

    public init(
        agent: AgentKind? = nil,
        orchestrator: OrchestratorOverride? = nil,
        mode: SessionMode? = nil,
        postMode: PostMode? = nil
    ) {
        self.agent = agent
        self.orchestrator = orchestrator
        self.mode = mode
        self.postMode = postMode
    }

    enum CodingKeys: String, CodingKey {
        case agent, orchestrator, mode, postMode
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.agent, into: &agent)
        try values.read(.orchestrator, into: &orchestrator)
        try values.read(.mode, into: &mode)
        try values.read(.postMode, into: &postMode)
    }
}

public struct OrchestratorOverride: Codable, Equatable, Sendable {
    public var model: String?
    public var effort: String?
    public var context: String?

    public init(model: String? = nil, effort: String? = nil, context: String? = nil) {
        self.model = model
        self.effort = effort
        self.context = context
    }

    enum CodingKeys: String, CodingKey {
        case model, effort, context
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        try values.read(.model, into: &model)
        try values.read(.effort, into: &effort)
        try values.read(.context, into: &context)
    }
}
