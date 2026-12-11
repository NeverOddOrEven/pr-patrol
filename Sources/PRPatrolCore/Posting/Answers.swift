import Foundation

/// What a held `reply` item keeps beside its row, as the JSON in `heldPosts.payload`.
public struct ReplyPayload: Codable, Equatable, Sendable {
    /// What an answer does, in the order it does it.
    public enum Step: String, Codable, Sendable { case reply, resolve, dismiss }

    /// A post that has begun. Written before anything is sent, and each step is added as it lands.
    public struct Attempt: Codable, Equatable, Sendable {
        public var startedAt: Date
        public var steps: [Step]
        public var done: [Step] = []
        /// Set once the attempt is over: every step landed, one failed, or a restart has read GitHub and said what is
        /// left. Still unset at launch, it means PR Patrol quit partway.
        public var ended = false
    }

    /// `counter` or `concede`: a resolve answer goes with its run's resolutions.
    public var verdict: ThreadAnswer.Verdict
    /// The answer as the agent drafted it.
    public var drafted: String
    public var evidence: String
    public var status: ThreadResolution.Status
    public var path: String
    public var line: Int?
    /// Whose reply it answers.
    public var replyTo: String
    /// The headline of the finding the thread is about, for the dismissal of a concession.
    public var findingText: String
    public var attempt: Attempt?

    public var steps: [Step] { verdict == .concede ? [.reply, .resolve, .dismiss] : [.reply] }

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
        verdict: ThreadAnswer.Verdict, drafted: String, evidence: String, status: ThreadResolution.Status, path: String,
        line: Int?, replyTo: String, findingText: String
    ) {
        self.verdict = verdict
        self.drafted = drafted
        self.evidence = evidence
        self.status = status
        self.path = path
        self.line = line
        self.replyTo = replyTo
        self.findingText = findingText
    }

    /// What has reached GitHub, for a row whose post was cut short: "Replied; not resolved yet".
    func progress() -> String? {
        let done = attempt?.done ?? []
        guard !done.isEmpty, done.count < steps.count else { return nil }
        let names = done.map { step -> String in
            switch step {
            case .reply: "Replied"
            case .resolve: "resolved"
            case .dismiss: "dismissed"
            }
        }
        let left = steps.filter { !done.contains($0) }.map { step -> String in
            switch step {
            case .reply: "not replied yet"
            case .resolve: "not resolved yet"
            case .dismiss: "not dismissed yet"
            }
        }
        return "\(names.joined(separator: ", ")); \(left.joined(separator: ", "))"
    }
}

/// Turns a run's answers into held items, and keeps them true as the thread moves on (SPEC §8.3).
public enum AnswerPlanner {
    /// An answer that argues or concedes, for a thread that was waiting. A resolve answer isn't one.
    public struct Draft: Equatable, Sendable {
        public var threadID: String
        public var payload: ReplyPayload
    }

