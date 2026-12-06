import Foundation

/// GitHub Copilot CLI. Unverified against a real install: built from GitHub's documentation
/// (see docs/agent-cli-notes.md).
public struct CopilotAdapter: AgentAdapter {
    public init() {}

    public var kind: AgentKind { .copilot }
    public var executableNames: [String] { ["copilot"] }
    public var preassignsSessionID: Bool { true }
    public var knownEfforts: [String] { ["low", "medium", "high", "xhigh", "max"] }
    public var knownContexts: [String] { ["default", "long_context"] }
    public var versionArguments: [String] { ["--version"] }
    // No non-interactive login check is documented.
    public var authArguments: [String]? { nil }

    public func composeModel(_ model: String?, effort: String, context: String, config: AgentConfig, available: [String]) throws -> String? {
        guard knownContexts.contains(context) || context.isEmpty else {
            throw AgentError("Copilot has no \"\(context)\" context; use default or long_context.")
        }
        return model.flatMap { $0.isEmpty ? nil : $0 }
    }

    private func options(_ request: LaunchRequest) throws -> [String] {
        try validate([request.model, request.effort, request.context, request.sessionID])
        var arguments = ["--allow-all-tools"]
        for command in request.deniedCommands {
            // `:*` covers every subcommand of a single command; a two-word rule is written as is.
            arguments += ["--deny-tool", command.contains(" ") ? "shell(\(command))" : "shell(\(command):*)"]
        }
        if let model = request.model { arguments += ["--model", model] }
        if !["", "default"].contains(request.effort) { arguments += ["--effort", request.effort] }
        if !["", "default"].contains(request.context) { arguments += ["--context", request.context] }
        return arguments
    }

    public func arguments(_ request: LaunchRequest) throws -> [String] {
        var arguments = try options(request)
        if let session = request.sessionID { arguments += ["--session-id", session] }
        if request.mode == .headless {
            arguments += ["-s", "--output-format", "json", "--no-ask-user"]
        }
        return arguments + request.extraArgs + [request.mode == .headless ? "-p" : "-i", request.prompt]
    }

    public func resumeArguments(sessionID: String, _ request: LaunchRequest) throws -> [String] {
        try validate([sessionID])
        var request = request
        request.sessionID = nil
        return ["--resume=\(sessionID)"] + (try options(request)) + request.extraArgs
    }

    /// The event schema isn't documented, so this looks only for what it needs, wherever it sits.
    public func consume(_ line: Data, into outcome: inout HeadlessOutcome) -> String? {
        guard let value = try? JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed) else {
            return String(decoding: line, as: UTF8.self)
        }
        var text: [String] = []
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
                case "content", "text", "message", "result":
                    text.append(string)
                    if string.contains("prpatrol-findings") { outcome.finalMessage = string }
                default: break
                }
            default:
                break
            }
        }
        walk(value, key: "")
        return text.isEmpty ? nil : text.joined(separator: "\n")
    }
}
