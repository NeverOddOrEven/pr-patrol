import Foundation

public struct AgentError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// `PermissionsConfig` as one launch uses it, with its folders made absolute. In restricted mode every tool is also
/// allowed to write in the worktree's `.prpatrol/` and to run `mv`, which putting the findings file in place needs.
public struct LaunchPermissions: Equatable, Sendable {
    public var mode: PermissionMode
    /// Sandbox commands, asked for. What a tool does with it is `AgentPermissionSupport`'s.
    public var sandbox = false
    public var directories: [String]
    public var urls: [String]
    public var allowedCommands: [String]
    /// The other review worktrees of a Review Stack session, also among `directories`. In restricted mode their
    /// `.prpatrol/` may be written as the session's own is, where the tool takes a rule for a folder by its path.
    public var otherWorktrees: [String] = []

    public init(mode: PermissionMode = .standard, directories: [String] = [], urls: [String] = [], allowedCommands: [String] = []) {
        self.mode = mode
        self.directories = directories
        self.urls = urls
        self.allowedCommands = allowedCommands
    }

    public init(_ config: PermissionsConfig, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.init(
            mode: config.mode,
            directories: config.directories.map { $0.hasPrefix("~/") ? home.appending(path: String($0.dropFirst(2))).path : $0 },
            urls: config.urls, allowedCommands: config.allowedCommands
        )
        sandbox = config.sandbox
    }

    var values: [String] { directories + urls + allowedCommands + otherWorktrees }

    func scratch(in worktree: String) -> String { "\(worktree)/\(WorktreeManager.scratch)" }
}

public struct LaunchRequest: Equatable, Sendable {
    public var mode: SessionMode
    public var worktree: String
    public var prompt: String
    /// As composed by the adapter; nil leaves the choice to the CLI.
    public var model: String?
    public var effort: String
    public var context: String
    public var deniedCommands: [String]
    public var permissions: LaunchPermissions
    public var extraArgs: [String]
    public var sessionID: String?
    /// Only Grok Build reads these.
    public var grok: GrokSettings
    /// Open Session, the user's escape hatch: nothing a tool would otherwise have PR Patrol turn off is turned off.
    /// Permissions and deny rules are the caller's to leave open.
    public var unrestricted = false
    /// A session on the branch, which has to push: no deny rule is widened into one that stops `git push`.
    public var pushes = false

    public init(
        mode: SessionMode, worktree: String, prompt: String = PromptRenderer.initialPrompt, model: String? = nil,
        effort: String = "default", context: String = "default", deniedCommands: [String] = [],
        permissions: LaunchPermissions = .init(), extraArgs: [String] = [], sessionID: String? = nil,
        grok: GrokSettings = .init()
    ) {
        self.mode = mode
        self.worktree = worktree
        self.prompt = prompt
        self.model = model
        self.effort = effort
        self.context = context
        self.deniedCommands = deniedCommands
        self.permissions = permissions
        self.extraArgs = extraArgs
        self.sessionID = sessionID
        self.grok = grok
    }
}

/// What a headless stream has revealed so far.
public struct HeadlessOutcome: Equatable, Sendable {
    public var sessionID: String?
    public var modelReported: String?
    public var finalMessage: String?
    /// Set when the stream itself reports failure.
    public var errorMessage: String?
    public var deniedCount = 0

    public init() {}
}

/// All knowledge of one agent CLI's flags and output (SPEC §7.4).
public protocol AgentAdapter: Sendable {
    var kind: AgentKind { get }
    /// What the CLI is called in messages.
    var displayName: String { get }
    /// The model sent when none is chosen: the CLI's own name for its default. Sending nothing would let the
    /// user's CLI settings choose, and the CLI's own `/model` command changes those.
    var unpinnedModel: String { get }
    /// What `unpinnedModel` picks, to follow it in a sentence.
    var unpinnedModelMeaning: String { get }
    /// Names that stand for whichever model the vendor points them at.
    var modelAliases: [String] { get }
    /// Names to look for on the PATH, in order.
    var executableNames: [String] { get }
    /// Whether PR Patrol chooses the session ID rather than reading it from the output.
    var preassignsSessionID: Bool { get }
    /// Effort levels to offer when the CLI's help doesn't list them.
    var knownEfforts: [String] { get }
    var knownContexts: [String] { get }
    /// Models to suggest when the CLI can't list them.
    var fixedModels: [String] { get }
    var versionArguments: [String] { get }
    var authArguments: [String]? { get }
    /// A command whose output names the models to offer.
    var modelListArguments: [String]? { get }
    /// Whether a run's model has to be one of those the CLI lists.
    var requiresListedModel: Bool { get }
    var helpArguments: [String] { get }
    /// The option whose help lists the effort levels, if there is one.
    var effortOption: String? { get }

