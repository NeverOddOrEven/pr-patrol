import CryptoKit
import Foundation

public enum DiffSide: String, Codable, Sendable {
    case left = "LEFT"
    case right = "RIGHT"
}

/// What a stack-aware review says about a finding that a pull request stacked above deals with.
public struct LaterInStack: Codable, Equatable, Sendable {
    public var number: Int
    public var evidence: String

    public init(number: Int, evidence: String) {
        self.number = number
        self.evidence = evidence
    }

    enum CodingKeys: String, CodingKey {
        case number, evidence
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        number = try Self.number(in: values, forKey: .number)
        evidence = try values.decodeIfPresent(String.self, forKey: .evidence) ?? ""
    }

    /// Agents write pull requests as "#14" as often as 14.
    static func number<Key: CodingKey>(in values: KeyedDecodingContainer<Key>, forKey key: Key) throws -> Int {
        if let number = try? values.decode(Int.self, forKey: key) { return number }
        let text = try values.decode(String.self, forKey: key).trimmingCharacters(in: .whitespaces)
        guard let number = Int(text.hasPrefix("#") ? String(text.dropFirst()) : text) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: "\"\(text)\" isn't a pull request number")
        }
        return number
    }
}

public struct ReviewFinding: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var path: String
    public var line: Int
    public var startLine: Int?
    public var side: DiffSide
    public var quote: String
    public var severity: Severity
    public var finding: String
    public var problem: String
    public var consequence: String
    public var recommendation: String
    public var suggestion: String?
    public var category: String
    public var confidence: Double?
    /// Set when a pull request stacked above this one deals with it.
    public var laterInStack: LaterInStack?

    public init(
        id: String, path: String, line: Int, startLine: Int? = nil, side: DiffSide = .right, quote: String,
        severity: Severity = .medium, finding: String, problem: String = "", consequence: String = "",
        recommendation: String = "", suggestion: String? = nil, category: String = "correctness", confidence: Double? = nil,
        laterInStack: LaterInStack? = nil
    ) {
        self.id = id
        self.path = path
        self.line = line
        self.startLine = startLine
        self.side = side
        self.quote = quote
        self.severity = severity
        self.finding = finding
        self.problem = problem
        self.consequence = consequence
        self.recommendation = recommendation
        self.suggestion = suggestion
        self.category = category
        self.confidence = confidence
        self.laterInStack = laterInStack
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func enumerated<Value: RawRepresentable>(_ key: CodingKeys, _ fold: (String) -> String) throws -> Value
        where Value.RawValue == String {
            let raw = try values.decode(String.self, forKey: key)
            guard let value = Value(rawValue: fold(raw.trimmingCharacters(in: .whitespaces))) else {
                throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: "\"\(raw)\" isn't allowed")
            }
            return value
        }
        id = try values.decode(String.self, forKey: .id)
        path = try values.decode(String.self, forKey: .path)
        line = try values.decode(Int.self, forKey: .line)
        startLine = try values.decodeIfPresent(Int.self, forKey: .startLine)
        side = values.contains(.side) ? try enumerated(.side, { $0.uppercased() }) : .right
        quote = try values.decode(String.self, forKey: .quote)
        severity = try enumerated(.severity, { $0.lowercased() })
        finding = try values.decode(String.self, forKey: .finding)
        problem = try values.decode(String.self, forKey: .problem)
        consequence = try values.decode(String.self, forKey: .consequence)
        recommendation = try values.decode(String.self, forKey: .recommendation)
        suggestion = try values.decodeIfPresent(String.self, forKey: .suggestion).flatMap { $0.isEmpty ? nil : $0 }
        category = try values.decode(String.self, forKey: .category).trimmingCharacters(in: .whitespaces).lowercased()
        confidence = try values.decodeIfPresent(Double.self, forKey: .confidence)
        laterInStack = try values.decodeIfPresent(LaterInStack.self, forKey: .laterInStack)
    }
}

public struct ThreadResolution: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case fixed
        case stillPresent = "still_present"
        case unclear
        /// Dealt with by a pull request stacked above, named by `number`.
        case fixedLater = "fixed_later"
    }

    public var threadId: String
    public var status: Status
    public var evidence: String
    /// For `fixedLater`, the pull request that deals with it.
    public var number: Int?

    public init(threadId: String, status: Status, evidence: String, number: Int? = nil) {
        self.threadId = threadId
        self.status = status
        self.evidence = evidence
        self.number = number
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        threadId = try values.decode(String.self, forKey: .threadId)
        status = try values.decode(Status.self, forKey: .status)
        evidence = try values.decode(String.self, forKey: .evidence)
        let named = values.contains(.number) && (try? values.decodeNil(forKey: .number)) != true
        number = named ? try LaterInStack.number(in: values, forKey: .number) : nil
    }
}

/// The contents of `findings.json` (SPEC §7.2).
public struct FindingsDocument: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var summary: String
    public var findings: [ReviewFinding]
    public var resolutions: [ThreadResolution]

    public static let sizeLimit = 2_000_000

    public init(summary: String, findings: [ReviewFinding] = [], resolutions: [ThreadResolution] = []) {
        schemaVersion = 1
        self.summary = summary
        self.findings = findings
        self.resolutions = resolutions
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == 1 else {
            throw DecodingError.dataCorruptedError(
                forKey: .schemaVersion, in: values, debugDescription: "\(schemaVersion) isn't supported; use 1"
            )
        }
        summary = try values.decode(String.self, forKey: .summary)
        findings = try values.decode([ReviewFinding].self, forKey: .findings)
        resolutions = try values.decodeIfPresent([ThreadResolution].self, forKey: .resolutions) ?? []
    }
}

