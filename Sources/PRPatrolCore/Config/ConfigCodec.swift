import Foundation
import Yams

public struct ConfigError: LocalizedError, Equatable {
    public let problems: [String]

    public init(_ problems: [String]) {
        self.problems = problems
    }

    public init(_ problem: String) {
        problems = [problem]
    }

    public var errorDescription: String? { problems.joined(separator: "\n") }
}

/// Converts between `config.yaml` text and a validated `Config`.
public enum ConfigCodec {
    public static func decode(_ text: String) throws -> Config {
        let config: Config
        do {
            // An empty document would otherwise mean "all defaults", silently dropping every
            // repository if the file were caught mid-save.
            guard try Yams.compose(yaml: text) != nil else { throw ConfigError("config.yaml is empty.") }
            config = try YAMLDecoder().decode(Config.self, from: text)
        } catch let error as ConfigError {
            throw error
        } catch let error as DecodingError {
            throw ConfigError(describe(error))
        } catch {
            throw ConfigError("Invalid YAML: \(error)")
        }
        let problems = ConfigValidator.problems(in: config)
        guard problems.isEmpty else { throw ConfigError(problems) }
        return config
    }

    public static func encode(_ config: Config) throws -> String {
        let problems = ConfigValidator.problems(in: config)
        guard problems.isEmpty else { throw ConfigError(problems) }
        let encoder = YAMLEncoder()
        encoder.options.allowUnicode = true
        return try encoder.encode(config)
    }

    private static func describe(_ error: DecodingError) -> String {
        func location(_ path: [any CodingKey]) -> String {
            let text = path.reduce(into: "") { result, key in
                if let index = key.intValue {
                    result += "[\(index)]"
                } else {
                    result += result.isEmpty ? key.stringValue : ".\(key.stringValue)"
                }
            }
            return text.isEmpty ? "config.yaml" : text
        }
        switch error {
        case .dataCorrupted(let context):
            let detail = context.underlyingError.map { "\($0)" } ?? context.debugDescription
            return "\(location(context.codingPath)): \(detail)"
        case .keyNotFound(let key, let context):
            return "\(location(context.codingPath)): missing required key \"\(key.stringValue)\""
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            return "\(location(context.codingPath)): \(context.debugDescription)"
        @unknown default:
            return "\(error)"
        }
    }
}