    /// Why a candidate found under a generic name isn't this agent.
    func identityProblem(name: String, version: String, about: String) -> String?
    var aboutArguments: [String]? { get }
    /// Why the agent isn't usable, from its authentication check.
    func authProblem(_ result: ProcessResult) -> String?
    func models(fromList output: String) -> [String]
    /// Why the list is shorter than it could be, when its output says.
    func modelListNote(_ output: String) -> String?
    /// PR Patrol's own record of the effort levels models take in this CLI.
    var catalogedEfforts: [ModelEfforts] { get }
    /// What the CLI does with a level the model doesn't take, as a sentence.
    var unsupportedEffortOutcome: String? { get }
    /// Where someone can see a model's effort levels for themselves, as a sentence.
    var effortLevelsHint: String? { get }
    /// The effort levels to offer for a model.
    func efforts(for query: EffortQuery) -> [String]
    /// What to say about an effort that is wrong for the model, or can't be checked before the run.
    func effortNotice(_ effort: String, for query: EffortQuery) -> SettingNotice?

    /// The model argument for a choice of model, effort and context. Throws for a choice a run can't use.
    func composeModel(_ model: String?, effort: String, context: String, config: AgentConfig, available: [String]) throws -> String
    /// Why a run can't use this effort with this model, if it can't.
    func effortProblem(_ effort: String, model: String?) -> String?
    /// What to say about a model that can change from one review to the next.
    func modelNotice(_ model: String?) -> SettingNotice?
    func arguments(_ request: LaunchRequest) throws -> [String]
    /// An interactive session continuing an earlier one.
    func resumeArguments(sessionID: String, _ request: LaunchRequest) throws -> [String]
    /// Files the agent needs in the worktree.
    func worktreeFiles(deniedCommands: [String], permissions: LaunchPermissions) throws -> [String: Data]
    /// Reads one line of headless output, returning something to show for it, if anything.
    func consume(_ line: Data, into outcome: inout HeadlessOutcome) -> String?
    /// A clearer explanation of a known failure.
    func explain(errorOutput: String) -> String?
}

extension AgentAdapter {
    public var aboutArguments: [String]? { nil }
    public var modelListArguments: [String]? { nil }
    public var requiresListedModel: Bool { false }
    public var helpArguments: [String] { ["--help"] }
    public var effortOption: String? { nil }
    public var fixedModels: [String] { [] }
    public func identityProblem(name: String, version: String, about: String) -> String? { nil }
    public func authProblem(_ result: ProcessResult) -> String? { nil }
    public func models(fromList output: String) -> [String] { [] }
    public func modelListNote(_ output: String) -> String? { nil }
    public var modelAliases: [String] { [] }
    public var catalogedEfforts: [ModelEfforts] { [] }
    public var unsupportedEffortOutcome: String? { nil }
    public var effortLevelsHint: String? { nil }
    public func effortProblem(_ effort: String, model: String?) -> String? { settingEffortProblem(effort) }

    /// For a CLI that takes effort as a setting of its own, where sending none lets the user's CLI settings decide.
    func settingEffortProblem(_ effort: String) -> String? {
        guard ["", "default"].contains(effort) else { return nil }
        return "Choose an effort level for \(displayName): \"default\" would leave it to your own \(displayName) settings."
    }

    public func modelNotice(_ model: String?) -> SettingNotice? {
        let name = modelOrUnpinned(model)
        let advice = "Choose a specific model for repeatable reviews."
        if name == unpinnedModel {
            return SettingNotice(text: "Sends \(name): \(unpinnedModelMeaning). \(advice)", isProblem: false)
        }
        guard modelAliases.contains(ModelPattern.name(name)) else { return nil }
        return SettingNotice(
            text: "\"\(name)\" stands for the newest model of its kind, so it changes when a new one ships. \(advice)", isProblem: false
        )
    }

    /// The model a run sends: the one chosen, or the CLI's own default.
    func modelOrUnpinned(_ model: String?) -> String {
        model.flatMap { $0.isEmpty ? nil : $0 } ?? unpinnedModel
    }

    public func efforts(for query: EffortQuery) -> [String] { settingEfforts(for: query) }
    public func effortNotice(_ effort: String, for query: EffortQuery) -> SettingNotice? { settingEffortNotice(effort, for: query) }

    /// The levels on record for the model: the user's record if it has one, or else PR Patrol's.
    func recordedEfforts(for query: EffortQuery) -> (levels: [String], fromSettings: Bool)? {
        let name = ModelPattern.name(query.model)
        if let entry = query.config.modelEfforts.first(where: { ModelPattern.matches($0.model, name) }) {
            return (entry.efforts, true)
        }
        guard let entry = catalogedEfforts.first(where: { ModelPattern.matches($0.model, name) }) else { return nil }
        // The installed CLI's list is newer than PR Patrol's record, so a level it has dropped isn't offered.
        let listed = query.capabilities.efforts
        return (entry.efforts.filter { listed?.contains($0) ?? true }, false)
    }

