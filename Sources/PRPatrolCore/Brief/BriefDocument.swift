import Foundation

/// Where a brief item points in the code. A location without lines means every change the pull request makes to the file.
public struct BriefLocation: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var startLine: Int?
    public var line: Int?
    public var side: DiffSide

    public init(path: String, startLine: Int? = nil, line: Int? = nil, side: DiffSide = .right) {
        self.path = path
        self.startLine = startLine
        self.line = line
        self.side = side
    }

    enum CodingKeys: String, CodingKey {
        case path, startLine, line, side
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        path = try values.decode(String.self, forKey: .path)
        startLine = try values.decodeIfPresent(Int.self, forKey: .startLine)
        line = try values.decodeIfPresent(Int.self, forKey: .line)
        side = try values.decodeIfPresent(String.self, forKey: .side).map { raw in
            guard let side = DiffSide(rawValue: BriefParser.folded(raw).uppercased()) else {
                throw DecodingError.dataCorruptedError(forKey: .side, in: values, debugDescription: "\"\(raw)\" isn't allowed")
            }
            return side
        } ?? .right
    }

    /// "src/a.swift:10-42", or the path alone.
    public var label: String {
        guard let line else { return path }
        let range = startLine.map { $0 == line ? "\(line)" : "\($0)-\(line)" } ?? "\(line)"
        return "\(path):\(range)\(side == .left ? " (removed)" : "")"
    }
}

/// Something the description or a commit message says the pull request does, checked against the code.
public struct BriefClaim: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable, CaseIterable {
        case implemented, partial
        case notFound = "not_found"
    }

    public var id: String
    public var claim: String
    /// `description`, or `commit <id>`.
    public var source: String
    public var status: Status
    public var evidence: String
    public var locations: [BriefLocation]

    public init(id: String, claim: String, source: String = "description", status: Status, evidence: String = "", locations: [BriefLocation] = []) {
        self.id = id
        self.claim = claim
        self.source = source
        self.status = status
        self.evidence = evidence
        self.locations = locations
    }

    enum CodingKeys: String, CodingKey {
        case id, claim, source, status, evidence, locations
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        claim = try values.decode(String.self, forKey: .claim)
        source = try values.decodeIfPresent(String.self, forKey: .source) ?? "description"
        status = try BriefParser.enumerated(values, .status)
        evidence = try values.decodeIfPresent(String.self, forKey: .evidence) ?? ""
        locations = try values.decodeIfPresent([BriefLocation].self, forKey: .locations) ?? []
    }
}

/// Something the code does that nothing mentions.
public struct BriefUnclaimed: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var change: String
    public var locations: [BriefLocation]

    public init(id: String, change: String, locations: [BriefLocation] = []) {
        self.id = id
        self.change = change
        self.locations = locations
    }

    enum CodingKeys: String, CodingKey {
        case id, change, locations
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        change = try values.decode(String.self, forKey: .change)
        locations = try values.decodeIfPresent([BriefLocation].self, forKey: .locations) ?? []
    }
}

/// One concern of the change map, in its place in the reading order.
public struct BriefGroup: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var order: Int
    public var skimmable: Bool
    public var note: String
    public var locations: [BriefLocation]

    public init(id: String, title: String, order: Int, skimmable: Bool = false, note: String = "", locations: [BriefLocation] = []) {
        self.id = id
        self.title = title
        self.order = order
        self.skimmable = skimmable
        self.note = note
        self.locations = locations
    }

    enum CodingKeys: String, CodingKey {
        case id, title, order, skimmable, note, locations
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        order = try values.decode(Int.self, forKey: .order)
        skimmable = try values.decodeIfPresent(Bool.self, forKey: .skimmable) ?? false
        note = try values.decodeIfPresent(String.self, forKey: .note) ?? ""
        locations = try values.decodeIfPresent([BriefLocation].self, forKey: .locations) ?? []
    }
}

/// A place where the reviewer's own judgement matters most.
public struct BriefVerify: Codable, Equatable, Sendable, Identifiable {
    public enum Why: String, Codable, Sendable, CaseIterable {
        case security, migration, concurrency, other
        case publicAPI = "public_api"

        public var label: String {
            switch self {
            case .security: "security"
            case .migration: "migration"
            case .concurrency: "concurrency"
            case .publicAPI: "public API"
            case .other: "other"
            }
        }
    }

    public var id: String
    public var what: String
    public var why: Why
    public var locations: [BriefLocation]

    public init(id: String, what: String, why: Why = .other, locations: [BriefLocation] = []) {
        self.id = id
        self.what = what
        self.why = why
        self.locations = locations
    }

    enum CodingKeys: String, CodingKey {
        case id, what, why, locations
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        what = try values.decode(String.self, forKey: .what)
        why = values.contains(.why) ? try BriefParser.enumerated(values, .why) : .other
        locations = try values.decodeIfPresent([BriefLocation].self, forKey: .locations) ?? []
    }
}

