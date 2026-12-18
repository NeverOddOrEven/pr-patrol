import Foundation

/// Grok Build, documented at docs.grok.com and in the xai-org/grok-build repository (see docs/agent-cli-notes.md).
public struct GrokAdapter: AgentAdapter {
    public init() {}

    /// Grok Build's versions start with 2. ("grok 2.0.9 (...)"); cursor-agent's are dates (2025.10.28).
    public static func isGrokBuild(version: String) -> Bool {
        let text = version.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return text.contains("grok") || text.wholeMatch(of: /2\.\d.*/) != nil
    }

    public var kind: AgentKind { .grok }
    public var displayName: String { "Grok Build" }
    public var unpinnedModel: String { "default" }
    public var unpinnedModelMeaning: String { "Grok Build's default model" }
    // The other names are ones Grok Build can also be installed under; each is checked to be Grok Build.
    public var executableNames: [String] { ["grok", "agent", "cursor-agent"] }
    public var preassignsSessionID: Bool { true }
    public var knownEfforts: [String] { ["none", "minimal", "low", "medium", "high", "xhigh", "max"] }
    public var knownContexts: [String] { ["default"] }
    public var versionArguments: [String] { ["--version"] }
    // Being signed out isn't refused here: `grok models` reports it, and it is shown as a note beside the model list.
    public var authArguments: [String]? { nil }
    public var modelListArguments: [String]? { ["models"] }
    public var effortOption: String? { "--reasoning-effort" }
    public var catalogedEfforts: [ModelEfforts] { ModelEffortCatalog.grokBuild }

    public func identityProblem(name: String, version: String, about: String) -> String? {
        Self.isGrokBuild(version: version) ? nil : "\(name) isn't the Grok Build CLI (version \(version.prefix(40)))."
    }

    /// The lines under "Available models:", each an id, with `*` marking the one in use.
    public func models(fromList output: String) -> [String] {
        var models: [String] = []
        var listing = false
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !listing {
                listing = trimmed.lowercased().hasPrefix("available models")
            } else if let id = trimmed.drop(while: { $0 == "*" || $0.isWhitespace }).split(whereSeparator: \.isWhitespace).first,
                      id.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._:\/-]*/) != nil {
                models.append(String(id))
            } else if !models.isEmpty {
                break
            }
        }
        return models
    }

    public func modelListNote(_ output: String) -> String? {
        output.lowercased().contains("not authenticated")
            ? "Grok Build says it isn't signed in, so it lists only its default model. Run `grok login`." : nil
    }

    public func composeModel(_ model: String?, effort: String, context: String, config: AgentConfig, available: [String]) throws -> String {
        guard ["", "default"].contains(context) else {
            throw AgentError("Grok Build has no context setting (\"\(context)\"); use default.")
        }
        if let problem = effortProblem(effort, model: model) { throw AgentError(problem) }
        return modelOrUnpinned(model)
    }

    private func options(_ request: LaunchRequest) throws -> [String] {
        let permissions = request.permissions
        try validate([request.model, request.effort] + permissions.values)
        var arguments: [String] = []
        // Its `auto` isn't verified, so it comes out as `standard`.
        let effective = AgentPermissionSupport.resolve(.grok, mode: permissions.mode, sandbox: permissions.sandbox)
        if effective.mode == .restricted {
            // Named here, so that `ui.permission_mode` in the user's config can't loosen it.
            arguments += ["--permission-mode", request.mode == .headless ? "dontAsk" : "default"]
            for command in permissions.allowedCommands + ["mv"] {
                try Self.checkRule(command, "allowed")
                // Not the bare `Bash(cmd)` as well: that is a prefix with no word boundary, so `ls` would allow `lsof`
                // and `git diff` would allow `git difftool`, which runs any command. The cost is the command with
                // nothing after it, where Grok Build's own read-only list doesn't cover it.
                arguments += ["--allow", "Bash(\(command) *)"]
            }
            arguments += ["--allow", "Edit(\(WorktreeManager.scratch)/**)"]
        } else {
            arguments.append("--always-approve")
        }
        if let model = request.model { arguments += ["--model", model] }
        if !["", "default"].contains(request.effort) { arguments += ["--effort", request.effort] }
        for directory in permissions.directories { arguments += ["--add-dir", directory] }
        for command in request.deniedCommands {
            try Self.checkRule(command, "denied")
            // A trailing space and star, so that `gh` doesn't also stop `ghost`.
            arguments += ["--deny", "Bash(\(command) *)"]
            // That glob needs something after the command, so `git push` alone would pass. The bare form is a prefix
            // with no word boundary, which for a command and its subcommand stops little else. It does stop the push a
            // session on the branch is told to make where the rule is the start of it, as `git push --force` is, so
            // there the bare form is left out.
            let stopsThePush = request.pushes && Self.leasePush.hasPrefix(command)
            if command.contains(where: \.isWhitespace), !stopsThePush { arguments += ["--deny", "Bash(\(command))"] }
        }
        let grok = request.grok
        if grok.trust { arguments.append("--trust") }
        if grok.hardened { arguments += ["--no-memory", "--deny", "Read(**/.grok/auth.json)"] }
        if !grok.sandbox.isEmpty {
            guard GrokSettings.sandboxProfiles.contains(grok.sandbox) else {
                throw AgentError("\"\(grok.sandbox)\" isn't a Grok sandbox profile PR Patrol uses.")
            }
            arguments += ["--sandbox", grok.sandbox]
        }
        return arguments
    }

    /// How the push begins that `PushTarget` gives a session for a branch it rewrote.
    static let leasePush = "git push --force-with-lease="

    /// `--allow` and `--deny` split their value on commas, which would turn one rule into several.
    static func checkRule(_ command: String, _ use: String) throws {
        guard !command.contains(","), !command.contains(where: \.isNewline) else {
            throw AgentError("\"\(command)\" can't be \(use) through Grok Build: it contains a comma or a line break.")
        }
    }

    public func arguments(_ request: LaunchRequest) throws -> [String] {
        var arguments: [String]
        if request.mode == .headless {
            // The messages stream carries the model, the session and the final text.
            arguments = ["-p", request.prompt, "--output-format", "streaming-messages-json", "--cwd", request.worktree]
        } else {
            arguments = [request.prompt]
        }
        if let session = request.sessionID {
            try validate([session])
            arguments += ["--session-id", session]
        }
        // `--trust` only when the repository opts in: it records a grant for a folder a pull request chose the content of.
        return arguments + (try options(request)) + request.extraArgs
    }

    public func resumeArguments(sessionID: String, _ request: LaunchRequest) throws -> [String] {
        try validate([sessionID])
        // `--resume` takes an optional value, so the `=` form keeps it from reading anything after it.
        return ["--resume=\(sessionID)"] + (try options(request)) + request.extraArgs
    }

    public func consume(_ line: Data, into outcome: inout HeadlessOutcome) -> String? {
        StreamJSON.consume(line, into: &outcome)
    }

    public func explain(errorOutput: String) -> String? {
        CursorAdapter.saysHeadlessIsDisabled(errorOutput)
            ? "Your team appears to have disabled headless mode in Grok Build. Use an interactive session instead." : nil
    }
}
