import Foundation

/// The `resolution` kind (SPEC §8.3): a fix session's answer to a thread, posted on the user's click. Fixed, it says
/// "Fixed in <commit>: …" and, where the thread is PR Patrol's or the user's, resolves it; declined, it replies as the
/// agent wrote and leaves the thread open. It is edited like a counter, and never posted before the commit it names is on
/// the pull request's branch on GitHub.
public struct ResolutionAnswers: HeldPostKindHandler {
    public let kind = HeldPostKind.resolution
    public var isEditable: Bool { true }
    static let markerID = "resolution"

    private let paths: AppPaths
    private let state: StateStore
    private let config: ConfigStore
    private let clients: any GitHubClientProviding
    private let mirrors: MirrorManager
    private let now: @Sendable () -> Date

    public init(
        paths: AppPaths, state: StateStore, config: ConfigStore, clients: any GitHubClientProviding, mirrors: MirrorManager,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.paths = paths
        self.state = state
        self.config = config
        self.clients = clients
        self.mirrors = mirrors
        self.now = now
    }

    private struct Loaded {
        var item: HeldPostRecord
        var payload: ResolutionPayload
        var threadID: String
        var pr: PRRecord
        var session: BranchSessionRecord?
    }

    private func load(_ item: HeldPostRecord) async throws -> Loaded {
        guard let payload = ResolutionPayload(json: item.payload), let threadID = item.threadId else {
            throw HeldPostError("What this answer was is no longer known.")
        }
        guard let pr = try await state.pr(item.prKey) else { throw HeldPostError("That pull request is no longer known.") }
        return Loaded(item: item, payload: payload, threadID: threadID, pr: pr, session: try await state.branchSession(payload.sessionID))
    }

    public func rowText(_ item: HeldPostRecord) async -> String {
        guard let payload = ResolutionPayload(json: item.payload) else { return "Answer" }
        let place = "`\(payload.path)\(payload.line.map { ":\($0)" } ?? "")`"
        let to = payload.replyTo.map { " to @\($0)" } ?? ""
        switch (payload.outcome, payload.canResolve) {
        case (.fixed, true): return "Fixed and resolve: reply\(to) on \(place)"
        case (.fixed, false): return "Fixed: reply\(to) on \(place)"
        case (.declined, _): return "Declined: reply\(to) on \(place)"
        }
    }

    private func marker(_ loaded: Loaded) -> Marker {
        Marker(runID: loaded.payload.sessionID, findingID: Self.markerID, fingerprint: loaded.threadID)
    }

    private func text(_ loaded: Loaded, tally: SafeguardTally? = nil) async -> String {
        let settings = await config.current.config.review
        let footer = settings.attributionFooter
            ? loaded.session.map { CommentRenderer.footer(agent: $0.agent, model: $0.model) } : nil
        let said = loaded.item.editedBody ?? loaded.payload.drafted
        if loaded.payload.outcome == .fixed, let commit = loaded.payload.commit {
            return CommentRenderer.fixedReply(
                sha: commit, evidence: said, footer: footer, marker: marker(loaded), policy: settings.safeguards, tally: tally
            )
        }
        return CommentRenderer.answerReply(said, footer: footer, marker: marker(loaded), policy: settings.safeguards, tally: tally)
    }

