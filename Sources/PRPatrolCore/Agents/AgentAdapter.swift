import Foundation

public struct AgentError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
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
    public var extraArgs: [String]
    public var sessionID: String?
    /// Only Grok Build reads these.
    public var grok: GrokSettings

    public init(
        mode: SessionMode, worktree: String, prompt: String = PromptRenderer.initialPrompt, model: String? = nil,
        effort: String = "default", context: String = "default", deniedCommands: [String] = [],
        extraArgs: [String] = [], sessionID: String? = nil, grok: GrokSettings = .init()
    ) {
        self.mode = mode
        self.worktree = worktree
        self.prompt = prompt
        self.model = model
        self.effort = effort
        self.context = context
        self.deniedCommands = deniedCommands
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
    /// Names to look for on the PATH, in order.
    var executableNames: [String] { get }
    /// Whether PR Patrol chooses the session ID rather than reading it from the output.
    var preassignsSessionID: Bool { get }
    var knownEfforts: [String] { get }
    var knownContexts: [String] { get }
    /// Models to suggest when the CLI can't list them.
    var fixedModels: [String] { get }
    var versionArguments: [String] { get }
    var authArguments: [String]? { get }
    var modelListArguments: [String]? { get }

    /// Why a candidate found under a generic name isn't this agent.
    func identityProblem(name: String, version: String, about: String) -> String?
    var aboutArguments: [String]? { get }
    /// Why the agent isn't usable, from its authentication check.
    func authProblem(_ result: ProcessResult) -> String?
    func models(fromList output: String) -> [String]

    /// The model argument for a choice of model, effort and context.
    func composeModel(_ model: String?, effort: String, context: String, config: AgentConfig, available: [String]) throws -> String?
    func arguments(_ request: LaunchRequest) throws -> [String]
    /// An interactive session continuing an earlier one.
    func resumeArguments(sessionID: String, _ request: LaunchRequest) throws -> [String]
    /// Files the agent needs in the worktree.
    func worktreeFiles(deniedCommands: [String]) throws -> [String: Data]
    /// Reads one line of headless output, returning something to show for it, if anything.
    func consume(_ line: Data, into outcome: inout HeadlessOutcome) -> String?
    /// A clearer explanation of a known failure.
    func explain(errorOutput: String) -> String?
}

extension AgentAdapter {
    public var aboutArguments: [String]? { nil }
    public var modelListArguments: [String]? { nil }
    public var fixedModels: [String] { [] }
    public func identityProblem(name: String, version: String, about: String) -> String? { nil }
    public func authProblem(_ result: ProcessResult) -> String? { nil }
    public func models(fromList output: String) -> [String] { [] }
    public func worktreeFiles(deniedCommands: [String]) throws -> [String: Data] { [:] }
    public func explain(errorOutput: String) -> String? { nil }

    func validate(_ values: [String?]) throws {
        for value in values.compactMap({ $0 }) where value.hasPrefix("-") || value.contains(where: \.isNewline) {
            throw AgentError("\"\(value)\" can't be passed to \(kind.rawValue).")
        }
    }
}

public enum AgentAdapters {
    /// - Parameter version: What the CLI reported, when known, for the agents that exist in more than one form.
    public static func adapter(for kind: AgentKind, version: String? = nil) -> any AgentAdapter {
        switch kind {
        case .claude: ClaudeAdapter()
        case .cursor: version.map { CursorAdapter(flavour: .of(version: $0)) } ?? CursorAdapter()
        case .copilot: CopilotAdapter()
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