extension FindingsDocument {
    /// A short stand-in for what the document says, to tell whether the findings someone dismissed a banner for are
    /// the ones now shown.
    public var digest: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(self)) ?? Data()
        return SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

public struct FindingsError: LocalizedError, Equatable {
    public let problems: [String]
    public init(_ problems: [String]) { self.problems = problems }
    public init(_ problem: String) { problems = [problem] }
    public var errorDescription: String? { problems.joined(separator: "\n") }
}

public enum FindingsParser {
    public static func parse(_ data: Data) throws -> FindingsDocument {
        guard data.count <= FindingsDocument.sizeLimit else {
            throw FindingsError("findings.json is larger than \(FindingsDocument.sizeLimit) bytes.")
        }
        let document: FindingsDocument
        do {
            document = try JSONDecoder().decode(FindingsDocument.self, from: data)
        } catch let error as DecodingError {
            throw FindingsError(describe(error))
        } catch {
            throw FindingsError("findings.json isn't valid JSON: \(error.localizedDescription)")
        }
        let problems = problems(in: document)
        guard problems.isEmpty else { throw FindingsError(problems) }
        return document
    }

    private static func problems(in document: FindingsDocument) -> [String] {
        var problems: [String] = []
        var ids: Set<String> = []
        for (index, finding) in document.findings.enumerated() {
            let label = "findings[\(index)]"
            if finding.id.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("\(label): id is empty.") }
            if !ids.insert(finding.id).inserted { problems.append("\(label): id \"\(finding.id)\" is used twice.") }
            let parts = finding.path.split(separator: "/", omittingEmptySubsequences: false)
            if finding.path.isEmpty || finding.path.contains("\0") || parts.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." }) {
                problems.append("\(label): path \"\(finding.path)\" must be relative to the repository root.")
            }
            if finding.line < 1 { problems.append("\(label): line must be 1 or more.") }
            if let start = finding.startLine, start < 1 || start > finding.line {
                problems.append("\(label): startLine must be between 1 and line.")
            }
            if finding.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { problems.append("\(label): quote is empty.") }
            if finding.finding.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { problems.append("\(label): finding is empty.") }
            if finding.category.isEmpty { problems.append("\(label): category is empty.") }
            if let confidence = finding.confidence, !(0...1).contains(confidence) {
                problems.append("\(label): confidence must be between 0 and 1.")
            }
            if let later = finding.laterInStack, later.number < 1 {
                problems.append("\(label): laterInStack.number must be a pull request number.")
            }
        }
        var threads: Set<String> = []
        for (index, resolution) in document.resolutions.enumerated() {
            if !threads.insert(resolution.threadId).inserted {
                problems.append("resolutions[\(index)]: thread \(resolution.threadId) is listed twice.")
            }
            if resolution.status == .fixedLater, (resolution.number ?? 0) < 1 {
                problems.append("resolutions[\(index)]: fixed_later needs the number of the pull request that deals with it.")
            }
        }
        return problems
    }

    static func describe(_ error: DecodingError, file: String = "findings.json") -> String {
        func location(_ path: [any CodingKey]) -> String {
            path.reduce(into: "") { result, key in
                if let index = key.intValue {
                    result += "[\(index)]"
                } else {
                    result += result.isEmpty ? key.stringValue : ".\(key.stringValue)"
                }
            }
        }
        func at(_ path: [any CodingKey]) -> String {
            let text = location(path)
            return text.isEmpty ? file : text
        }
        switch error {
        case .keyNotFound(let key, let context): return "\(at(context.codingPath)): missing \"\(key.stringValue)\"."
        case .typeMismatch(_, let context), .valueNotFound(_, let context): return "\(at(context.codingPath)): \(context.debugDescription)"
        case .dataCorrupted(let context):
            return context.codingPath.isEmpty ? "\(file) isn't valid JSON." : "\(at(context.codingPath)): \(context.debugDescription)."
        @unknown default: return "\(error)"
        }
    }

    /// The headless fallback: the last fenced block tagged `prpatrol-findings`, or `tag`, in a final message.
    public static func fencedBlock(in message: String, tag: String = "prpatrol-findings") -> String? {
        let lines = message.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        var result: String?
        var fence: Substring?
        var collected: [Substring] = []
        var wanted = false
        for line in lines {
            let trimmed = line.drop { $0 == " " }
            let marker = trimmed.prefix { $0 == "`" || $0 == "~" }
            if let open = fence {
                let closes = marker.count >= open.count && marker.first == open.first
                    && trimmed.dropFirst(marker.count).allSatisfy(\.isWhitespace)
                if closes {
                    if wanted { result = collected.joined(separator: "\n") }
                    fence = nil
                } else {
                    collected.append(line)
                }
            } else if marker.count >= 3, Set(marker).count == 1 {
                fence = marker
                wanted = trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces) == tag
                collected = []
            }
        }
        return result
    }
}