    /// A fixed answer names a commit, which must be on the pull request's branch on GitHub before it says "Fixed in". A
    /// declined one cites none.
    private func pushCheck(_ loaded: Loaded) async -> HeadCheck {
        guard loaded.payload.outcome == .fixed, let commit = loaded.payload.commit else { return .current }
        let hosts = await config.current.config.github.hosts
        guard let host = hosts.first(where: { $0.host.caseInsensitiveCompare(loaded.pr.host) == .orderedSame }) else {
            return .moved("\(loaded.pr.repo) is no longer configured.")
        }
        let short = shortSHA(commit)
        do {
            let fetched = try await mirrors.update(loaded.pr.ref, host: host, baseRef: loaded.pr.baseRef)
            if await mirrors.contains(commit, in: fetched.headSha, repo: loaded.pr.ref.repo) { return .current }
            return .moved("Not pushed yet: \(short) isn't on the pull request's branch on GitHub.")
        } catch {
            return .moved("PR Patrol couldn't check whether \(short) is pushed: \(error.localizedDescription)")
        }
    }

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
        let check = await pushCheck(loaded)
        return HeldPostPreview(
            text: text, headCheck: check, safeguards: tally.report, context: context(loaded),
            drafted: loaded.payload.drafted, isEdited: edited, canPostAnyway: check == .current
        )
    }

    public func post(_ item: HeldPostRecord, allowMovedHead: Bool) async throws {
        var loaded = try await load(item)
        guard loaded.pr.state == .open else { throw HeldPostError("That pull request isn't open.") }
        guard let id = item.id else { throw HeldPostError("That item isn't kept.") }
        // Never past the check, whatever the user says about a moved head: "Fixed in" must be true.
        if case .moved(let why) = await pushCheck(loaded) { throw HeldPostError(why, moved: true) }
        let hosts = await config.current.config.github.hosts
        guard let host = hosts.first(where: { $0.host.caseInsensitiveCompare(loaded.pr.host) == .orderedSame }) else {
            throw HeldPostError("\(loaded.pr.repo) is no longer configured.")
        }
        let client = await clients.client(for: host)

        // Written before anything is sent, so that a quit in the middle can be told from one that never began.
        var attempt = ResolutionPayload.Attempt(startedAt: now(), steps: loaded.payload.steps)
        loaded.payload.attempt = attempt
        try await state.updateHeldPost(id: id, payload: loaded.payload.json, detail: nil)

        func landed(_ step: ResolutionPayload.Step) async {
            if !attempt.done.contains(step) { attempt.done.append(step) }
            loaded.payload.attempt = attempt
            try? await state.updateHeldPost(id: id, payload: loaded.payload.json, detail: nil)
        }

        do {
            let viewer = try await client.viewerLogin()
            guard let detail = try await client.pullRequestDetails([loaded.pr.number], in: loaded.pr.ref.repo).first,
                  let thread = detail.threads.first(where: { $0.id == loaded.threadID }), let first = thread.comments.first
            else { throw HeldPostError("That thread is no longer on the pull request.") }
            // A reply that carries this answer's marker is already there: it is not sent again.
            let wanted = marker(loaded)
            let replied = thread.comments.contains { comment in
                ThreadRounds.isViewer(comment.author, viewer) && Marker.all(comment.body).contains(wanted)
            }
            if !replied {
                guard let comment = first.databaseId else { throw HeldPostError("The thread's first comment can't be replied to.") }
                _ = try await client.reply(toComment: comment, body: await text(loaded), on: loaded.pr.ref)
            }
            await landed(.reply)
            if loaded.payload.steps.contains(.resolve) {
                if !thread.isResolved { try await client.resolveThread(id: loaded.threadID) }
                await landed(.resolve)
            }
            attempt.ended = true
            loaded.payload.attempt = attempt
            try? await state.updateHeldPost(id: id, payload: loaded.payload.json, detail: nil)
        } catch {
            // The attempt is over, and what landed is known, so there is nothing for a restart to read back.
            attempt.ended = true
            loaded.payload.attempt = attempt
            try? await state.updateHeldPost(id: id, payload: loaded.payload.json, detail: loaded.payload.progress())
            if let error = error as? HeldPostError { throw error }
            throw HeldPostError(error.localizedDescription)
        }
    }

    /// A row whose attempt never ended: reads the thread and records which steps landed. Sends nothing.
    public func recoverInterrupted(_ item: HeldPostRecord) async -> String? {
        guard var payload = ResolutionPayload(json: item.payload), var attempt = payload.attempt, !attempt.ended,
              let id = item.id, let threadID = item.threadId, let pr = try? await state.pr(item.prKey)
        else { return nil }
        let hosts = await config.current.config.github.hosts
        guard let host = hosts.first(where: { $0.host.caseInsensitiveCompare(pr.host) == .orderedSame }) else { return nil }
        let client = await clients.client(for: host)
        guard let viewer = try? await client.viewerLogin(),
              let detail = try? await client.pullRequestDetails([pr.number], in: pr.ref.repo).first
        else { return nil }
        guard let thread = detail.threads.first(where: { $0.id == threadID }) else {
            _ = try? await state.settleHeldPost(id: id, as: .closed, at: now())
            return "PR Patrol quit while posting this answer, and its thread is no longer on the pull request."
        }
        let wanted = Marker(runID: payload.sessionID, findingID: Self.markerID, fingerprint: threadID)
        var done: [ResolutionPayload.Step] = []
        if thread.comments.contains(where: { ThreadRounds.isViewer($0.author, viewer) && Marker.all($0.body).contains(wanted) }) {
            done.append(.reply)
        }
        if payload.steps.contains(.resolve), thread.isResolved { done.append(.resolve) }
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