    /// Pure: the answers of a document that need a click, from the threads the run was given.
    public static func drafts(in document: FindingsDocument, threads: [ThreadContext]) -> [Draft] {
        let waiting = Dictionary(
            threads.filter { $0.awaitingAnswer && $0.origin == .prpatrol && !$0.isResolved }.map { ($0.threadId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var seen: Set<String> = []
        return document.resolutions.compactMap { resolution in
            guard let answer = resolution.answer, answer.verdict != .resolve, let thread = waiting[resolution.threadId],
                  seen.insert(resolution.threadId).inserted
            else { return nil }
            // The thread waits because a person other than the user spoke last, bots aside.
            let replyTo = thread.comments.last { !$0.isBot }?.author ?? "the author"
            return Draft(threadID: thread.threadId, payload: ReplyPayload(
                verdict: answer.verdict, drafted: answer.reply, evidence: resolution.evidence, status: resolution.status,
                path: thread.path, line: thread.line, replyTo: replyTo, findingText: headline(thread.comments.first?.body ?? "")
            ))
        }
    }

    /// The first line of what PR Patrol said, without its markdown, which is the finding's headline.
    static func headline(_ comment: String) -> String {
        let line = comment.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        return line.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Makes the items for one run's answers, once: a second call, from the run's end, the start or a look at its
    /// findings, makes none that exist. Only a run that ended on its own makes any, on someone else's open pull request.
    /// - Returns: How many it made.
    @discardableResult
    public static func sweep(runID: String, state: StateStore, paths: AppPaths, at date: Date) async throws -> Int {
        guard let run = try await state.run(runID), run.repliesAsked != nil,
              [.findingsReady, .posted, .finished].contains(run.status), run.closedAs != .superseded,
              let pr = try await state.pr(run.prKey), !pr.isMine, pr.state == .open
        else { return 0 }
        let artifacts = RunArtifacts(paths.runDirectory(for: pr.ref, runID: runID))
        guard let data = artifacts.findingsData, let parsed = try? FindingsParser.parse(data),
              let threadData = try SafeDirectory(artifacts.directory).read("context/threads.json", limit: 50_000_000),
              let threads = try? JSONDecoder().decode([ThreadContext].self, from: threadData)
        else { return 0 }
        let document = parsed.settingAsideAnswers(forThreadsNotIn: Set(threads.filter(\.awaitingAnswer).map(\.threadId)))
        var made = 0
        for draft in drafts(in: document, threads: threads) {
            let item = HeldPostRecord(
                prKey: pr.key, kind: .reply, runId: run.id, reason: .askFirst, headSha: run.headSha, createdAt: date,
                threadId: draft.threadID, payload: draft.payload.json
            )
            if try await state.insertAnswer(item, runStartedAt: run.startedAt, at: date) != nil { made += 1 }
        }
        return made
    }

    /// `sweep` for every run that was handed replies, as at start: a kill between a run ending and its items being made
    /// loses none.
    @discardableResult
    public static func sweepAll(state: StateStore, paths: AppPaths, at date: Date) async -> Int {
        var made = 0
        for run in (try? await state.runsHandedReplies()) ?? [] {
            made += (try? await sweep(runID: run.id, state: state, paths: paths, at: date)) ?? 0
        }
        return made
    }

    /// Closes the waiting items of a pull request whose thread has moved on: resolved by anyone, gone, or answered by the
    /// user by hand. Read from the pull request as a poll saw it. This covers counters and concessions and a fix session's
    /// answers alike.
    public static func settle(prKey: String, detail: PullRequestDetail, viewer: String, state: StateStore, at date: Date) async {
        for kind in [HeldPostKind.reply, .resolution] {
            for item in (try? await state.waitingHeldPosts(kind: kind)) ?? [] where item.prKey == prKey {
                guard let threadID = item.threadId, let id = item.id else { continue }
                guard let thread = detail.threads.first(where: { $0.id == threadID }), !thread.isResolved else {
                    _ = try? await state.settleHeldPost(id: id, as: .closed, at: date)
                    continue
                }
                guard let last = thread.comments.last(where: { !$0.isBot }), ThreadRounds.isViewer(last.author, viewer) else { continue }
                // What this item itself sent, when a post was cut short after the reply: the rest is still to do.
                let own = kind == .reply
                    ? item.runId.map { Marker(runID: $0, findingID: ReplyAnswers.markerID, fingerprint: threadID) }
                    : ResolutionPayload(json: item.payload).map {
                        Marker(runID: $0.sessionID, findingID: ResolutionAnswers.markerID, fingerprint: threadID)
                    }
                if let own, Marker.all(last.body).contains(own) { continue }
                // A fix session answers a thread that may well end with the user's own comment, such as PR Patrol's
                // finding with no reply: only one written since the item was made was typed by hand.
                if kind == .resolution, last.createdAt <= item.createdAt { continue }
                _ = try? await state.settleHeldPost(id: id, as: .closed, at: date)
            }
        }
    }
}

extension HeldPostRecord {
    /// For a held answer, what the user will be posting in their own words: their rewrite, or else the agent's draft.
    /// Nil for any other kind. What the thread shows under its last comment.
    public var answerText: String? {
        switch kind {
        case .reply: editedBody ?? ReplyPayload(json: payload)?.drafted
        case .resolution: editedBody ?? ResolutionPayload(json: payload)?.drafted
        default: nil
        }
    }

    /// For a counter or a concession: what the run found in the code, which the answer rests on.
    public var answerEvidence: String? {
        kind == .reply ? ReplyPayload(json: payload)?.evidence : nil
    }
}

/// The `reply` kind (SPEC §8.3): a counter or a concession, for someone who replied to one of PR Patrol's threads. It
/// always waits for the user's click, because it argues with a person under the user's name, and it can be edited.
public struct ReplyAnswers: HeldPostKindHandler {
    public let kind = HeldPostKind.reply
    public var isEditable: Bool { true }
    static let markerID = "answer"

    private let paths: AppPaths
    private let state: StateStore
    private let config: ConfigStore
    private let clients: any GitHubClientProviding
    private let now: @Sendable () -> Date

    public init(
        paths: AppPaths, state: StateStore, config: ConfigStore, clients: any GitHubClientProviding,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.paths = paths
        self.state = state
        self.config = config
        self.clients = clients
        self.now = now
    }

    private struct Loaded {
        var item: HeldPostRecord
        var payload: ReplyPayload
        var threadID: String
        var pr: PRRecord
        var run: RunRecord
    }

    private func load(_ item: HeldPostRecord) async throws -> Loaded {
        guard let payload = ReplyPayload(json: item.payload), let threadID = item.threadId else {
            throw HeldPostError("What this answer was is no longer known.")
        }
        guard let pr = try await state.pr(item.prKey) else { throw HeldPostError("That pull request is no longer known.") }
        guard let runID = item.runId, let run = try await state.run(runID) else {
            throw HeldPostError("The review that drafted it is no longer known.")
        }
        return Loaded(item: item, payload: payload, threadID: threadID, pr: pr, run: run)
    }

    public func rowText(_ item: HeldPostRecord) async -> String {
        guard let payload = ReplyPayload(json: item.payload) else { return "Answer" }
        let place = "`\(payload.path)\(payload.line.map { ":\($0)" } ?? "")`"
        let verb = payload.verdict == .concede ? "Concede to" : "Counter"
        return "\(verb) @\(payload.replyTo) on \(place)"
    }

    private func marker(_ loaded: Loaded) -> Marker {
        Marker(runID: loaded.run.id, findingID: Self.markerID, fingerprint: loaded.threadID)
    }

    private func text(_ loaded: Loaded, tally: SafeguardTally? = nil) async -> String {
        let review = await config.current.config.review
        let footer = review.attributionFooter
            ? CommentRenderer.footer(agent: loaded.run.agent, model: loaded.run.modelReported ?? loaded.run.modelRequested) : nil
        return CommentRenderer.answerReply(
            loaded.item.editedBody ?? loaded.payload.drafted, footer: footer, marker: marker(loaded),
            policy: review.safeguards, tally: tally
        )
    }

    /// An answer is about the code its run reviewed.
    private func headCheck(_ loaded: Loaded) -> HeadCheck {
        BriefStanding.changed(since: loaded.run, pr: loaded.pr)
            ? .moved("The code changed since this answer was drafted.") : .current
    }

    /// The thread's last comments, as the poll last saw them.
    private func context(_ loaded: Loaded) -> String? {
        guard let thread = loaded.pr.detail?.threads.first(where: { $0.id == loaded.threadID }) else { return nil }
        return thread.comments.suffix(3).map { comment in
            let body = comment.body.count > 1_000 ? String(comment.body.prefix(1_000)) + "…" : comment.body
            return "@\(comment.author) wrote:\n\(body)"
        }.joined(separator: "\n\n")
    }

    public func preview(_ item: HeldPostRecord) async throws -> HeldPostPreview {
        let loaded = try await load(item)
        let tally = SafeguardTally()
        let text = await text(loaded, tally: tally)
        let edited = loaded.item.editedBody.map { $0 != loaded.payload.drafted } ?? false
        return HeldPostPreview(
            text: text, headCheck: headCheck(loaded), safeguards: tally.report, context: context(loaded),
            drafted: loaded.payload.drafted, isEdited: edited
        )
    }

    public func post(_ item: HeldPostRecord, allowMovedHead: Bool) async throws {
        var loaded = try await load(item)
        guard loaded.pr.state == .open else { throw HeldPostError("That pull request isn't open.") }
        guard !loaded.pr.isMine else { throw HeldPostError("An answer is posted only on someone else's pull request.") }
        guard let id = item.id else { throw HeldPostError("That item isn't kept.") }
        if case .moved(let why) = headCheck(loaded), !allowMovedHead { throw HeldPostError(why, moved: true) }
        let hosts = await config.current.config.github.hosts
        guard let host = hosts.first(where: { $0.host.caseInsensitiveCompare(loaded.pr.host) == .orderedSame }) else {
            throw HeldPostError("\(loaded.pr.repo) is no longer configured.")
        }
        let client = await clients.client(for: host)

        // Written before anything is sent, so that a quit in the middle can be told from one that never began.
        var attempt = ReplyPayload.Attempt(startedAt: now(), steps: loaded.payload.steps)
        loaded.payload.attempt = attempt
        try await state.updateHeldPost(id: id, payload: loaded.payload.json, detail: nil)

        func landed(_ step: ReplyPayload.Step) async {
            if !attempt.done.contains(step) { attempt.done.append(step) }
            loaded.payload.attempt = attempt
            try? await state.updateHeldPost(id: id, payload: loaded.payload.json, detail: nil)
        }

        do {
            let viewer = try await client.viewerLogin()
            // What is on GitHub now says what is left: a reply that carries this answer's marker is not sent again.
            guard let detail = try await client.pullRequestDetails([loaded.pr.number], in: loaded.pr.ref.repo).first,
                  let thread = detail.threads.first(where: { $0.id == loaded.threadID }), let first = thread.comments.first
            else { throw HeldPostError("That thread is no longer on the pull request.") }
            let wanted = marker(loaded)
            let replied = thread.comments.contains { comment in
                ThreadRounds.isViewer(comment.author, viewer) && Marker.all(comment.body).contains(wanted)
            }
            if !replied {
                guard let comment = first.databaseId else { throw HeldPostError("The thread's first comment can't be replied to.") }
                _ = try await client.reply(toComment: comment, body: await text(loaded), on: loaded.pr.ref)
            }
            await landed(.reply)

            guard loaded.payload.verdict == .concede else {
                attempt.ended = true
                await landed(.reply)
                return
            }
            if !thread.isResolved { try await client.resolveThread(id: loaded.threadID) }
            await landed(.resolve)

            // Written now, not when it was drafted: a concession that never posted dismisses nothing (Decided 15).
            let fingerprint = Marker.parse(first.body)?.fingerprint ?? ""
            if !fingerprint.isEmpty {
                let finding = try await state.findings(prKey: loaded.pr.key).first { $0.fingerprint == fingerprint }
                let said = loaded.item.editedBody ?? loaded.payload.drafted
                let reason = "Conceded: " + (said.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? said)
                _ = try await state.dismiss(DismissalRecord(
                    prKey: loaded.pr.key, fingerprint: fingerprint, path: finding?.path ?? loaded.payload.path,
                    quote: finding?.quote ?? "", findingText: loaded.payload.findingText, reason: reason, runId: loaded.run.id,
                    createdAt: now()
                ))
            }
            await landed(.dismiss)
            attempt.ended = true
            loaded.payload.attempt = attempt
            try? await state.updateHeldPost(id: id, payload: loaded.payload.json, detail: nil)
        } catch {
            // What did land stays on the row, so that Post finishes it and says what is done. The attempt is over, and
            // what landed is known, so there is nothing for a restart to read back.
            attempt.ended = true
            loaded.payload.attempt = attempt
            try? await state.updateHeldPost(id: id, payload: loaded.payload.json, detail: loaded.payload.progress())
            if let error = error as? HeldPostError { throw error }
            throw HeldPostError(error.localizedDescription)
        }
    }

    /// A row whose attempt never ended: reads the thread and records which steps landed. Sends nothing.
    public func recoverInterrupted(_ item: HeldPostRecord) async -> String? {
        guard var payload = ReplyPayload(json: item.payload), var attempt = payload.attempt, !attempt.ended,
              let id = item.id, let threadID = item.threadId, let runID = item.runId,
              let pr = try? await state.pr(item.prKey)
        else { return nil }
        let hosts = await config.current.config.github.hosts
        guard let host = hosts.first(where: { $0.host.caseInsensitiveCompare(pr.host) == .orderedSame }) else { return nil }
        let client = await clients.client(for: host)
        guard let viewer = try? await client.viewerLogin(),
              let detail = try? await client.pullRequestDetails([pr.number], in: pr.ref.repo).first
        else { return nil }
        guard let thread = detail.threads.first(where: { $0.id == threadID }), let first = thread.comments.first else {
            // The thread is gone, so nothing is left to post.
            _ = try? await state.settleHeldPost(id: id, as: .closed, at: now())
            return "PR Patrol quit while posting this answer, and its thread is no longer on the pull request."
        }
        let wanted = Marker(runID: runID, findingID: Self.markerID, fingerprint: threadID)
        var done: [ReplyPayload.Step] = []
        if thread.comments.contains(where: { ThreadRounds.isViewer($0.author, viewer) && Marker.all($0.body).contains(wanted) }) {
            done.append(.reply)
            if payload.verdict == .concede, thread.isResolved { done.append(.resolve) }
            if payload.verdict == .concede, let fingerprint = Marker.parse(first.body)?.fingerprint,
               (try? await state.activeDismissals(prKey: pr.key))?.contains(where: { $0.fingerprint == fingerprint }) == true {
                done.append(.dismiss)
            }
        }
        attempt.done = done
        attempt.ended = true
        payload.attempt = attempt
        if done.count == payload.steps.count {
            try? await state.updateHeldPost(id: id, payload: payload.json, detail: nil)
            try? await state.markHeldPostPosted(id: id, at: now())
            return "PR Patrol quit while posting this answer. All of it had reached GitHub, and it is recorded as posted."
        }
        let progress = payload.progress()
        try? await state.updateHeldPost(id: id, payload: payload.json, detail: progress)
        return done.isEmpty
            ? "PR Patrol quit while posting this answer, before anything reached GitHub. Post sends it."
            : "PR Patrol quit while posting this answer. \(progress ?? "Part of it landed"). Post finishes it."
    }
}
