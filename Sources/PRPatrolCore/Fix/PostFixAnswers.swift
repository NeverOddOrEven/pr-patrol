import Foundation

/// What a held `resolution` item keeps beside its row, as the JSON in `heldPosts.payload`: the agent's answer to one
/// thread after a fix session, and what posting it has done so far.
public struct ResolutionPayload: Codable, Equatable, Sendable {
    public enum Step: String, Codable, Sendable { case reply, resolve }

    public struct Attempt: Codable, Equatable, Sendable {
        public var startedAt: Date
        public var steps: [Step]
        public var done: [Step] = []
        public var ended = false
    }

    /// The session (`BranchSessionRecord.id`) whose `answers.json` it came from.
    public var sessionID: String
    public var outcome: PostFixAnswers.Outcome
    /// The pushed commit that fixes it, for `fixed`.
    public var commit: String?
    /// The reply as the agent drafted it.
    public var drafted: String
    public var path: String
    public var line: Int?
    /// Who spoke last on the thread besides the user, if anyone: the row says whom the reply is to.
    public var replyTo: String?
    /// Whether the thread may be resolved with the reply: PR Patrol's own, or one the user started.
    public var canResolve: Bool
    public var attempt: Attempt?

    public var steps: [Step] { outcome == .fixed && canResolve ? [.reply, .resolve] : [.reply] }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    public var json: String { String(decoding: (try? Self.encoder.encode(self)) ?? Data(), as: UTF8.self) }

    public init?(json: String?) {
        guard let data = json?.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(Self.self, from: data) else { return nil }
        self = decoded
    }

    public init(
        sessionID: String, outcome: PostFixAnswers.Outcome, commit: String?, drafted: String, path: String, line: Int?,
        replyTo: String?, canResolve: Bool
    ) {
        self.sessionID = sessionID
        self.outcome = outcome
        self.commit = commit
        self.drafted = drafted
        self.path = path
        self.line = line
        self.replyTo = replyTo
        self.canResolve = canResolve
    }

    /// Whether another payload says the same thing: a rewritten file that says it again makes no new item.
    func saysTheSame(as other: ResolutionPayload) -> Bool {
        outcome == other.outcome && commit == other.commit && drafted == other.drafted
    }

    /// What has reached GitHub, for a row whose post was cut short: "Replied; not resolved yet".
    func progress() -> String? {
        let done = attempt?.done ?? []
        guard !done.isEmpty, done.count < steps.count else { return nil }
        return done.contains(.reply) ? "Replied; not resolved yet" : "Resolved; not replied yet"
    }
}

/// The answers a fix or Fix Stack session leaves in `.prpatrol/answers.json`, and the items made from them (SPEC §8.3).
/// The agent says what to post and PR Patrol posts it only on the user's click.
public enum PostFixAnswers {
    public static let path = ".prpatrol/answers.json"
    /// Larger than any real file of a few dozen answers.
    static let fileLimit = 1_000_000
    static let replyLimit = ThreadAnswer.replyLimit

    public enum Outcome: String, Codable, Sendable {
        case fixed, declined
    }

    public struct Entry: Equatable, Sendable {
        public var threadId: String
        public var outcome: Outcome
        public var commit: String?
        public var reply: String
    }

    public struct Parsed: Equatable, Sendable {
        public var entries: [Entry]
        /// What was set aside, and why.
        public var notes: [String]
    }

    /// The file can't be read at all: nothing is drafted from it.
    public struct Refused: LocalizedError, Equatable, Sendable {
        public var message: String
        public var errorDescription: String? { message }
    }