    /// For a CLI that takes effort as a setting of its own.
    func settingEfforts(for query: EffortQuery) -> [String] {
        recordedEfforts(for: query)?.levels ?? query.capabilities.efforts ?? knownEfforts
    }

    /// For a CLI that takes effort as a setting of its own.
    func settingEffortNotice(_ effort: String, for query: EffortQuery) -> SettingNotice? {
        if let problem = effortProblem(effort, model: query.model) { return SettingNotice(text: problem, isProblem: true) }
        guard !["", "default"].contains(effort) else { return nil }
        let model = query.model.flatMap { $0.isEmpty ? nil : $0 }
        let setting = "agents.\(kind.rawValue).modelEfforts in config.yaml"
        if let recorded = recordedEfforts(for: query) {
            guard !recorded.levels.contains(effort) else { return nil }
            let subject = model.map { "\"\($0)\"" } ?? "\(displayName)'s default model"
            let source = recorded.fromSettings ? "That is what \(setting) says." : "That is PR Patrol's own record, which \(setting) overrides."
            guard !recorded.levels.isEmpty else {
                return SettingNotice(text: "\(subject) takes no effort setting in \(displayName). \(source)", isProblem: true)
            }
            let mismatch = "\(subject) takes \(recorded.levels.joined(separator: ", ")) in \(displayName), not \"\(effort)\"."
            return SettingNotice(text: [mismatch, unsupportedEffortOutcome, source].compactMap { $0 }.joined(separator: " "), isProblem: true)
        }
        if let listed = query.capabilities.efforts, !listed.contains(effort) {
            let levels = listed.joined(separator: ", ")
            return SettingNotice(text: "\(displayName) lists these effort levels: \(levels). \"\(effort)\" isn't one of them.", isProblem: true)
        }
        let unknown = model.map { "which effort levels \"\($0)\" takes in \(displayName)" } ?? "which model \(displayName) will pick"
        let unchecked = "PR Patrol can't tell \(unknown), so check that \"\(effort)\" is right for it."
        let remedy = "To have a model's levels offered and checked here, list them under \(setting)."
        return SettingNotice(text: [unchecked, effortLevelsHint, remedy].compactMap { $0 }.joined(separator: " "), isProblem: false)
    }

    public func worktreeFiles(deniedCommands: [String], permissions: LaunchPermissions) throws -> [String: Data] { [:] }
    public func explain(errorOutput: String) -> String? { nil }

    func validate(_ values: [String?]) throws {
        for value in values.compactMap({ $0 }) where value.hasPrefix("-") || value.contains(where: \.isNewline) {
            throw AgentError("\"\(value)\" can't be passed to \(kind.rawValue).")
        }
    }
}

public enum AgentAdapters {
    public static func adapter(for kind: AgentKind) -> any AgentAdapter {
        switch kind {
        case .claude: ClaudeAdapter()
        case .cursor: CursorAdapter()
        case .copilot: CopilotAdapter()
        case .grok: GrokAdapter()
        }
    }
}

/// The `system/init`, `assistant` and `result` events Claude Code emits, and that Cursor documents
/// in the same shape.
enum StreamJSON {
    static func consume(_ line: Data, into outcome: inout HeadlessOutcome) -> String? {
        guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let type = event["type"] as? String
        else { return nil }
        if let id = event["session_id"] as? String { outcome.sessionID = id }
        switch type {
        case "system":
            switch event["subtype"] as? String {
            case "init":
                outcome.modelReported = event["model"] as? String
                return "Session started" + (outcome.modelReported.map { " with \($0)" } ?? "")
            case "permission_denied":
                return "A command was refused by the deny rules."
            default:
                return nil
            }
        case "assistant":
            let content = (event["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            let parts = content.compactMap { part -> String? in
                switch part["type"] as? String {
                case "text": return part["text"] as? String
                case "tool_use":
                    let input = part["input"] as? [String: Any]
                    let detail = (input?["command"] ?? input?["file_path"] ?? input?["description"]) as? String
                    return "▸ \(part["name"] as? String ?? "tool")\(detail.map { ": \($0)" } ?? "")"
                default: return nil
                }
            }
            return parts.isEmpty ? nil : parts.joined(separator: "\n")
        case "result":
            outcome.finalMessage = event["result"] as? String
            outcome.deniedCount = (event["permission_denials"] as? [Any])?.count ?? outcome.deniedCount
            let subtype = event["subtype"] as? String
            if event["is_error"] as? Bool == true || (subtype != nil && subtype != "success") {
                outcome.errorMessage = outcome.finalMessage ?? subtype ?? "The agent reported an error."
                return "Finished with an error: \(outcome.errorMessage ?? "")"
            }
            return "Finished"
        default:
            return nil
        }
    }
}
