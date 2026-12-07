import Foundation

/// What an installed CLI's own output says it accepts. A nil list means it didn't say.
public struct AgentCapabilities: Equatable, Sendable {
    public var models: [String]?
    /// Why the list of models is shorter than it could be, if the CLI said.
    public var modelsNote: String?
    public var efforts: [String]?

    public init(models: [String]? = nil, modelsNote: String? = nil, efforts: [String]? = nil) {
        self.models = models
        self.modelsNote = modelsNote
        self.efforts = efforts
    }
}

/// Reads what an option accepts out of a CLI's help text.
enum HelpText {
    /// The lines describing one option, joined: from the line that introduces it to the next option or unindented line.
    static func description(of option: String, in help: String) -> String? {
        var lines: [Substring] = []
        for line in help.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop(while: \.isWhitespace)
            if lines.isEmpty {
                if introduces(option, trimmed) { lines.append(trimmed) }
            } else if trimmed.hasPrefix("-") || line.first?.isWhitespace == false {
                break
            } else {
                lines.append(trimmed)
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// Whether a line starts with the option among its flags, as in `-m, --model <MODEL>`.
    private static func introduces(_ option: String, _ line: Substring) -> Bool {
        for word in line.split(whereSeparator: \.isWhitespace) {
            if word.hasPrefix("-") {
                if word.trimmingCharacters(in: [","]) == option { return true }
            } else if !word.hasPrefix("<"), !word.hasPrefix("[") {
                return false
            }
        }
        return false
    }

    /// The values an option's description lists: "[possible values: a, b]", or a bracketed "(a, b, c)".
    static func values(of option: String, in help: String) -> [String]? {
        guard let text = description(of: option, in: help) else { return nil }
        if let match = text.firstMatch(of: /\[possible values: ([^\]]+)\]/) { return list(match.1) }
        return text.matches(of: /\(([^()]+)\)/).lazy.compactMap { list($0.1) }.first { $0.count > 1 }
    }

    private static func list(_ text: Substring) -> [String]? {
        let values = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let plain = values.allSatisfy { $0.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.-]*/) != nil }
        return plain && !values.isEmpty ? values : nil
    }
}

/// What is known when an effort is chosen for a run.
public struct EffortQuery: Sendable {
    /// Nil when the CLI is left to choose.
    public var model: String?
    public var capabilities: AgentCapabilities
    public var config: AgentConfig

    public init(model: String?, capabilities: AgentCapabilities = .init(), config: AgentConfig = .init()) {
        self.model = model
        self.capabilities = capabilities
        self.config = config
    }
}

/// Something to know about a model or effort before a run starts.
public struct SettingNotice: Equatable, Sendable {
    public var text: String
    /// False when the setting is only unchecked, unpinned, or left out of the run.
    public var isProblem: Bool

    public init(text: String, isProblem: Bool) {
        self.text = text
        self.isProblem = isProblem
    }
}

/// Matches model names against patterns in which `*` stands for any run of characters.
enum ModelPattern {
    /// A model as patterns see it: `default` when the CLI chooses, and without a bracketed suffix such as Claude Code's `[1m]`.
    static func name(_ model: String?) -> String {
        let model = model.flatMap { $0.isEmpty ? nil : $0 } ?? "default"
        return String(model.prefix { $0 != "[" }).lowercased()
    }

    static func matches(_ pattern: String, _ name: String) -> Bool {
        let expression = NSRegularExpression.escapedPattern(for: pattern.lowercased()).replacingOccurrences(of: "\\*", with: ".*")
        return name.range(of: "^\(expression)$", options: .regularExpression) != nil
    }
}
