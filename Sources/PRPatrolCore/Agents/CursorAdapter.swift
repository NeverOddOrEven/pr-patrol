import Foundation

/// Cursor's CLI, in either of its two forms. Neither could be run here, so both come from documentation
/// (see docs/agent-cli-notes.md).
///
/// - `grok`: Cursor's CLI became Grok Build, documented at docs.grok.com and in the xai-org/grok-build repository.
/// - `legacy`: the earlier `cursor-agent`, whose flags were taken from the spec and are documented nowhere now.
public struct CursorAdapter: AgentAdapter {
    public enum Flavour: Equatable, Sendable {
        case grok, legacy

        /// Grok Build's versions start with 2. ("grok 2.0.9 (...)"); the old CLI's were dates (2025.10.28).
        public static func of(version: String) -> Flavour {
            let text = version.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if text.contains("grok") || text.wholeMatch(of: /2\.\d.*/) != nil { return .grok }
            return .legacy
        }
    }

    public let flavour: Flavour

    public init(flavour: Flavour = .grok) { self.flavour = flavour }

    public var kind: AgentKind { .cursor }
    public var executableNames: [String] { ["grok", "cursor-agent", "agent"] }
    /// Grok Build starts a session with an id given to it; the old CLI reports its own.
    public var preassignsSessionID: Bool { flavour == .grok }
    // Grok Build takes an effort flag. For the old CLI, effort and context are part of the model slug.
    public var knownEfforts: [String] {
        flavour == .grok ? ["default", "none", "minimal", "low", "medium", "high", "xhigh", "max"] : ["default", "low", "medium", "high"]
    }
    public var knownContexts: [String] { ["default"] }
    public var versionArguments: [String] { ["--version"] }
    public var aboutArguments: [String]? { ["about"] }
    // Grok Build has no command that reports sign-in state, so a failed sign-in shows up in the run.
    public var authArguments: [String]? { flavour == .legacy ? ["status"] : nil }
    // Grok Build's `models` output isn't documented, so it isn't parsed.
    public var modelListArguments: [String]? { flavour == .legacy ? ["--list-models"] : nil }

    public func identityProblem(name: String, version: String, about: String) -> String? {
        // `agent` is a name anything might use.
        let described = (version + about).lowercased()
        if name == "agent", !["cursor", "grok"].contains(where: { described.contains($0) }) {
            return "The `agent` command on the PATH doesn't identify itself as Cursor's."
        }
        if name == "grok", Flavour.of(version: version) != .grok {
            return "The `grok` command on the PATH isn't the Grok Build CLI (version \(version.prefix(40)))."
        }
        return nil
    }

    public func authProblem(_ result: ProcessResult) -> String? {
        let text = (result.outputText + result.errorText).lowercased()
        let signedOut = ["not logged in", "not authenticated"].contains { text.contains($0) }
        return signedOut ? "The Cursor CLI isn't signed in. Run `cursor-agent login`." : nil
    }

    public func models(fromList output: String) -> [String] {
        let slugs = output.split(separator: "\n").compactMap { line -> String? in
            guard let word = line.split(whereSeparator: \.isWhitespace).first.map(String.init),
                  word.wholeMatch(of: /[a-z0-9][a-z0-9._\[\]=,-]*/) != nil,
                  word.contains(where: { $0 == "-" || $0.isNumber }) || word == "auto"
            else { return nil }
            return word
        }
        return Array(Set(slugs)).sorted()
    }

    public func composeModel(_ model: String?, effort: String, context: String, config: AgentConfig, available: [String]) throws -> String? {
        guard let model, !model.isEmpty else { return nil }
        if flavour == .grok {
            guard ["", "default"].contains(context) else {
                throw AgentError("Grok Build has no context setting (\"\(context)\"); use default.")
            }
            return model
        }
        let mapped = config.modelSlugs.first { $0.model == model && $0.effort == effort && $0.context == context }
        let slug = mapped?.slug ?? model
        if !available.isEmpty, !available.contains(slug) {
            throw AgentError(
                "Cursor doesn't list a model \"\(slug)\". For \(model) with \(effort) effort and \(context) context, "
                    + "add an entry to agents.cursor.modelSlugs, or set the model to a listed slug."
            )
        }
        return slug
    }

    private func options(_ request: LaunchRequest) throws -> [String] {
        try validate([request.model])
        guard flavour == .grok else {
            var arguments = ["--force"]
            if let model = request.model { arguments += ["--model", model] }
            return arguments
        }
        try validate([request.effort])
        var arguments = ["--always-approve"]
        if let model = request.model { arguments += ["--model", model] }
        if !["", "default"].contains(request.effort) { arguments += ["--effort", request.effort] }
        for command in request.deniedCommands {
            // `--deny` splits its value on commas, which would turn one rule into several.
            guard !command.contains(","), !command.contains(where: \.isNewline) else {
                throw AgentError("\"\(command)\" can't be denied through Grok Build: it contains a comma or a line break.")
            }
            // A trailing space and star, so that `gh` doesn't also stop `ghost`.
            arguments += ["--deny", "Bash(\(command) *)"]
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

    public func arguments(_ request: LaunchRequest) throws -> [String] {
        if flavour == .grok {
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
        var arguments: [String] = []
        if request.mode == .headless {
            arguments += ["-p", "--output-format", "stream-json", "--workspace", request.worktree, "--trust"]
        }
        // Extra arguments follow PR Patrol's flags; the positional prompt has to stay last.
        return arguments + (try options(request)) + request.extraArgs + [request.prompt]
    }

    public func resumeArguments(sessionID: String, _ request: LaunchRequest) throws -> [String] {
        try validate([sessionID])
        // `--resume` takes an optional value, so the `=` form keeps it from reading anything after it.
        let resume = flavour == .grok ? ["--resume=\(sessionID)"] : ["--resume", sessionID]
        return resume + (try options(request)) + request.extraArgs
    }

    private struct Permissions: Encodable {
        struct Rules: Encodable {
            var allow: [String]
            var deny: [String]
        }
        var permissions: Rules
    }

    public func worktreeFiles(deniedCommands: [String]) throws -> [String: Data] {
        // Grok Build is given its deny rules as flags; its project settings file is the pull request's to write.
        guard flavour == .legacy else { return [:] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let file = Permissions(permissions: .init(allow: [], deny: deniedCommands.map { "Shell(\($0))" }))
        return [".cursor/cli.json": try encoder.encode(file)]
    }

    public func consume(_ line: Data, into outcome: inout HeadlessOutcome) -> String? {
        StreamJSON.consume(line, into: &outcome)
    }

    public func explain(errorOutput: String) -> String? {
        let text = errorOutput.lowercased()
        let admin = ["admin", "team", "organization"].contains { text.contains($0) }
        guard text.contains("disabled"), admin || text.contains("headless") || text.contains("print mode") else { return nil }
        return "Your Cursor team appears to have disabled headless mode. Use an interactive session instead."
    }
}