/// A question only the author can answer.
public struct BriefQuestion: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var question: String
    public var locations: [BriefLocation]

    public init(id: String, question: String, locations: [BriefLocation] = []) {
        self.id = id
        self.question = question
        self.locations = locations
    }

    enum CodingKeys: String, CodingKey {
        case id, question, locations
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        question = try values.decode(String.self, forKey: .question)
        locations = try values.decodeIfPresent([BriefLocation].self, forKey: .locations) ?? []
    }
}

/// A proposal to split the pull request into a stack, part by part from the bottom.
public struct BriefSplit: Codable, Equatable, Sendable {
    public struct Part: Codable, Equatable, Sendable {
        public var title: String
        /// Ids of the map groups the part holds.
        public var groups: [String]
        public var summary: String

        public init(title: String, groups: [String], summary: String = "") {
            self.title = title
            self.groups = groups
            self.summary = summary
        }

        enum CodingKeys: String, CodingKey {
            case title, groups, summary
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            title = try values.decode(String.self, forKey: .title)
            groups = try values.decode([String].self, forKey: .groups)
            summary = try values.decodeIfPresent(String.self, forKey: .summary) ?? ""
        }
    }

    public var reason: String
    public var parts: [Part]
    /// A short instruction for the author's agent.
    public var prompt: String

    public init(reason: String, parts: [Part], prompt: String) {
        self.reason = reason
        self.parts = parts
        self.prompt = prompt
    }
}

/// The contents of `brief.json` (SPEC §7.2).
public struct BriefDocument: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var overview: String
    public var claims: [BriefClaim]
    public var unclaimed: [BriefUnclaimed]
    public var map: [BriefGroup]
    public var verify: [BriefVerify]
    public var questions: [BriefQuestion]
    public var split: BriefSplit?

    public static let sizeLimit = 500_000

    public init(
        overview: String, claims: [BriefClaim] = [], unclaimed: [BriefUnclaimed] = [], map: [BriefGroup] = [],
        verify: [BriefVerify] = [], questions: [BriefQuestion] = [], split: BriefSplit? = nil
    ) {
        schemaVersion = 1
        self.overview = overview
        self.claims = claims
        self.unclaimed = unclaimed
        self.map = map
        self.verify = verify
        self.questions = questions
        self.split = split
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, overview, claims, unclaimed, map, verify, questions, split
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: values, debugDescription: "\(schemaVersion) isn't supported; use 1")
        }
        overview = try values.decode(String.self, forKey: .overview)
        claims = try values.decode([BriefClaim].self, forKey: .claims)
        unclaimed = try values.decodeIfPresent([BriefUnclaimed].self, forKey: .unclaimed) ?? []
        map = try values.decode([BriefGroup].self, forKey: .map)
        verify = try values.decodeIfPresent([BriefVerify].self, forKey: .verify) ?? []
        questions = try values.decodeIfPresent([BriefQuestion].self, forKey: .questions) ?? []
        split = try values.decodeIfPresent(BriefSplit.self, forKey: .split)
    }

    public var readingOrder: [BriefGroup] { map.sorted { $0.order < $1.order } }

    public func group(_ id: String) -> BriefGroup? { map.first { $0.id == id } }

    public var notFound: [BriefClaim] { claims.filter { $0.status == .notFound } }
    public var partial: [BriefClaim] { claims.filter { $0.status == .partial } }
}

public enum BriefParser {
    public static let fenceTag = "prpatrol-brief"

    public static func parse(_ data: Data) throws -> BriefDocument {
        guard data.count <= BriefDocument.sizeLimit else {
            throw FindingsError("brief.json is larger than \(BriefDocument.sizeLimit) bytes.")
        }
        var document: BriefDocument
        do {
            document = try JSONDecoder().decode(BriefDocument.self, from: data)
        } catch let error as DecodingError {
            throw FindingsError(FindingsParser.describe(error, file: "brief.json"))
        } catch {
            throw FindingsError("brief.json isn't valid JSON: \(error.localizedDescription)")
        }
        normalizeIDs(&document)
        let problems = problems(in: document)
        guard problems.isEmpty else { throw FindingsError(problems) }
        return document
    }

