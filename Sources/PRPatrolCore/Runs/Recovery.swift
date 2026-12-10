import Foundation

/// The pull request was pushed to while a review of an earlier head is still going.
public struct HeadDrift: Equatable, Sendable {
    public var reviewing: String
    public var current: String

    /// Nil unless the run is still going and the pull request is open with a head other than the one the run started on.
    public static func of(run: RunRecord, pr: PRRecord) -> HeadDrift? {
        guard run.status.isActive, pr.state == .open, !run.headSha.isEmpty, run.headSha != pr.headSha else { return nil }
        return HeadDrift(reviewing: run.headSha, current: pr.headSha)
    }
}

/// A file the agent writes for PR Patrol to read.
public enum AgentFile: String, Sendable {
    case findings = "findings.json"
    case brief = "brief.json"

    var format: String { self == .findings ? "findings format" : "Change Brief format" }
}

/// What PR Patrol would tell a live agent when a file it wrote can't be used.
public enum FixRequest {
    public static let limit = 1_200

    /// One line of plain text, so that sending it to a terminal can't be taken for several inputs.
    /// The problem is PR Patrol's own validation message, but it can quote what the agent wrote, so it is cleaned anyway.
    public static func message(problem: String, file: AgentFile = .findings) -> String {
        let flat = String(String.UnicodeScalarView(problem.unicodeScalars.map {
            $0.properties.generalCategory == .control || $0.properties.generalCategory == .format ? " " : $0
        }))
        let collapsed = flat.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        let shortened = collapsed.count > limit ? String(collapsed.prefix(limit)) + "…" : collapsed
        return "PR Patrol couldn't use .prpatrol/\(file.rawValue): \(shortened) Please fix the file so it follows the \(file.format) in the instructions, then write it again."
    }
}

/// A run's end-of-file output, for showing why it went wrong.
public enum LogTail {
    public static let defaultBytes = 16_000

    /// The last `bytes` of a file as plain text with secrets removed, or nil if there is none.
    public static func read(_ url: URL, bytes: Int = defaultBytes, redactor: Redactor) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        let start = end > UInt64(bytes) ? end - UInt64(bytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.read(upToCount: bytes), !data.isEmpty else { return nil }
        var text = String(decoding: data, as: UTF8.self)
        if start > 0, let newline = text.firstIndex(of: "\n") { text = String(text[text.index(after: newline)...]) }
        // Terminal escape sequences and other control characters are not text.
        let plain = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control
        }))
        return redactor.redact(plain).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Reviews of several pull requests, each in a terminal of its own, a few at a time. Unless this is changed, they post
/// nothing on their own.
public struct BatchReview: Equatable, Sendable {
    public var prKeys: [String]
    public var harnessID: String?
    public var agent: AgentKind?
    public var postMode: PostMode
    /// Whether each review is told about its PR's stack; nil follows the repository.
    public var stackAware: Bool?

    public init(
        prKeys: [String], harnessID: String? = nil, agent: AgentKind? = nil, postMode: PostMode = .triage, stackAware: Bool? = nil
    ) {
        var seen = Set<String>()
        self.prKeys = prKeys.filter { seen.insert($0).inserted }
        self.harnessID = harnessID
        self.agent = agent
        self.postMode = postMode
        self.stackAware = stackAware
    }

    public var requests: [RunRequest] {
        prKeys.map {
            RunRequest(
                prKey: $0, harnessID: harnessID, overrides: SettingsOverride(agent: agent, postMode: postMode),
                stackAware: stackAware
            )
        }
    }
}

/// A headless run waiting for a free place.
public struct QueuedRun: Equatable, Sendable, Identifiable {
    public var runID: String
    public var prKey: String
    /// 1 is next.
    public var position: Int
    public var trigger = RunTrigger.manual

    public var id: String { runID }
}
