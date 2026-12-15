import Foundation

/// The `splitProposal` kind (SPEC §8.5): a conversation comment suggesting that someone else's pull request be split
/// into a stack. It always waits for the user's click.
public struct SplitProposals: HeldPostKindHandler {
    public let kind = HeldPostKind.splitProposal
    static let markerID = "split"

    private let paths: AppPaths
    private let state: StateStore
    private let config: ConfigStore
    private let clients: any GitHubClientProviding

    public init(paths: AppPaths, state: StateStore, config: ConfigStore, clients: any GitHubClientProviding) {
        self.paths = paths
        self.state = state
        self.config = config
        self.clients = clients
    }

    private struct Loaded {
        var pr: PRRecord
        var run: RunRecord
        var split: BriefSplit
    }

    private func load(_ item: HeldPostRecord) async throws -> Loaded {
        guard let pr = try await state.pr(item.prKey) else { throw HeldPostError("That pull request is no longer known.") }
        guard let runID = item.runId, let run = try await state.run(runID) else {
            throw HeldPostError("The review that proposed it is no longer known.")
        }
        guard let split = Self.split(of: run, pr: pr, paths: paths) else {
            throw HeldPostError("That review's brief no longer proposes a split.")
        }
        return Loaded(pr: pr, run: run, split: split)
    }

    static func split(of run: RunRecord, pr: PRRecord, paths: AppPaths) -> BriefSplit? {
        let artifacts = RunArtifacts(paths.runDirectory(for: pr.ref, runID: run.id))
        return artifacts.briefData.flatMap { try? BriefParser.parse($0) }?.split
    }

    public func rowText(_ item: HeldPostRecord) async -> String {
        guard let loaded = try? await load(item) else { return "Split proposed" }
        return "Split into \(loaded.split.parts.count) proposed"
    }

    private func text(_ loaded: Loaded, tally: SafeguardTally? = nil) async -> String {
        let review = await config.current.config.review
        let footer = review.attributionFooter
            ? CommentRenderer.footer(agent: loaded.run.agent, model: loaded.run.modelReported ?? loaded.run.modelRequested) : nil
        let marker = Marker(
            runID: loaded.run.id, findingID: Self.markerID, fingerprint: BriefPosting.fingerprint(loaded.split.prompt, source: Self.markerID)
        )
        return CommentRenderer.splitProposal(loaded.split, footer: footer, marker: marker, policy: review.safeguards, tally: tally)
    }

    /// The proposal fits only the content its brief was written for.
    private func headCheck(_ loaded: Loaded) -> HeadCheck {
        BriefStanding.changed(since: loaded.run, pr: loaded.pr)
            ? .moved("It is from an earlier version of the pull request.") : .current
    }

    public func preview(_ item: HeldPostRecord) async throws -> HeldPostPreview {
        let loaded = try await load(item)
        let tally = SafeguardTally()
        let text = await text(loaded, tally: tally)
        return HeldPostPreview(text: text, headCheck: headCheck(loaded), safeguards: tally.report)
    }

    public func post(_ item: HeldPostRecord, allowMovedHead: Bool) async throws {
        let loaded = try await load(item)
        guard loaded.pr.state == .open else { throw HeldPostError("That pull request isn't open.") }
        guard !loaded.pr.isMine else { throw HeldPostError("A split is proposed only on someone else's pull request.") }
        if case .moved(let why) = headCheck(loaded), !allowMovedHead { throw HeldPostError(why, moved: true) }
        let hosts = await config.current.config.github.hosts
        guard let host = hosts.first(where: { $0.host.caseInsensitiveCompare(loaded.pr.host) == .orderedSame }) else {
            throw HeldPostError("\(loaded.pr.repo) is no longer configured.")
        }
        let client = await clients.client(for: host)
        // A kill between this comment landing and its row being settled would send it again on the next click: GitHub's
        // copy says whether it is already there. It carries the proposal's marker.
        let viewer = try await client.viewerLogin()
        let wanted = Marker(
            runID: loaded.run.id, findingID: Self.markerID, fingerprint: BriefPosting.fingerprint(loaded.split.prompt, source: Self.markerID)
        )
        let comments = try await client.pullRequestDetails([loaded.pr.number], in: loaded.pr.ref.repo).first?.comments ?? []
        if comments.contains(where: { ThreadRounds.isViewer($0.author, viewer) && Marker.all($0.body).contains(wanted) }) { return }
        _ = try await client.createIssueComment(await text(loaded), on: loaded.pr.ref)
    }

    /// As a run ends: a valid brief that proposes a split replaces any proposal still waiting on the pull request,
    /// unless the last one posted there proposed the same; a valid brief that proposes none closes the waiting one.
    static func runEnded(_ run: RunRecord, pr: PRRecord, brief: BriefDocument?, state: StateStore, paths: AppPaths, at date: Date) async throws {
        // A merged or closed pull request takes no proposal, and its waiting items were settled when it closed.
        guard !pr.isMine, pr.state == .open, let brief else { return }
        guard let split = brief.split else {
            try await state.settleHeldPosts(prKey: pr.key, kind: .splitProposal, as: .closed, at: date)
            return
        }
        try await state.settleHeldPosts(prKey: pr.key, kind: .splitProposal, as: .superseded, at: date)
        let lastPosted = try await state.heldPosts(prKey: pr.key, kind: .splitProposal)
            .filter { $0.status == .posted }
            .max { ($0.settledAt ?? .distantPast) < ($1.settledAt ?? .distantPast) }
        if let lastPosted, let runID = lastPosted.runId, let earlier = try await state.run(runID),
           let posted = Self.split(of: earlier, pr: pr, paths: paths),
           BriefPosting.normalized(posted.prompt) == BriefPosting.normalized(split.prompt) {
            return
        }
        _ = try await state.insert(HeldPostRecord(
            prKey: pr.key, kind: .splitProposal, runId: run.id, reason: .askFirst, headSha: run.headSha, createdAt: date
        ))
    }
}
