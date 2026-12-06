import Foundation

/// The Cursor CLI. Unverified: built from the spec, with no CLI or legacy documentation available
/// (see docs/agent-cli-notes.md).
public struct CursorAdapter: AgentAdapter {
    public init() {}

    public var kind: AgentKind { .cursor }
    public var executableNames: [String] { ["cursor-agent", "agent"] }
    public var preassignsSessionID: Bool { false }
    // Effort and context are part of the model slug.
    public var knownEfforts: [String] { ["default", "low", "medium", "high"] }
    public var knownContexts: [String] { ["default"] }
    public var versionArguments: [String] { ["--version"] }
    public var aboutArguments: [String]? { ["about"] }
    public var authArguments: [String]? { ["status"] }
    public var modelListArguments: [String]? { ["--list-models"] }

    public func identityProblem(name: String, version: String, about: String) -> String? {
        let version = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if version.lowercased().contains("grok") || version.hasPrefix("2.") {
            return """
            This is the Grok Build CLI that replaced the Cursor CLI, which PR Patrol doesn't support yet. \
            `cursor-agent update --channel cursor` switches back.
            """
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

    /// Slugs from the list output: the first word of each line that looks like one.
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
        var arguments = ["--force"]
        if let model = request.model { arguments += ["--model", model] }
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

    public func worktreeFiles(deniedCommands: [String]) throws -> [String: Data] {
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
