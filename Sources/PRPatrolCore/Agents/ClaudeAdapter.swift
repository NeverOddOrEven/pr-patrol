import Foundation

/// Claude Code. Flags verified against 2.1.337 (see docs/agent-cli-notes.md).
public struct ClaudeAdapter: AgentAdapter {
    public init() {}

    public var kind: AgentKind { .claude }
    public var displayName: String { "Claude Code" }
    public var unpinnedModel: String { "default" }
    public var unpinnedModelMeaning: String { "your account's default model, which changes when Anthropic ships a new one" }
    public var modelAliases: [String] { ["fable", "opus", "sonnet", "haiku", "best", "opusplan"] }
    public var executableNames: [String] { ["claude"] }
    public var preassignsSessionID: Bool { true }
    public var knownEfforts: [String] { ["low", "medium", "high", "xhigh", "max"] }
    public var knownContexts: [String] { ["default", "1m"] }
    public var fixedModels: [String] { ["fable", "opus", "sonnet", "haiku"] }
    public var versionArguments: [String] { ["--version"] }
    public var authArguments: [String]? { ["auth", "status"] }
    // There is no command that lists models; the help names the current aliases as examples.
    public var modelListArguments: [String]? { ["--help"] }
    public var effortOption: String? { "--effort" }
    public var catalogedEfforts: [ModelEfforts] { ModelEffortCatalog.claudeCode }
    public var unsupportedEffortOutcome: String? { "Claude Code runs the highest level at or below it instead." }

    public func models(fromList output: String) -> [String] {
        guard let text = HelpText.description(of: "--model", in: output) else { return [] }
        return text.matches(of: /'([a-z][a-z0-9.-]*)'/).map { String($0.1) }
    }

    public func authProblem(_ result: ProcessResult) -> String? {
        let status = (try? JSONSerialization.jsonObject(with: result.standardOutput)) as? [String: Any]
        return status?["loggedIn"] as? Bool == false ? "Claude Code isn't signed in. Run `claude auth login`." : nil
    }

    /// Claude Code selects the million-token context with a suffix on the model name.
    public func composeModel(_ model: String?, effort: String, context: String, config: AgentConfig, available: [String]) throws -> String {
        if let problem = effortProblem(effort, model: model) { throw AgentError(problem) }
        let model = modelOrUnpinned(model)
        switch context {
        case "", "default":
            return model
        case "1m":
            guard model != unpinnedModel else { throw AgentError("Choose a Claude model to use the 1m context.") }
            return model.hasSuffix("[1m]") ? model : "\(model)[1m]"
        default:
            throw AgentError("Claude Code has no \"\(context)\" context; use default or 1m.")
        }
    }

    private func options(_ request: LaunchRequest) throws -> [String] {
        let permissions = request.permissions
        try validate([request.model, request.effort, request.sessionID] + permissions.values)
        var arguments: [String] = []
        if let model = request.model { arguments += ["--model", model] }
        let effort = ["", "default"].contains(request.effort) ? nil : request.effort
        if let effort { arguments += ["--effort", effort] }
        let effective = AgentPermissionSupport.resolve(.claude, mode: permissions.mode, sandbox: permissions.sandbox)
        switch effective.mode {
        case .restricted:
            // Named here, so that a `defaultMode` in the user's settings can't loosen it.
            arguments += ["--permission-mode", request.mode == .headless ? "dontAsk" : "default", "--allowedTools"]
            arguments += (permissions.allowedCommands + ["mv"]).map { "Bash(\($0):*)" }
            // `//` starts an absolute path in a rule.
            for worktree in [request.worktree] + permissions.otherWorktrees {
                arguments.append("Edit(/\(permissions.scratch(in: worktree))/**)")
            }
            // A site may be given as a name, a name with a path, or a whole address; the rule takes only the name.
            arguments += permissions.urls.map { "WebFetch(domain:\(URL(string: $0)?.host ?? URL(string: "https://\($0)")?.host ?? $0))" }
        case .auto:
            // Its classifier decides. With `--print` nobody could answer a prompt, so what it would ask is refused.
            arguments += ["--permission-mode", "auto"]
            if request.mode == .headless { arguments += ["--permission-prompts", "none"] }
        case .standard, .allowAll:
            arguments.append("--dangerously-skip-permissions")
        }
        if let settings = try Self.settings(sandbox: effective.sandbox, effort: effort) { arguments += ["--settings", settings] }
        if !permissions.directories.isEmpty { arguments += ["--add-dir"] + permissions.directories }
        if !request.deniedCommands.isEmpty {
            arguments.append("--disallowedTools")
            arguments += request.deniedCommands.map { "Bash(\($0):*)" }
        }
        return arguments + request.extraArgs
    }

    /// The one `--settings` value, or nil when there is nothing to set.
    ///
    /// The sandbox: without `deniedDomains` the network stays open; without `failIfUnavailable` a platform that can't
    /// sandbox runs unsandboxed without saying so; and `allowUnsandboxedCommands: false` removes the agent's own way out
    /// of it. Writes are left at the sandbox's default: the worktree, and Claude Code's own temp folder.
    ///
    /// The effort: `CLAUDE_CODE_EFFORT_LEVEL` beats `--effort`, and an `env` block in the user's settings replaces the
    /// environment the process is started with, so dropping the variable from that isn't enough. Set here it wins.
    static func settings(sandbox: Bool, effort: String?) throws -> String? {
        struct Settings: Encodable {
            struct Sandbox: Encodable {
                struct Network: Encodable { var deniedDomains = ["*"] }
                var enabled = true
                var allowUnsandboxedCommands = false
                var failIfUnavailable = true
                var network = Network()
            }
            var sandbox: Sandbox?
            var env: [String: String]?
        }
        guard sandbox || effort != nil else { return nil }
        let settings = Settings(sandbox: sandbox ? Settings.Sandbox() : nil, env: effort.map { ["CLAUDE_CODE_EFFORT_LEVEL": $0] })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(settings), as: UTF8.self)
    }

    // The prompt comes first because `--disallowedTools` takes every value that follows it.
    public func arguments(_ request: LaunchRequest) throws -> [String] {
        var arguments = [request.prompt]
        if request.mode == .headless {
            arguments += ["-p", "--output-format", "stream-json", "--verbose"]
        }
        if let session = request.sessionID { arguments += ["--session-id", session] }
        return arguments + (try options(request))
    }

    public func resumeArguments(sessionID: String, _ request: LaunchRequest) throws -> [String] {
        try validate([sessionID])
        var request = request
        request.sessionID = nil
        return ["--resume", sessionID] + (try options(request))
    }

    public func consume(_ line: Data, into outcome: inout HeadlessOutcome) -> String? {
        StreamJSON.consume(line, into: &outcome)
    }
}
