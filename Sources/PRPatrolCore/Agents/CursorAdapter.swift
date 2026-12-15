import Foundation

/// Cursor's CLI, `cursor-agent`. Its flags were taken from the spec, and its documentation now redirects to Grok
/// Build's, which is a different CLI with its own adapter (see docs/agent-cli-notes.md).
public struct CursorAdapter: AgentAdapter {
    public init() {}

    /// The words a model's name ends with to say its effort.
    private static let effortSuffixes = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    public var kind: AgentKind { .cursor }
    public var displayName: String { "cursor-agent" }
    public var unpinnedModel: String { "auto" }
    public var unpinnedModelMeaning: String { "Cursor picks the model for each review" }
    public var executableNames: [String] { ["cursor-agent", "agent"] }
    public var preassignsSessionID: Bool { false }
    // Effort and context are part of the model slug.
    public var knownEfforts: [String] { Self.effortSuffixes }
    public var knownContexts: [String] { ["default"] }
    public var versionArguments: [String] { ["--version"] }
    public var aboutArguments: [String]? { ["about"] }
    public var authArguments: [String]? { ["status"] }
    public var modelListArguments: [String]? { ["--list-models"] }
    public var requiresListedModel: Bool { true }

    public func identityProblem(name: String, version: String, about: String) -> String? {
        // Grok Build installs itself as `agent` too.
        if GrokAdapter.isGrokBuild(version: version) {
            return "`\(name)` is Grok Build (\(version.prefix(40))), which PR Patrol runs as grok, not cursor. "
                + "`cursor-agent update --channel cursor` switches it back."
        }
        // `agent` is a name anything might use.
        if name == "agent", !(version + about).lowercased().contains("cursor") {
            return "The `agent` command on the PATH doesn't identify itself as Cursor's."
        }
        return nil
    }

    public func authProblem(_ result: ProcessResult) -> String? {
        let text = (result.outputText + result.errorText).lowercased()
        let signedOut = ["not logged in", "not authenticated"].contains { text.contains($0) }
        return signedOut ? "The Cursor CLI isn't signed in. Run `cursor-agent login`." : nil
    }

    /// The efforts a model is listed at: low and high for "gpt-5" when "gpt-5-low" and "gpt-5-high" are listed.
    static func namedEfforts(of model: String, in listed: [String]) -> [String] {
        model.isEmpty ? [] : effortSuffixes.filter { listed.contains("\(model)-\($0)") }
    }

    /// Effort is only ever part of a model's name, so the levels on offer are the ones there are names for.
    public func efforts(for query: EffortQuery) -> [String] {
        let model = query.model ?? ""
        let mapped = query.config.modelSlugs.filter { $0.model == model }.map(\.effort)
        return (mapped + Self.namedEfforts(of: model, in: query.capabilities.models ?? []))
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    public func effortNotice(_ effort: String, for query: EffortQuery) -> SettingNotice? {
        let model = query.model ?? ""
        let listed = query.capabilities.models ?? []
        let mapped = query.config.modelSlugs.contains { $0.model == model && $0.effort == effort }
        guard !["", "default"].contains(effort), !mapped, !listed.contains("\(model)-\(effort)") else { return nil }
        let named = Self.namedEfforts(of: model, in: listed)
        guard named.isEmpty else {
            return SettingNotice(text: "cursor-agent lists \"\(model)\" at \(named.joined(separator: ", ")), not \"\(effort)\".", isProblem: true)
        }
        let missing = model.isEmpty || listed.isEmpty ? "" : ", and lists no \"\(model)-\(effort)\""
        return SettingNotice(
            text: "Not used: cursor-agent sets effort through the model's name\(missing). "
                + "Pick a name that carries the effort you want, or map this choice in agents.cursor.modelSlugs.",
            isProblem: false
        )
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

    /// Effort is part of the model's name, so leaving it out leaves it to the name, not to the user's settings.
    public func effortProblem(_ effort: String, model: String?) -> String? { nil }

    public func composeModel(_ model: String?, effort: String, context: String, config: AgentConfig, available: [String]) throws -> String {
        let model = modelOrUnpinned(model)
        let mapped = config.modelSlugs.first { $0.model == model && $0.effort == effort && $0.context == context }
        let named = "\(model)-\(effort)"
        let slug = mapped?.slug ?? (available.contains(named) ? named : model)
        if slug != unpinnedModel, !available.isEmpty, !available.contains(slug) {
            throw AgentError(
                "Cursor doesn't list a model \"\(slug)\". For \(model) with \(effort) effort and \(context) context, "
                    + "add an entry to agents.cursor.modelSlugs, or set the model to a listed slug."
            )
        }
        return slug
    }

    private func options(_ request: LaunchRequest) throws -> [String] {
        let permissions = request.permissions
        try validate([request.model] + permissions.values)
        // Without `--force` a command not allowed in `.cursor/cli.json` asks, or in a headless run is refused.
        let effective = AgentPermissionSupport.resolve(.cursor, mode: permissions.mode, sandbox: permissions.sandbox)
        var arguments: [String]
        switch effective.mode {
        case .restricted: arguments = []
        // Its classifier can't be combined with `--force`, and only holds deny rules with the sandbox on.
        case .auto: arguments = ["--auto-review"]
        case .standard, .allowAll: arguments = ["--force"]
        }
        if effective.sandbox { arguments += ["--sandbox", "enabled"] }
        if let model = request.model { arguments += ["--model", model] }
        for directory in permissions.directories { arguments += ["--add-dir", directory] }
        return arguments
    }

    public func arguments(_ request: LaunchRequest) throws -> [String] {
        var arguments: [String] = []
        if request.mode == .headless {
            arguments += ["-p", "--output-format", "stream-json", "--workspace", request.worktree, "--trust"]
        }
        // Extra arguments follow PR Patrol's flags; the positional prompt has to stay last.
        return arguments + (try options(request)) + request.extraArgs + [request.prompt]
    }

    public func resumeArguments(sessionID: String, _ request: LaunchRequest) throws -> [String] {
        try validate([sessionID])
        return ["--resume", sessionID] + (try options(request)) + request.extraArgs
    }

    private struct Permissions: Encodable {
        struct Rules: Encodable {
            var allow: [String]
            var deny: [String]
        }
        var permissions: Rules
    }

    public func worktreeFiles(deniedCommands: [String], permissions: LaunchPermissions) throws -> [String: Data] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let allow = permissions.mode == .restricted
            ? (permissions.allowedCommands + ["mv"]).map { "Shell(\($0))" } + ["Write(\(WorktreeManager.scratch)/**)"] : []
        let file = Permissions(permissions: .init(allow: allow, deny: deniedCommands.map { "Shell(\($0))" }))
        return [".cursor/cli.json": try encoder.encode(file)]
    }

    public func consume(_ line: Data, into outcome: inout HeadlessOutcome) -> String? {
        StreamJSON.consume(line, into: &outcome)
    }

    static func saysHeadlessIsDisabled(_ errorOutput: String) -> Bool {
        let text = errorOutput.lowercased()
        let admin = ["admin", "team", "organization"].contains { text.contains($0) }
        return text.contains("disabled") && (admin || text.contains("headless") || text.contains("print mode"))
    }

    public func explain(errorOutput: String) -> String? {
        Self.saysHeadlessIsDisabled(errorOutput)
            ? "Your Cursor team appears to have disabled headless mode. Use an interactive session instead." : nil
    }
}
