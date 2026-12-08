import Foundation
import Yams

/// The settings a harness suggests, from its front matter.
public struct HarnessDefaults: Codable, Equatable, Sendable {
    public var agent: AgentKind?
    public var model: String?
    public var effort: String?
    public var context: String?
    public var mode: SessionMode?

    public init(
        agent: AgentKind? = nil, model: String? = nil, effort: String? = nil,
        context: String? = nil, mode: SessionMode? = nil
    ) {
        self.agent = agent
        self.model = model
        self.effort = effort
        self.context = context
        self.mode = mode
    }

    enum CodingKeys: String, CodingKey {
        case agent, model, effort, context, mode
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
        agent = try values.decodeIfPresent(AgentKind.self, forKey: .agent)
        model = try values.decodeIfPresent(String.self, forKey: .model)
        effort = try values.decodeIfPresent(String.self, forKey: .effort)
        context = try values.decodeIfPresent(String.self, forKey: .context)
        mode = try values.decodeIfPresent(SessionMode.self, forKey: .mode)
    }

    public var isEmpty: Bool { self == HarnessDefaults() }

    public var override: SettingsOverride {
        let orchestrator = model == nil && effort == nil && context == nil
            ? nil : OrchestratorOverride(model: model, effort: effort, context: context)
        return SettingsOverride(agent: agent, orchestrator: orchestrator, mode: mode)
    }
}

/// A review prompt with its front matter (SPEC §7.1).
public struct Harness: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var description: String
    public var defaults: HarnessDefaults
    public var body: String
    /// Whether its reviews write a Change Brief. Nil, as most files leave it, means they do.
    public var brief: Bool?

    public init(
        id: String, name: String, description: String = "", defaults: HarnessDefaults = HarnessDefaults(), body: String,
        brief: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.defaults = defaults
        self.body = body
        self.brief = brief
    }

    public var writesBrief: Bool { brief ?? true }

    /// Whether a run with this harness writes a brief: as chosen for the run, otherwise as the harness says. A re-check
    /// never does, whatever its file says, so that a home's existing Re-check harness needn't change.
    public func writesBrief(chosen: Bool?) -> Bool {
        id == HarnessTemplate.recheckID ? false : chosen ?? writesBrief
    }

    private struct FrontMatter: Codable {
        var id: String
        var name: String
        var description: String?
        var defaults: HarnessDefaults?
        var brief: Bool?

        enum CodingKeys: String, CodingKey {
            case id, name, description, defaults, brief
        }

        init(_ harness: Harness) {
            id = harness.id
            name = harness.name
            description = harness.description.isEmpty ? nil : harness.description
            defaults = harness.defaults.isEmpty ? nil : harness.defaults
            brief = harness.brief
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.strictContainer(keyedBy: CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            name = try values.decode(String.self, forKey: .name)
            description = try values.decodeIfPresent(String.self, forKey: .description)
            defaults = try values.decodeIfPresent(HarnessDefaults.self, forKey: .defaults)
            brief = try values.decodeIfPresent(Bool.self, forKey: .brief)
        }
    }

    /// Splits markdown into its front matter, if any, and body.
    public static func split(_ text: String) -> (frontMatter: String?, body: String) {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        if lines.first?.hasPrefix("\u{FEFF}") == true { lines[0] = lines[0].dropFirst() }
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else { return (nil, text) }
        let front = lines[1..<end].joined(separator: "\n")
        let body = lines[(end + 1)...].joined(separator: "\n")
        return (front, String(body.drop { $0 == "\n" }))
    }

    public init(parsing text: String) throws {
        let parts = Self.split(text)
        guard let front = parts.frontMatter else {
            throw HarnessError("The file needs front matter between two --- lines.")
        }
        let decoded: FrontMatter
        do {
            decoded = try YAMLDecoder().decode(FrontMatter.self, from: front)
        } catch let error as DecodingError {
            throw HarnessError("Front matter: \(Self.describe(error))")
        } catch {
            throw HarnessError("Front matter isn't valid YAML: \(error)")
        }
        self.init(
            id: decoded.id, name: decoded.name, description: decoded.description ?? "",
            defaults: decoded.defaults ?? HarnessDefaults(), body: parts.body, brief: decoded.brief
        )
        try validate()
    }

    private static func describe(_ error: DecodingError) -> String {
        func at(_ context: DecodingError.Context) -> String {
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? "" : "\(path): "
        }
        switch error {
        case .keyNotFound(let key, _): return "missing \"\(key.stringValue)\""
        case .dataCorrupted(let context), .typeMismatch(_, let context), .valueNotFound(_, let context):
            return at(context) + context.debugDescription
        @unknown default: return "\(error)"
        }
    }

    public func validate() throws {
        guard ConfigValidator.isHarnessID(id), id.count <= 100 else {
            throw HarnessError("\"\(id)\" isn't a valid id: use letters, digits, dots, hyphens and underscores.")
        }
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw HarnessError("The harness needs a name.") }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw HarnessError("The prompt body is empty.") }
        for value in [defaults.model, defaults.effort, defaults.context].compactMap({ $0 })
        where value.isEmpty || value.hasPrefix("-") || value.contains(where: \.isNewline) {
            throw HarnessError("\"\(value)\" isn't a valid default.")
        }
    }

    public func text() throws -> String {
        try validate()
        let encoder = YAMLEncoder()
        encoder.options.allowUnicode = true
        return "---\n\(try encoder.encode(FrontMatter(self)))---\n\n\(body.hasSuffix("\n") ? body : body + "\n")"
    }
}

public struct HarnessError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
