import Foundation

/// GitHub Copilot CLI, checked against 1.0.121 (see docs/agent-cli-notes.md).
public struct CopilotAdapter: AgentAdapter {
    public init() {}

    public var kind: AgentKind { .copilot }
    public var displayName: String { "Copilot" }
    public var unpinnedModel: String { "auto" }
    public var unpinnedModelMeaning: String { "Copilot picks the model for each review, and takes no effort setting" }
    public var executableNames: [String] { ["copilot"] }
    public var preassignsSessionID: Bool { true }
    public var knownEfforts: [String] { ["none", "minimal", "low", "medium", "high", "xhigh", "max"] }
    public var knownContexts: [String] { ["default", "long_context"] }
    public var versionArguments: [String] { ["--version"] }
    // No non-interactive login check is documented.
    public var authArguments: [String]? { nil }
    // The values of the `model` setting are the models; custom and local ones aren't among them.
    public var modelListArguments: [String]? { ["help", "config"] }
    public var effortOption: String? { "--reasoning-effort" }
    public var catalogedEfforts: [ModelEfforts] { ModelEffortCatalog.copilot }
    public var effortLevelsHint: String? { "In `copilot`, the /model picker shows each model's levels." }

    public func models(fromList output: String) -> [String] {
        var models: [String] = []
        var underModel = false
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let value = trimmed.wholeMatch(of: /- "([^"]+)"/) {
                if underModel { models.append(String(value.1)) }
            } else if !models.isEmpty {
                break
            } else if trimmed.hasPrefix("`") {
                underModel = trimmed.hasPrefix("`model`:")
            }
        }
        return models
    }

    /// With no model, or `auto`, Copilot chooses one itself and then refuses any effort.
    private func picksItsOwnModel(_ model: String?) -> Bool {
        ["", "auto"].contains(model ?? "")
    }

    public func efforts(for query: EffortQuery) -> [String] {
        picksItsOwnModel(query.model) ? [] : settingEfforts(for: query)
    }

    public func effortNotice(_ effort: String, for query: EffortQuery) -> SettingNotice? {
        guard picksItsOwnModel(query.model) else { return settingEffortNotice(effort, for: query) }
        guard !["", "default"].contains(effort) else { return nil }
        return SettingNotice(
            text: "Not sent: Copilot refuses an effort setting when it picks the model itself. Choose a model to set one.",
            isProblem: false
        )
    }

    public func composeModel(_ model: String?, effort: String, context: String, config: AgentConfig, available: [String]) throws -> String {
        guard knownContexts.contains(context) || context.isEmpty else {
            throw AgentError("Copilot has no \"\(context)\" context; use default or long_context.")
        }
        if let problem = effortProblem(effort, model: model) { throw AgentError(problem) }
        return modelOrUnpinned(model)
    }

    public func effortProblem(_ effort: String, model: String?) -> String? {
        picksItsOwnModel(model) ? nil : settingEffortProblem(effort)
    }

    private func options(_ request: LaunchRequest) throws -> [String] {
        let permissions = request.permissions
        try validate([request.model, request.effort, request.context, request.sessionID] + permissions.values)
        var arguments: [String]
        let effective = AgentPermissionSupport.resolve(.copilot, mode: permissions.mode, sandbox: permissions.sandbox)
        switch effective.mode {
        case .allowAll:
            arguments = ["--allow-all"]
        case .standard:
            arguments = ["--allow-all-tools"]
        case .auto:
            // Its assisted approval judges what would be asked. A terminal session refuses to start with it, so there
            // Copilot asks as it does by default.
            arguments = request.mode == .headless ? ["--allow-all-tools", "--assisted-approval"] : []
        case .restricted:
            let rules = (permissions.allowedCommands + ["mv"]).compactMap { Self.allowRule($0).rule }
                + ([request.worktree] + permissions.otherWorktrees).map { "write(\(permissions.scratch(in: $0))/**)" }
            arguments = rules.flatMap { ["--allow-tool", $0] }
        }
        if effective.sandbox { arguments.append("--sandbox") }
        // The built-in MCP servers include GitHub's, signed in as the user; only PR Patrol talks to GitHub.
        if !request.unrestricted { arguments.append("--disable-builtin-mcps") }
        for directory in permissions.directories { arguments += ["--add-dir", directory] }
        if permissions.mode != .allowAll {
            for url in permissions.urls { arguments += ["--allow-url", url] }
        }
        // A deny rule beats every allow, `--allow-all` included.
        for command in request.deniedCommands {
            if let rule = Self.denyRule(command, pushes: request.pushes).rule { arguments += ["--deny-tool", rule] }
        }
        if let model = request.model { arguments += ["--model", model] }
        // With no model Copilot picks "auto", which refuses any effort and ends the session before it starts.
        if !picksItsOwnModel(request.model), !["", "default"].contains(request.effort) {
            arguments += ["--reasoning-effort", request.effort]
        }
        // Copilot otherwise uses the user's saved tier. Not with `auto`, which refuses an effort and isn't known to take a tier.
        if !picksItsOwnModel(request.model) {
            arguments += ["--context", request.context.isEmpty ? "default" : request.context]
        }
        return arguments
    }

    /// A command rule as Copilot can take it, and what to tell the user where that isn't what they wrote.
    struct ShellRule: Equatable {
        var rule: String?
        var note: String?
    }

    /// The tools `copilot help permissions` (1.0.124) names as matched with their subcommand. It adds "and similar
    /// tools" without saying which.
    static let subcommandTools: Set<String> = ["git", "gh", "npm", "pnpm", "yarn", "cargo", "go", "pip", "mvn", "gradle", "dotnet"]

    /// What `shell(...)` can name: one command with `:*`, or a command and its first subcommand. A longer rule, or one
    /// whose second word is an option, matches nothing as written.
    private static func nameable(_ command: String) -> (words: [String], kept: [String]) {
        let words = command.split(whereSeparator: \.isWhitespace).map(String.init)
        let kept = words.count > 1 && !words[1].hasPrefix("-") ? Array(words.prefix(2)) : Array(words.prefix(1))
        return (words, kept)
    }

    private static func shell(_ words: [String]) -> String {
        words.count == 1 ? "shell(\(words[0]):*)" : "shell(\(words.joined(separator: " ")))"
    }

    /// A deny rule Copilot can't express denies the broader command it can, which is the safe side.
    /// - Parameter pushes: For a session that has to push: a rule is left out rather than widened to stop every push.
    static func denyRule(_ command: String, pushes: Bool = false) -> ShellRule {
        let (words, kept) = nameable(command)
        guard !kept.isEmpty else { return ShellRule() }
        let written = words.joined(separator: " ")
        guard kept != words else {
            let unsure = kept.count == 2 && !subcommandTools.contains(kept[0])
            return ShellRule(rule: shell(kept), note: unsure
                ? "Copilot may not hold the deny rule `\(written)`: it reads a second word only for git, gh, npm and similar tools. Deny `\(kept[0])` to be sure."
                : nil)
        }
        let broader = kept.joined(separator: " ")
        if pushes, broader == "git push" || broader == "git" {
            return ShellRule(note: "Copilot can't deny `\(written)` without denying every push, which a session on the branch needs, so that rule doesn't hold there.")
        }
        return ShellRule(rule: shell(kept), note: "Copilot can't deny `\(written)` alone, so it denies every `\(broader)` command.")
    }

    /// An allow rule is never widened: one Copilot can't express is left out.
    static func allowRule(_ command: String) -> ShellRule {
        let (words, kept) = nameable(command)
        guard !kept.isEmpty else { return ShellRule() }
        guard kept != words else { return ShellRule(rule: shell(kept)) }
        return ShellRule(note: "Copilot can't allow `\(words.joined(separator: " "))` alone, so that rule is left out and it isn't allowed.")
    }

    /// Copilot's `defaultMode` setting can otherwise start a terminal session in plan mode, which writes no
    /// findings file, or in autopilot. It doesn't apply to `-p` runs.
    static let terminalMode = ["--mode", "interactive"]

    public func arguments(_ request: LaunchRequest) throws -> [String] {
        var arguments = try options(request)
        if let session = request.sessionID { arguments += ["--session-id", session] }
        if request.mode == .headless {
            arguments += ["-s", "--output-format", "json", "--no-ask-user"]
        } else {
            arguments += Self.terminalMode
        }
        return arguments + request.extraArgs + [request.mode == .headless ? "-p" : "-i", request.prompt]
    }

    public func resumeArguments(sessionID: String, _ request: LaunchRequest) throws -> [String] {
        try validate([sessionID])
        var request = request
        request.sessionID = nil
        // A resumed session keeps the mode it was saved in, which may be plan if it started before PR Patrol named one.
        return ["--resume=\(sessionID)"] + Self.terminalMode + (try options(request)) + request.extraArgs
    }

    /// The event schema isn't documented, so the session id and model are taken wherever they sit.
    /// Seen in 1.0.121: `assistant.message` carries the answer in `data.content`, and a denied tool ends in a
    /// failed `tool.execution_complete` whose error starts "Permission to run this tool was denied". Its assisted approval
    /// (`auto`) refuses with "Permission denied because no interactive user response was available" (1.0.122).
    public func consume(_ line: Data, into outcome: inout HeadlessOutcome) -> String? {
        guard let value = try? JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed) else {
            return String(decoding: line, as: UTF8.self)
        }
        func walk(_ value: Any, key: String) {
            switch value {
            case let object as [String: Any]:
                for (key, value) in object { walk(value, key: key) }
            case let array as [Any]:
                for value in array { walk(value, key: key) }
            case let string as String:
                switch key {
                case "sessionId", "session_id": outcome.sessionID = string
                case "model": outcome.modelReported = string
                // The fallback block, wherever the answer carrying it sits.
                case "content", "text", "message", "result":
                    if string.contains("prpatrol-findings") { outcome.finalMessage = string }
                default: break
                }
            default:
                break
            }
        }
        walk(value, key: "")
        guard let event = value as? [String: Any] else { return nil }
        let data = event["data"] as? [String: Any] ?? [:]
        // What is shown is what was said and what was done, not the stream: it carries the whole prompt, the loaded
        // skills and every fragment of every answer too (checked on 1.0.124).
        switch event["type"] as? String {
        case "assistant.message":
            guard let content = data["content"] as? String, !content.isEmpty else { return nil }
            outcome.finalMessage = content
            return content
        case "tool.execution_start":
            return "▸ " + Self.describe(tool: data["toolName"] as? String ?? "tool", arguments: data["arguments"] as? [String: Any])
        case "tool.execution_complete":
            let error = (data["error"] as? [String: Any])?["message"] as? String
            let refusals = ["Permission to run this tool was denied", "Permission denied because no interactive user response"]
            if data["success"] as? Bool == false, let error, refusals.contains(where: error.hasPrefix) {
                outcome.deniedCount += 1
                return "A command was refused: \(error)"
            }
            return data["success"] as? Bool == false ? "✗ " + (error ?? "a tool failed") : nil
        case "result":
            let code = event["exitCode"] as? Int ?? 0
            return code == 0 ? "Finished" : "Finished with exit code \(code)"
        case "session.start":
            return "Session started"
        default:
            return nil
        }
    }

    /// "bash: ls -la", from what the tool was given.
    static func describe(tool: String, arguments: [String: Any]?) -> String {
        let detail = (arguments?["command"] ?? arguments?["path"] ?? arguments?["file_path"] ?? arguments?["pattern"] ?? arguments?["description"]) as? String
        let line = detail?.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init)
        return tool + (line.map { ": \($0.count > 200 ? String($0.prefix(200)) + "…" : $0)" } ?? "")
    }
}
