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
    /// One sentence on how to confirm the fix: a test to run, or a behaviour to observe. It goes into the "For your
    /// agent" brief. Nil when the agent gave none.
    public var check: String?

    public init(
        id: String, path: String, line: Int, startLine: Int? = nil, side: DiffSide = .right, quote: String,
        severity: Severity = .medium, finding: String, problem: String = "", consequence: String = "",
        recommendation: String = "", suggestion: String? = nil, category: String = "correctness", confidence: Double? = nil,
        laterInStack: LaterInStack? = nil, check: String? = nil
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
        self.check = check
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
        let stated = try values.decodeIfPresent(String.self, forKey: .check)?.trimmingCharacters(in: .whitespacesAndNewlines)
        check = stated?.isEmpty == false ? stated : nil
    }
}

/// What a run says to the person who replied to one of PR Patrol's threads (SPEC §8.3).
public struct ThreadAnswer: Codable, Equatable, Sendable {
    public enum Verdict: String, Codable, Sendable, CaseIterable {
        /// The code shows the fix.
        case resolve
        /// The reply doesn't hold.
        case counter
        /// The author is right and the finding was wrong.
        case concede
    }

    public var verdict: Verdict
    public var reply: String

    /// What a reply may be, in characters. A longer one is dropped, not cut: it is sent under the user's name.
    public static let replyLimit = 4_000

    public init(verdict: Verdict, reply: String) {
        self.verdict = verdict
        self.reply = reply
    }

    /// Whether a resolution with this status may carry this verdict: `resolve` needs `fixed`, `counter` needs the
    /// finding to still be there or unclear, and `concede` takes any.
    public func fits(_ status: ThreadResolution.Status) -> Bool {
        switch verdict {
        case .resolve: status == .fixed
        case .counter: status == .stillPresent || status == .unclear
        case .concede: true
        }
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
    /// What to say to the person who replied, when a reply was waiting.
    public var answer: ThreadAnswer?
    /// Why an answer the agent gave was set aside, when it was. Not part of the file: the parser works it out.
    public var droppedAnswer: String?

    public init(threadId: String, status: Status, evidence: String, number: Int? = nil, answer: ThreadAnswer? = nil) {
        self.threadId = threadId
        self.status = status
        self.evidence = evidence
        self.number = number
        self.answer = answer
    }

    enum CodingKeys: String, CodingKey {
        case threadId, status, evidence, number, answer
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        threadId = try values.decode(String.self, forKey: .threadId)
        status = try values.decode(Status.self, forKey: .status)
        evidence = try values.decode(String.self, forKey: .evidence)
        let named = values.contains(.number) && (try? values.decodeNil(forKey: .number)) != true
        number = named ? try LaterInStack.number(in: values, forKey: .number) : nil
        // An answer that can't be read costs the answer, not the file: the resolution is still good.
        if values.contains(.answer), (try? values.decodeNil(forKey: .answer)) != true {
            do {
                answer = try values.decode(ThreadAnswer.self, forKey: .answer)
            } catch {
                droppedAnswer = "The answer isn't a verdict of resolve, counter or concede with a reply, so it was set aside."
            }
        }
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
    /// Sets aside the answers for threads that weren't waiting for one (`awaitingAnswer` in the run's `threads.json`),
    /// keeping the resolutions. Applied where the run's threads are known, which the parser doesn't have.
    public func settingAsideAnswers(forThreadsNotIn waiting: Set<String>) -> FindingsDocument {
        var document = self
        for index in document.resolutions.indices where document.resolutions[index].answer != nil {
            guard !waiting.contains(document.resolutions[index].threadId) else { continue }
            document.resolutions[index].answer = nil
            document.resolutions[index].droppedAnswer = "The thread wasn't waiting for an answer, so the answer was set aside."
        }
        return document
    }

    /// What the parser set aside without refusing the file: each answer that didn't fit its resolution.
    public var notes: [String] {
        resolutions.compactMap { resolution in
            resolution.droppedAnswer.map { "Thread \(resolution.threadId): \($0)" }
        }
    }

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
        return settingAsideAnswers(in: document)
    }

    /// Sets aside any answer that doesn't fit its resolution, keeping the resolution (SPEC §7.2): the verdict needs the
    /// status that goes with it, and the reply must be there and no longer than `ThreadAnswer.replyLimit`. Whether the
    /// thread was waiting for an answer is for the planner to say, which knows the run's threads.
    static func settingAsideAnswers(in document: FindingsDocument) -> FindingsDocument {
        var document = document
        for index in document.resolutions.indices {
            guard let answer = document.resolutions[index].answer else { continue }
            let status = document.resolutions[index].status
            let reply = answer.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            var reason: String?
            if reply.isEmpty {
                reason = "The answer has no reply, so it was set aside."
            } else if reply.count > ThreadAnswer.replyLimit {
                reason = "The reply is longer than \(ThreadAnswer.replyLimit) characters, so it was set aside."
            } else if !answer.fits(status) {
                reason = "A \(answer.verdict.rawValue) answer doesn't go with the status \(status.rawValue), so it was set aside."
            }
            if let reason {
                document.resolutions[index].answer = nil
                document.resolutions[index].droppedAnswer = reason
            } else {
                document.resolutions[index].answer = ThreadAnswer(verdict: answer.verdict, reply: reply)
            }
        }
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