    /// Case, spaces and hyphens don't matter in an enumerated value: "Not Found" is `not_found`.
    static func folded(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: "-", with: "_")
    }

    static func enumerated<Key: CodingKey, Value: RawRepresentable>(
        _ values: KeyedDecodingContainer<Key>, _ key: Key
    ) throws -> Value where Value.RawValue == String {
        let raw = try values.decode(String.self, forKey: key)
        guard let value = Value(rawValue: folded(raw)) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: values, debugDescription: "\"\(raw)\" isn't allowed")
        }
        return value
    }

    private static func normalize(_ id: String) -> String {
        id.trimmingCharacters(in: .whitespaces).uppercased()
    }

    /// Ids are compared and shown in one form, so that "g1" in a split names the group "G1".
    private static func normalizeIDs(_ document: inout BriefDocument) {
        for index in document.claims.indices { document.claims[index].id = normalize(document.claims[index].id) }
        for index in document.unclaimed.indices { document.unclaimed[index].id = normalize(document.unclaimed[index].id) }
        for index in document.map.indices { document.map[index].id = normalize(document.map[index].id) }
        for index in document.verify.indices { document.verify[index].id = normalize(document.verify[index].id) }
        for index in document.questions.indices { document.questions[index].id = normalize(document.questions[index].id) }
        if var split = document.split {
            for index in split.parts.indices { split.parts[index].groups = split.parts[index].groups.map(normalize) }
            document.split = split
        }
    }

    private static func problems(in document: BriefDocument) -> [String] {
        var problems: [String] = []
        if blank(document.overview) { problems.append("overview is empty.") }
        var seen: Set<String> = []
        func check(id: String, prefix: Character, label: String) {
            if id.first != prefix || id.count < 2 || !id.dropFirst().allSatisfy(\.isASCII) || Int(id.dropFirst()) == nil {
                problems.append("\(label): id \"\(id)\" must be \(prefix) and a number, such as \(prefix)1.")
            } else if !seen.insert(id).inserted {
                problems.append("\(label): id \"\(id)\" is used twice.")
            }
        }
        func check(_ locations: [BriefLocation], label: String) {
            for (index, location) in locations.enumerated() {
                let at = "\(label).locations[\(index)]"
                let parts = location.path.split(separator: "/", omittingEmptySubsequences: false)
                if location.path.isEmpty || location.path.contains("\0") || parts.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." }) {
                    problems.append("\(at): path \"\(location.path)\" must be relative to the repository root.")
                }
                if let line = location.line {
                    if line < 1 { problems.append("\(at): line must be 1 or more.") }
                    if let start = location.startLine, start < 1 || start > line {
                        problems.append("\(at): startLine must be between 1 and line.")
                    }
                } else if location.startLine != nil {
                    problems.append("\(at): startLine needs a line.")
                }
            }
        }
        func text(_ value: String, _ label: String) {
            if blank(value) { problems.append("\(label) is empty.") }
        }
        for (index, claim) in document.claims.enumerated() {
            let label = "claims[\(index)]"
            check(id: claim.id, prefix: "C", label: label)
            text(claim.claim, "\(label).claim")
            text(claim.source, "\(label).source")
            if claim.status != .implemented { text(claim.evidence, "\(label).evidence") }
            check(claim.locations, label: label)
        }
        for (index, item) in document.unclaimed.enumerated() {
            let label = "unclaimed[\(index)]"
            check(id: item.id, prefix: "U", label: label)
            text(item.change, "\(label).change")
            check(item.locations, label: label)
        }
        for (index, group) in document.map.enumerated() {
            let label = "map[\(index)]"
            check(id: group.id, prefix: "G", label: label)
            text(group.title, "\(label).title")
            check(group.locations, label: label)
        }
        if document.map.map(\.order).sorted() != Array(document.map.indices).map({ $0 + 1 }) {
            problems.append("map: order must number the groups 1, 2, 3 … with no gaps or repeats.")
        }
        for (index, item) in document.verify.enumerated() {
            let label = "verify[\(index)]"
            check(id: item.id, prefix: "V", label: label)
            text(item.what, "\(label).what")
            check(item.locations, label: label)
        }
        for (index, item) in document.questions.enumerated() {
            let label = "questions[\(index)]"
            check(id: item.id, prefix: "Q", label: label)
            text(item.question, "\(label).question")
            check(item.locations, label: label)
        }
        if let split = document.split {
            text(split.reason, "split.reason")
            text(split.prompt, "split.prompt")
            if split.parts.count < 2 { problems.append("split: a split needs two parts or more.") }
            if split.parts.count > SplitSession.maxParts { problems.append("split: a split has at most \(SplitSession.maxParts) parts.") }
            let groups = Set(document.map.map(\.id))
            var placed: [String: Int] = [:]
            for (index, part) in split.parts.enumerated() {
                let label = "split.parts[\(index)]"
                text(part.title, "\(label).title")
                if part.groups.isEmpty { problems.append("\(label): groups is empty.") }
                for group in part.groups {
                    if !groups.contains(group) {
                        problems.append("\(label): \(group) isn't a group in map.")
                    } else if let other = placed[group] {
                        problems.append(other == index
                            ? "\(label): \(group) is listed twice."
                            : "\(label): \(group) is in split.parts[\(other)] too; a group goes in one part.")
                    } else {
                        placed[group] = index
                    }
                }
            }
        }
        return problems
    }

    private static func blank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