    /// Validates the file against the threads the session was given. An entry that fails is set aside with a note and
    /// the rest stand; a file that isn't whole JSON of the right shape is refused, since the agent writes it and may have
    /// been cut short doing so.
    /// - Parameter threads: The ids of the threads in the session's `feedback.json`.
    public static func parse(_ data: Data, threads: Set<String>) throws -> Parsed {
        guard data.count <= fileLimit else { throw Refused(message: "answers.json is too large to read.") }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Refused(message: "answers.json isn't valid JSON. The agent may have been cut short writing it.")
        }
        guard (root["schemaVersion"] as? Int) == 1 else { throw Refused(message: "answers.json has no schemaVersion 1.") }
        guard let list = root["threads"] as? [[String: Any]] else { throw Refused(message: "answers.json has no \"threads\" list.") }
        var entries: [Entry] = []
        var notes: [String] = []
        var seen: Set<String> = []
        for raw in list {
            guard let id = raw["threadId"] as? String, !id.isEmpty else {
                notes.append("An entry has no threadId.")
                continue
            }
            guard threads.contains(id) else {
                notes.append("\(id) isn't one of the open threads this session was given.")
                continue
            }
            guard let outcome = (raw["outcome"] as? String).flatMap(Outcome.init(rawValue:)) else {
                notes.append("\(id): outcome must be \"fixed\" or \"declined\".")
                continue
            }
            let reply = (raw["reply"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !reply.isEmpty else {
                notes.append("\(id): it has no reply.")
                continue
            }
            guard reply.count <= replyLimit else {
                notes.append("\(id): the reply is \(reply.count) characters, over the limit of \(replyLimit).")
                continue
            }
            var commit: String?
            if outcome == .fixed {
                let given = (raw["commitSha"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard given.wholeMatch(of: /[0-9a-fA-F]{7,64}/) != nil else {
                    notes.append("\(id): a fixed thread needs the commit that fixes it.")
                    continue
                }
                commit = given.lowercased()
            }
            guard seen.insert(id).inserted else {
                notes.append("\(id) is listed twice; the first is used.")
                continue
            }
            entries.append(Entry(threadId: id, outcome: outcome, commit: commit, reply: reply))
        }
        return Parsed(entries: entries, notes: notes)
    }

    /// What one pass over a session or a pull request found.
    public struct Result: Equatable, Sendable {
        /// Items made.
        public var made = 0
        public var notes: [String] = []
        /// No pull request of it had an answers file.
        public var missing = true

        public mutating func add(_ other: Result) {
            made += other.made
            notes += other.notes
            missing = missing && other.missing
        }
    }

    private static func isFix(_ kind: SessionKind) -> Bool { kind == .fix || kind == .fixStack }

    /// What a session's end says about its answers: how many wait for a click, or why none do.
    public static func notice(_ result: Result) -> String {
        var parts: [String] = []
        if result.made > 0 {
            parts.append("\(result.made) \(result.made == 1 ? "answer" : "answers") ready to post.")
        } else if result.missing {
            parts.append("The session wrote no \(path), so no answers are ready to post.")
        } else if result.notes.isEmpty {
            parts.append("Nothing new to post from \(path).")
        }
        parts += result.notes
        return parts.joined(separator: " ")
    }

    /// Reads a pull request's answers file and makes the items it calls for, once: a second call from a session's end, the
    /// start or a look at the sessions makes none that exist. The file belongs to the newest fix session that began before
    /// it was written, and is left alone while that one runs, since the agent may be writing it. A continued session that
    /// writes it again supersedes the waiting items from its earlier end, and a thread already answered from the session
    /// is not drafted again.
    public static func sweep(prKey: String, state: StateStore, paths: AppPaths, at date: Date) async -> Result {
        var result = Result()
        guard let pr = try? await state.pr(prKey), pr.state == .open,
              let sessions = try? await state.branchSessions(holding: prKey).filter({ isFix($0.kind) }).sorted(by: { $0.startedAt < $1.startedAt })
        else { return result }
        let worktree = paths.fixWorktree(for: pr.ref)
        let file = worktree.appending(path: path)
        guard let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else {
            return result
        }
        result.missing = false
        guard let session = sessions.last(where: { $0.startedAt <= modified }), session.status != .running else {
            result.missing = true
            return result
        }
        let directory = SafeDirectory(worktree)
        guard let data = try? directory.read(path, limit: fileLimit + 1) else {
            result.notes.append("answers.json couldn't be read.")
            return result
        }
        guard let feedbackData = try? directory.read("\(WorktreeManager.scratch)/context/feedback.json", limit: 50_000_000),
              let feedback = try? JSONDecoder().decode(FeedbackContext.self, from: feedbackData)
        else {
            result.notes.append("The threads this session was given can't be read, so answers.json was left unread.")
            return result
        }
        let parsed: Parsed
        do {
            parsed = try parse(data, threads: Set(feedback.threads.map(\.threadId)))
        } catch {
            result.notes.append(error.localizedDescription)
            return result
        }
        result.notes += parsed.notes
        let viewer = (try? await state.repo(pr.repoKey))?.viewerLogin
        let byID = Dictionary(feedback.threads.map { ($0.threadId, $0) }, uniquingKeysWith: { first, _ in first })
        for entry in parsed.entries {
            guard let thread = byID[entry.threadId] else { continue }
            let others = thread.comments.filter { comment in viewer.map { comment.author.caseInsensitiveCompare($0) != .orderedSame } ?? true }
            let mine = thread.raisedBy == "prpatrol" || viewer.map { thread.raisedBy.caseInsensitiveCompare($0) == .orderedSame } == true
            let payload = ResolutionPayload(
                sessionID: session.id, outcome: entry.outcome, commit: entry.commit, drafted: entry.reply, path: thread.path,
                line: thread.line, replyTo: others.last?.author, canResolve: mine
            )
            let item = HeldPostRecord(
                prKey: pr.key, kind: .resolution, runId: nil, reason: .askFirst, headSha: pr.headSha, createdAt: date,
                threadId: entry.threadId, payload: payload.json
            )
            if (try? await state.insertResolution(item, sessionStartedAt: session.startedAt, at: date)) != nil { result.made += 1 }
        }
        return result
    }

    /// `sweep` for every pull request a session of the kind has held, as at start: a kill between a session ending and
    /// its items being made loses none.
    @discardableResult
    public static func sweepAll(state: StateStore, paths: AppPaths, at date: Date) async -> Int {
        var made = 0
        var keys: [String] = []
        for session in ((try? await state.branchSessions(kinds: [.fix, .fixStack])) ?? []) {
            for key in session.prKeys where !keys.contains(key) { keys.append(key) }
        }
        for key in keys { made += await sweep(prKey: key, state: state, paths: paths, at: date).made }
        return made
    }

    /// `sweep` for each pull request a session held, for its end notice.
    public static func sweep(session: BranchSessionRecord, state: StateStore, paths: AppPaths, at date: Date) async -> Result {
        guard isFix(session.kind) else { return Result() }
        var result = Result()
        for key in session.prKeys { result.add(await sweep(prKey: key, state: state, paths: paths, at: date)) }
        return result
    }
}
