import Foundation

public enum PostingError: LocalizedError, Equatable {
    case headMoved(current: String)
    case pendingReview
    case changed
    case busy
    case unavailable(String)
    /// A post on its own that was stopped for what it may load from outside `review.imageDomains`.
    case wouldLoad([String])

    public var errorDescription: String? {
        switch self {
        case .headMoved(let current):
            "The pull request has moved to \(shortSHA(current)) since this review. Post anyway, anchored to the reviewed commit, or start a new session."
        case .pendingReview:
            "You already have a pending review on this pull request. Submit or delete it on GitHub, then try again."
        case .changed: "Something changed on GitHub since the preview. Look at the new preview before posting."
        case .busy: "Posting for this pull request is already under way."
        case .unavailable(let reason): reason
        case .wouldLoad(let what):
            "It may load from outside review.imageDomains (\(SafeguardReport.list(what))), so nothing was posted. Posting it yourself sends it as it is."
        }
    }
}

public struct PostingPreview: Sendable {
    public var runID: String
    public var prKey: String
    public var postMode: PostMode
    public var reviewedHead: String
    public var currentHead: String
    public var hasPendingReview: Bool
    /// Whether GitHub still has the pull request open.
    public var isOpen = true
    public var input: PostingInput
    public var plan: PostingPlan

    public var headMoved: Bool { reviewedHead != currentHead }

    /// The same review with different triage choices, without asking GitHub again.
    public func triaged(_ triage: Triage) -> PostingPreview {
        var copy = self
        copy.input.triage = triage
        copy.plan = PostingPlanner.plan(copy.input)
        return copy
    }

    /// Exactly what would be sent, as JSON.
    public var payload: String { Self.payload(plan) }

    static func payload(_ plan: PostingPlan) -> String {
        struct Reply: Encodable {
            var thread: String
            var inReplyTo: Int
            var body: String?
            var thenResolve = true
        }
        struct Payload: Encodable {
            var review: ReviewRequest?
            var fixedThreadReplies: [Reply]
        }
        let payload = Payload(
            review: plan.review,
            fixedThreadReplies: plan.replies.map {
                Reply(thread: $0.threadID, inReplyTo: $0.commentID, body: $0.body, thenResolve: $0.resolve)
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(payload)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

public struct PostingOptions: Sendable {
    /// The Findings tab's choices. Nil means the ones saved for the run, so that no caller sends what the user left
    /// out or rewrote by leaving this out.
    public var triage: Triage?
    public var allowMovedHead: Bool
    public var sendReview: Bool
    public var sendReplies: Bool
    /// The plan that was previewed; posting stops if it no longer holds.
    public var expected: PostingPlan?
    /// For an automatic post: findings below this confidence are left out. A click leaves it nil.
    public var confidenceFloor: Double?
    /// For an automatic post: nothing is sent if any of it may load from outside `review.imageDomains`. A click leaves
    /// it false.
    public var stopIfAnythingLoads: Bool
    /// For a post that isn't a click in the Findings tab: nothing is sent to a merged or closed pull request.
    public var stopIfNotOpen = false

    public init(
        triage: Triage? = nil, allowMovedHead: Bool = false, sendReview: Bool = true,
        sendReplies: Bool = true, expected: PostingPlan? = nil, confidenceFloor: Double? = nil,
        stopIfAnythingLoads: Bool = false, stopIfNotOpen: Bool = false
    ) {
        self.stopIfNotOpen = stopIfNotOpen
        self.stopIfAnythingLoads = stopIfAnythingLoads
        self.confidenceFloor = confidenceFloor
        self.triage = triage
        self.allowMovedHead = allowMovedHead
        self.sendReview = sendReview
        self.sendReplies = sendReplies
        self.expected = expected
    }
}

public struct PostingResult: Equatable, Sendable {
    public var reviewID: Int?
    public var reviewURL: String?
    public var isPending = false
    public var inline = 0
    public var inBody = 0
    /// Brief entries posted with the review.
    public var fromBrief = 0
    public var replied = 0
    /// Of the replies sent, those that answered an author's reply (a resolve answer), not a fixed finding.
    public var answered = 0
    public var resolved = 0
    public var heldReplies = 0
    /// Replies, and resolves that may yet work, that failed and are still owed. Posting again sends only these.
    public var unsentReplies = 0
    /// Whether every one of those failures is of a kind that passes by itself.
    public var unsentCanPass = true
    /// What the first of them said.
    public var unsentWhy: String?
    /// Findings left out for their confidence, which wait in Ready to Post.
    public var belowFloor = 0
    /// What making the agent's text safe changed in what was sent.
    public var safeguards = SafeguardReport()
    public var warnings: [String] = []

    public var summary: String {
        var parts: [String] = []
        if reviewID != nil {
            let kind = isPending ? "Created a pending review" : "Posted a review"
            parts.append(
                inline + inBody + fromBrief == 0 ? "\(kind) with only the summary"
                    : "\(kind): \(inline) inline, \(inBody) in the body" + (fromBrief > 0 ? ", \(fromBrief) from the brief" : "")
            )
        } else {
            parts.append("No new findings to post")
        }
        if replied > 0 || resolved > 0 {
            parts.append("\(Self.count(replied, "reply", "replies")), \(Self.count(resolved, "thread", "threads")) resolved")
        }
        if unsentReplies > 0 { parts.append("\(Self.count(unsentReplies, "thread update", "thread updates")) not sent") }
        if heldReplies > 0 { parts.append("\(Self.count(heldReplies, "fixed-thread reply", "fixed-thread replies")) waiting for you") }
        if belowFloor > 0 { parts.append("\(Self.count(belowFloor, "finding", "findings")) below the confidence floor waiting for you") }
        if let changed = safeguards.summary { parts.append(changed) }
        return parts.joined(separator: " · ")
    }

    private static func count(_ number: Int, _ one: String, _ many: String) -> String {
        "\(number) \(number == 1 ? one : many)"
    }

    mutating func owe(_ error: any Error) {
        unsentReplies += 1
        unsentCanPass = unsentCanPass && PostingService.isPassing(error)
        unsentWhy = unsentWhy ?? error.localizedDescription
    }
}

/// One entry of a run's `posted.json`: what GitHub answered to one post.
public struct PostedEntry: Codable, Equatable, Sendable {
    public struct Reply: Codable, Equatable, Sendable {
        public var thread: String
        public var commentID: Int
    }

    public var postedAt: Date
    public var reviewID: Int?
    public var reviewURL: String?
    public var pending: Bool
    public var replies: [Reply]
    public var resolved: [String]
    public var warnings: [String]
}

/// What became of findings that arrived without anyone pressing Post.
public enum AutomaticPosting: Equatable, Sendable {
    case posted(PostingResult)
    /// Left for the user, with the reason.
    case held(String)
}

public actor PostingService {
    private let paths: AppPaths
    private let state: StateStore
    private let config: ConfigStore
    private let clients: any GitHubClientProviding
    private let mirrors: MirrorManager
    private let now: @Sendable () -> Date
    private var busy: Set<String> = []
    /// The pull requests in `busy` that a preview holds, to record what landed. That is over in a moment, so a click
    /// or the start's recovery waits for it where a post under way would turn it away.
    private var previewing: Set<String> = []

    public var isIdle: Bool { busy.isEmpty }

    /// Holds the pull request for the caller, unless a post already does.
    private func take(_ prKey: String) async throws -> Bool {
        while previewing.contains(prKey) { try await Task.sleep(for: .milliseconds(20)) }
        return busy.insert(prKey).inserted
    }

    public init(
        paths: AppPaths, state: StateStore, config: ConfigStore, clients: any GitHubClientProviding,
        mirrors: MirrorManager, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.paths = paths
        self.state = state
        self.config = config
        self.clients = clients
        self.mirrors = mirrors
        self.now = now
    }

    private struct Gathered {
        var run: RunRecord
        var pr: PRRecord
        var client: any GitHubClient
        var viewer: String
        var artifacts: RunArtifacts
        var input: PostingInput
        var currentHead: String
        var hasPendingReview: Bool
        var isOpen: Bool
        /// What of this run's is already on GitHub, found by the markers it carries: whether or not it was recorded.
        var landed: [Landed] = []
        /// The review whose body says it is this run's summary, once it has been submitted.
        var landedReviewID: Int?
    }

    /// A finding of the run found on GitHub.
    struct Landed {
        var fingerprint: String
        var findingID: String
        /// For an inline comment: it and its thread and line. Nil for one carried in a review's body.
        var commentID: Int?
        var threadID: String?
        var line: Int?
        var isResolved = false
    }

    private func gather(_ runID: String, triage chosen: Triage?) async throws -> Gathered {
        // Choices that can't be read throw, which holds the post: sending everything isn't what was chosen.
        var triage = chosen
        if triage == nil { triage = try await state.triage(runID: runID) }
        return try await gather(runID, choices: triage ?? Triage())
    }

    private func gather(_ runID: String, choices triage: Triage) async throws -> Gathered {
        let config = await config.current.config
        guard let run = try await state.run(runID), let pr = try await state.pr(run.prKey) else {
            throw PostingError.unavailable("That run is no longer known.")
        }
        guard let repository = config.repositories.first(where: { RepoRef($0).key == pr.repoKey }),
              let host = config.github.hosts.first(where: { $0.host.caseInsensitiveCompare(pr.host) == .orderedSame })
        else { throw PostingError.unavailable("\(pr.repo) is no longer configured.") }
        let artifacts = RunArtifacts(paths.runDirectory(for: pr.ref, runID: runID))
        guard let meta = artifacts.meta, let findings = artifacts.findingsData else {
            throw PostingError.unavailable("This run has no saved findings.")
        }
        let parsed = try FindingsParser.parse(findings)
        let saved = SafeDirectory(artifacts.directory)
        guard let patch = try saved.read("context/diff.patch", limit: RunArtifacts.contextLimit) else {
            throw PostingError.unavailable("This run's saved diff is missing, so nothing can be placed.")
        }
        let diff = UnifiedDiff.parse(patch)
        let threadData = try saved.read("context/threads.json", limit: 50_000_000) ?? Data("[]".utf8)
        let context = try JSONDecoder().decode([ThreadContext].self, from: threadData)
        // Only a thread the run was told was waiting takes an answer.
        let document = parsed.settingAsideAnswers(forThreadsNotIn: Set(context.filter(\.awaitingAnswer).map(\.threadId)))
        let stack = try saved.read("context/stack.json", limit: 10_000_000).flatMap { try? JSONDecoder().decode(StackContext.self, from: $0) }

        let client = await clients.client(for: host)
        let viewer = try await client.viewerLogin()
        guard let detail = try await client.pullRequestDetails([pr.number], in: pr.ref.repo).first else {
            throw PostingError.unavailable("GitHub didn't return the pull request.")
        }
        let fetched = try await mirrors.update(pr.ref, host: host, baseRef: pr.baseRef)
        let pending = try await client.pendingReviewID(on: pr.ref, by: viewer) != nil

        let records = try await state.findings(prKey: pr.key)
        let threads = try await existingThreads(
            in: detail, viewer: viewer, pr: pr, records: records,
            // Whether quoted code has changed can only be judged from a review of the current head.
            head: run.headSha == fetched.headSha ? run.headSha : nil, diff: diff
        )

        var files: [DiffSide: [String: [String]]] = [.left: [:], .right: [:]]
        for original in document.findings {
            let finding = triage.edits[original.id] ?? original
            let file = diff.file(finding.path)
            let path = file?.path ?? finding.path
            guard files[finding.side]?[path] == nil else { continue }
            let source = finding.side == .left ? file?.oldPath ?? path : path
            let revision = finding.side == .left ? meta.mergeBase : meta.headSha
            do {
                // Findings arrive redacted, so the code they quote is compared the same way.
                files[finding.side]?[path] = try await mirrors.lines(of: source, at: revision, in: pr.ref.repo)?
                    .map(Redactor().redact)
            } catch is FileTooLarge {}
        }

        var sent = Set(records.filter { $0.runId == runID && [.posted, .overflow].contains($0.status) }.map(\.fingerprint))
        // GitHub's copy is consulted too, in case a post succeeded but was never recorded.
        let viewerReviews = detail.reviews.filter { $0.author.caseInsensitiveCompare(viewer) == .orderedSame }
        let viewerThreads = detail.threads.compactMap { thread -> (thread: ReviewThread, first: ThreadComment)? in
            guard let first = thread.comments.first, first.author.caseInsensitiveCompare(viewer) == .orderedSame else { return nil }
            return (thread, first)
        }
        let bodies = viewerReviews.map(\.body) + viewerThreads.map(\.first.body)
        var landed: [Landed] = []
        func isFinding(_ marker: Marker) -> Bool {
            marker.runID == runID && !marker.fingerprint.isEmpty && marker.findingID != PostingPlanner.fixedMarkerID
                && marker.findingID != PostingPlanner.summaryMarkerID
        }
        for review in viewerReviews {
            for marker in Marker.all(review.body) where isFinding(marker) {
                landed.append(Landed(fingerprint: marker.fingerprint, findingID: marker.findingID))
            }
        }
        for (thread, first) in viewerThreads {
            for marker in Marker.all(first.body) where isFinding(marker) {
                landed.append(Landed(
                    fingerprint: marker.fingerprint, findingID: marker.findingID, commentID: first.databaseId,
                    threadID: thread.id, line: thread.line, isResolved: thread.isResolved
                ))
            }
        }
        for marker in bodies.flatMap(Marker.all) where marker.runID == runID && !marker.fingerprint.isEmpty {
            if marker.findingID != PostingPlanner.fixedMarkerID { sent.insert(marker.fingerprint) }
        }
        let landedReviewID = viewerReviews.first { Marker.all($0.body).contains { $0.runID == runID && $0.findingID == PostingPlanner.summaryMarkerID } }?.databaseId

        // Only for someone else's pull request: the brief questions its description.
        let brief = pr.isMine ? nil : artifacts.briefData.flatMap { try? BriefParser.parse($0) }

        // The post mode is the run's, as resolved when it started.
        let event: String? = run.postMode == .pending ? nil : "COMMENT"
        // A review whose answer was lost still happened.
        let hasPosted = run.reviewId != nil || bodies.flatMap(Marker.all).contains {
            $0.runID == runID && $0.findingID == PostingPlanner.summaryMarkerID
        }
        var input = PostingInput(
            runID: runID, headSha: run.headSha, agent: run.agent, model: run.modelReported ?? run.modelRequested,
            document: document, diff: diff, files: files, threads: threads,
            contextThreads: Set(context.filter { $0.origin == .prpatrol && $0.findingId != nil }.map(\.threadId)),
            sent: sent, hasPosted: hasPosted, review: config.review, pathExcludes: repository.pathExcludes,
            event: event, triage: triage,
            dismissals: Set(try await state.activeDismissals(prKey: pr.key).map(\.fingerprint)), stack: stack
        )
        input.brief = brief
        // Not on the user's own pull request, where they are the author, nor on a re-check, which replies and resolves.
        if !pr.isMine, run.harnessId != HarnessTemplate.recheckID {
            input.fixBrief = FixBriefInput(
                pullRequest: "\(pr.repo)#\(pr.number)", branch: pr.headRef,
                earlier: context.filter { $0.origin == .prpatrol && $0.findingId != nil && !$0.isResolved }.compactMap { thread in
                    let link = detail.threads.first { $0.id == thread.threadId }?.comments.first?.url
                    let severity = records.first { $0.threadId == thread.threadId }?.severity
                    return FixBriefItem.earlier(thread, link: link.flatMap { $0.isEmpty ? nil : $0 }, severity: severity)
                        .map { FixBriefInput.Earlier(threadID: thread.threadId, item: $0) }
                }
            )
        }
        // Any run's: what one review said, the next needn't say again.
        input.postedBrief = BriefPosting.posted(in: detail.reviews.filter { $0.author.caseInsensitiveCompare(viewer) == .orderedSame }.map(\.body))
        return Gathered(
            run: run, pr: pr, client: client, viewer: viewer, artifacts: artifacts, input: input,
            currentHead: fetched.headSha, hasPendingReview: pending, isOpen: detail.state == .open, landed: landed,
            landedReviewID: landedReviewID
        )
    }

    /// PR Patrol's own threads, noting any dismissed one whose quoted code has since changed.
    private func existingThreads(
        in detail: PullRequestDetail, viewer: String, pr: PRRecord, records: [FindingRecord], head: String?,
        diff: UnifiedDiff
    ) async throws -> [ExistingThread] {
        func isViewer(_ login: String) -> Bool { login.caseInsensitiveCompare(viewer) == .orderedSame }
        let tracked = Dictionary(try await state.threads(prKey: pr.key).map { ($0.threadId, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [ExistingThread] = []
        for thread in detail.threads {
            guard let first = thread.comments.first, isViewer(first.author),
                  let marker = Marker.parse(first.body), !marker.fingerprint.isEmpty
            else { continue }
            let replies = thread.comments.dropFirst().filter { isViewer($0.author) }.compactMap { Marker.parse($0.body) }
            let confirmations = replies.filter { $0.findingID == PostingPlanner.fixedMarkerID }
            let later = replies.compactMap { marker -> Int? in
                guard marker.findingID.hasPrefix(PostingPlanner.laterMarkerPrefix) else { return nil }
                return Int(marker.findingID.dropFirst(PostingPlanner.laterMarkerPrefix.count))
            }
            let record = tracked[thread.id]
            var existing = ExistingThread(
                threadID: thread.id, commentID: first.databaseId, fingerprint: marker.fingerprint,
                isResolved: thread.isResolved,
                // A reply alone doesn't count if someone else did the resolving afterwards.
                resolvedByPRPatrol: record?.resolvedByPRPatrol == true
                    || (!confirmations.isEmpty && thread.resolvedBy.map(isViewer) == true),
                quoteChanged: record?.quoteChanged == true,
                fixedReplyRuns: Set(confirmations.map(\.runID)), laterReplies: Set(later)
            )
            if existing.isResolved, !existing.resolvedByPRPatrol, !existing.quoteChanged, let head,
               let finding = records.first(where: { $0.fingerprint == marker.fingerprint }) {
                let lines: [String]
                do {
                    lines = try await mirrors.lines(of: finding.path, at: head, in: pr.ref.repo) ?? []
                } catch is FileTooLarge {
                    result.append(existing)
                    continue
                }
                // A quote of deleted code is unchanged for as long as the PR still deletes it.
                let removed = diff.file(finding.path)?.hunks.flatMap(\.lines).filter { $0.kind == .removed }.map(\.text) ?? []
                let probe = ReviewFinding(id: "probe", path: finding.path, line: 1, quote: finding.quote, finding: "")
                if [lines, removed].allSatisfy({ AnchorCorrector.locate(probe, in: $0.map(Redactor().redact), preferred: []) == nil }) {
                    existing.quoteChanged = true
                    var updated = record ?? ThreadRecord(threadId: thread.id, prKey: pr.key, origin: .prpatrol, isResolved: true)
                    updated.quoteChanged = true
                    try await state.save(updated)
                }
            }
            result.append(existing)
        }
        return result
    }

    private func preview(_ gathered: Gathered) -> PostingPreview {
        PostingPreview(
            runID: gathered.run.id, prKey: gathered.pr.key, postMode: gathered.run.postMode,
            reviewedHead: gathered.run.headSha, currentHead: gathered.currentHead,
            hasPendingReview: gathered.hasPendingReview, isOpen: gathered.isOpen, input: gathered.input,
            plan: PostingPlanner.plan(gathered.input)
        )
    }

    /// Records that these findings aren't to be raised again on their pull request. Nothing goes to GitHub.
    @discardableResult
    public func dismiss(_ findings: [PlannedFinding], runID: String, reason: String?) async throws -> [DismissalRecord] {
        guard let run = try await state.run(runID) else { throw PostingError.unavailable("That run is no longer known.") }
        let cleaned = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        var saved: [DismissalRecord] = []
        for item in findings {
            saved.append(try await state.dismiss(DismissalRecord(
                prKey: run.prKey, fingerprint: item.fingerprint, path: item.finding.path, quote: item.finding.quote,
                findingText: item.finding.finding, reason: cleaned?.isEmpty == false ? cleaned : nil, runId: runID,
                createdAt: now()
            )))
        }
        return saved
    }

    /// Dismisses every finding of a run, from what was saved with it, without asking GitHub anything.
    @discardableResult
    public func dismissAll(runID: String, reason: String?) async throws -> Int {
        guard let run = try await state.run(runID), let pr = try await state.pr(run.prKey) else {
            throw PostingError.unavailable("That run is no longer known.")
        }
        let artifacts = RunArtifacts(paths.runDirectory(for: pr.ref, runID: runID))
        guard let data = artifacts.findingsData else { throw PostingError.unavailable("This run has no saved findings.") }
        let document = try FindingsParser.parse(data)
        let patch = try SafeDirectory(artifacts.directory).read("context/diff.patch", limit: RunArtifacts.contextLimit)
        let diff = patch.map(UnifiedDiff.parse) ?? UnifiedDiff()
        // Named as the planner names them, so the fingerprints agree.
        let planned = document.findings.map { original -> PlannedFinding in
            var finding = original
            if let file = diff.file(finding.path) { finding.path = file.path }
            return PlannedFinding(
                finding: finding, fingerprint: QuoteText.fingerprint(path: finding.path, category: finding.category, quote: finding.quote),
                placement: .inline, anchor: nil
            )
        }
        try await dismiss(planned, runID: runID, reason: reason)
        return planned.count
    }

    public func undoDismissal(id: Int64) async throws {
        try await state.undoDismissal(id: id, at: now())
    }

    /// - Parameter triage: Nil means the choices saved for the run.
    public func preview(runID: String, triage: Triage? = nil) async throws -> PostingPreview {
        let gathered = try await gather(runID, triage: triage)
        let result = preview(gathered)
        // A review that is on GitHub and was never recorded would leave "Findings waiting" and nothing to click.
        // Held as a post is, so that a second preview or a post can't record the same findings while this one waits.
        if busy.insert(gathered.pr.key).inserted {
            previewing.insert(gathered.pr.key)
            defer {
                previewing.remove(gathered.pr.key)
                busy.remove(gathered.pr.key)
            }
            _ = try? await reconcileLanded(gathered, plan: result.plan, resuming: false)
        }
        // Once something has been sent, `payload.json` records that instead.
        if !busy.contains(gathered.pr.key),
           (try? SafeDirectory(gathered.artifacts.directory).read("posted.json", limit: 10_000_000)) == nil {
            try? write(payload: result.plan, to: gathered.artifacts)
        }
        return result
    }

    private func write(payload plan: PostingPlan, to artifacts: RunArtifacts) throws {
        try SafeDirectory(artifacts.directory).write(
            Data(PostingPreview.payload(plan).utf8), to: "payload.json", permissions: 0o600
        )
    }

    public func post(runID: String, options: PostingOptions = PostingOptions()) async throws -> PostingResult {
        guard let prKey = try await state.run(runID)?.prKey else { throw PostingError.unavailable("That run is no longer known.") }
        guard try await take(prKey) else { throw PostingError.busy }
        defer { busy.remove(prKey) }

        var gathered = try await gather(runID, triage: options.triage)
        gathered.input.confidenceFloor = options.confidenceFloor
        let plan = PostingPlanner.plan(gathered.input)
        if let expected = options.expected, expected.review != plan.review || expected.replies != plan.replies {
            throw PostingError.changed
        }
        let review = options.sendReview ? plan.review : nil
        let replies = options.sendReplies ? plan.replies : []
        if !(review == nil && replies.isEmpty) {
            // Ahead of everything that would make a row: a merged or closed pull request takes no post.
            if options.stopIfNotOpen, !gathered.isOpen { throw PostingError.unavailable(Self.notOpen) }
            // Looked at first: a wait for a moved head or a pending review would promise a post that this stops.
            if options.stopIfAnythingLoads, !plan.safeguards.wouldLoad.isEmpty {
                throw PostingError.wouldLoad(plan.safeguards.wouldLoad)
            }
            if gathered.currentHead != gathered.run.headSha, !options.allowMovedHead {
                throw PostingError.headMoved(current: gathered.currentHead)
            }
            if gathered.hasPendingReview { throw PostingError.pendingReview }
        }

        // Whatever an earlier post left on GitHub without recording it is recorded first.
        let resuming = try await state.postJournal(runID: runID) != nil
        try await reconcileLanded(gathered, plan: plan, resuming: resuming)
        guard review != nil || !replies.isEmpty else {
            let result = try await deliver(gathered, plan: plan, options: options, review: nil, replies: [])
            try? await state.endPost(runID: runID)
            return result
        }
        try await state.beginPost(PostJournalRecord(
            runId: runID, prKey: prKey, startedAt: now(), sendsReview: review != nil, repliesPlanned: replies.count
        ))
        do {
            let result = try await deliver(gathered, plan: plan, options: options, review: review, replies: replies)
            try? await state.endPost(runID: runID)
            return result
        } catch {
            // Failing with an answer left nothing half done that a quit did.
            try? await state.endPost(runID: runID)
            throw error
        }
    }

    private func deliver(
        _ gathered: Gathered, plan: PostingPlan, options: PostingOptions, review: ReviewRequest?, replies: [PlannedReply]
    ) async throws -> PostingResult {
        let runID = gathered.run.id
        var result = PostingResult()
        result.heldReplies = options.sendReplies ? 0 : plan.replies.count
        result.belowFloor = plan.belowFloorCount
        if review != nil || !replies.isEmpty { result.safeguards = plan.safeguards }
        var findings = plan.findings
        var sending = plan
        sending.review = review
        sending.replies = replies
        var sent: [PostedEntry.Reply] = []
        var resolved: [String] = []
        if review != nil || !replies.isEmpty { try write(payload: sending, to: gathered.artifacts) }
        if let review {
            let created: CreatedReview
            var brief = plan.brief
            do {
                created = try await gathered.client.createReview(review, on: gathered.pr.ref)
                result.inline = plan.inlineCount
                result.inBody = plan.bodyCount
                result.fromBrief = plan.briefCount
            } catch GitHubError.validationFailed(let message) where plan.fallback != nil {
                // The error needn't say which comment was at fault, so all of them move.
                sending.review = plan.fallback
                try write(payload: sending, to: gathered.artifacts)
                created = try await gathered.client.createReview(plan.fallback!, on: gathered.pr.ref)
                result.warnings.append("GitHub rejected the inline comments (\(message)); they are in the review body instead.")
                findings = PostingPlanner.movedToBody(findings, from: plan.fallback!)
                result.inBody = findings.count { if case .body = $0.placement { true } else { false } }
                brief = PostingPlanner.markingOmitted(plan.brief, from: plan.fallback!, runID: gathered.run.id)
                result.fromBrief = brief.count(where: \.isSent)
            }
            try? await state.advancePost(runID: runID, stage: .reviewSent, reviewID: created.databaseId)
            let omitted = findings.count { $0.placement == .skipped(.noRoom) }
            if omitted > 0 { result.warnings.append("Some findings (\(omitted)) didn't fit in this review. Post again to send them.") }
            let briefOmitted = brief.count { $0.skipped == .noRoom }
            if briefOmitted > 0 {
                result.warnings.append("Some brief entries (\(briefOmitted)) didn't fit in this review. Post again to send them.")
            }
            result.reviewID = created.databaseId
            result.reviewURL = created.url
            result.isPending = review.event == nil
        }
        // Replies sent on their own settle the run only when no review is left to go with them.
        let reviewDealtWith = options.sendReview || plan.review == nil
        // Held replies and nothing else is not yet a post.
        let settled = result.reviewID != nil || result.heldReplies == 0
        try await record(findings, gathered: gathered, reviewID: result.reviewID ?? gathered.landedReviewID, reviewDealtWith: reviewDealtWith, settled: settled)
        try? await state.advancePost(runID: runID, stage: .recorded)
        if let reviewID = result.reviewID {
            do {
                try await link(gathered, reviewID: reviewID)
            } catch {
                result.warnings.append("Posted, but couldn't read back the comment threads: \(error.localizedDescription)")
            }
        }
        await send(replies, gathered: gathered, into: &result, sent: &sent, resolved: &resolved)
        // The run's row in Ready to Post goes only once nothing is owed: it is what sends the rest.
        if reviewDealtWith, settled {
            if result.unsentReplies == 0 {
                try? await state.settleHeldReview(runID: runID, as: .posted, at: now())
            } else {
                try? await state.markHeldReviewOwesReplies(runID: runID)
            }
        }
        let answered = result.answered
        if answered > 0 { try? await state.modifyRun(runID) { $0.answeredCount = answered } }
        do {
            try await recordDeferrals(findings, replies: replies, sent: sent, gathered: gathered, reviewWent: result.reviewID != nil)
        } catch {
            result.warnings.append("Posted, but couldn't note what waits for later in the stack: \(error.localizedDescription)")
        }
        if result.reviewID != nil || !sent.isEmpty || !resolved.isEmpty {
            do {
                var entries = try gathered.artifacts.read([PostedEntry].self, from: "posted.json") ?? []
                entries.append(PostedEntry(
                    postedAt: now(), reviewID: result.reviewID, reviewURL: result.reviewURL, pending: result.isPending,
                    replies: sent, resolved: resolved, warnings: result.warnings
                ))
                try gathered.artifacts.write(entries, to: "posted.json")
            } catch {
                result.warnings.append("Posted, but couldn't record it in the run folder: \(error.localizedDescription)")
            }
        }
        return result
    }

    // MARK: A post that a quit or crash cut short

    /// Records what of a run's findings is already on GitHub without being recorded here, from GitHub's own copy: a
    /// quit or crash after GitHub took the review, or an answer that never came, leaves exactly that. Nothing is sent
    /// to GitHub. The run counts as posted, as it would had the post finished.
    /// - Parameter resuming: Whether an earlier post of this run was cut short, so that what it didn't get to note
    ///   about fixes later in the stack is noted now.
    /// - Returns: The findings recorded now, placed as they were on GitHub.
    @discardableResult
    private func reconcileLanded(_ gathered: Gathered, plan: PostingPlan, resuming: Bool) async throws -> [PlannedFinding] {
        let run = gathered.run
        let records = try await state.findings(runID: run.id)
        func recorded(_ item: PlannedFinding) -> Bool {
            records.contains { $0.findingId == item.finding.id && $0.fingerprint == item.fingerprint && [.posted, .overflow].contains($0.status) }
        }
        var recovered: [PlannedFinding] = []
        var rows: [FindingRecord] = []
        for item in plan.findings where item.placement == .skipped(.alreadyPosted) && !recorded(item) {
            guard let found = gathered.landed.first(where: {
                $0.fingerprint == item.fingerprint && $0.findingID == Marker.sanitize(item.finding.id)
            }) else { continue }
            var placed = item
            placed.placement = found.threadID == nil ? .body(.outsideDiff) : .inline
            recovered.append(placed)
            rows.append(FindingRecord(
                runId: run.id, findingId: item.finding.id, prKey: gathered.pr.key, fingerprint: item.fingerprint,
                path: item.finding.path, requestedLine: item.finding.line,
                postedLine: found.threadID == nil ? nil : found.line ?? item.line, anchorCorrected: item.anchor?.corrected == true,
                severity: item.finding.severity, category: item.finding.category, quote: item.finding.quote,
                status: found.threadID == nil ? .overflow : .posted, commentId: found.commentID, threadId: found.threadID
            ))
            if let thread = found.threadID {
                try await state.save(ThreadRecord(threadId: thread, prKey: gathered.pr.key, origin: .prpatrol, isResolved: found.isResolved))
            }
        }
        // Findings recorded as posted whose thread was never linked, because the post was cut short between the two.
        var repaired: [FindingRecord] = []
        for var row in records where [.posted, .overflow].contains(row.status) && row.threadId == nil && row.runId == run.id {
            guard let found = gathered.landed.first(where: {
                $0.fingerprint == row.fingerprint && $0.findingID == Marker.sanitize(row.findingId) && $0.threadID != nil
            }) else { continue }
            row.commentId = found.commentID
            row.threadId = found.threadID
            row.status = .posted
            repaired.append(row)
            if let thread = found.threadID {
                try await state.save(ThreadRecord(threadId: thread, prKey: gathered.pr.key, origin: .prpatrol, isResolved: found.isResolved))
            }
        }
        if !repaired.isEmpty { try await state.save(repaired) }
        // Findings noted as posted while the post was cut short before it noted what waits for later in the stack.
        let resumed = resuming ? plan.findings.filter { $0.placement == .skipped(.alreadyPosted) && recorded($0) } : []
        // A review that carried only a summary has no finding to show it landed, only its own marker.
        let journal = try await state.postJournal(runID: run.id)
        let summaryOnly = resuming && journal?.sendsReview == true && gathered.landedReviewID != nil
            && run.reviewId == nil && run.closedAs == nil && recovered.isEmpty
        guard !recovered.isEmpty || !resumed.isEmpty || summaryOnly else { return [] }
        try await state.save(rows)
        if !recovered.isEmpty || summaryOnly, journal?.sendsReview != false {
            try await state.modifyRun(run.id) {
                $0.reviewId = gathered.landedReviewID ?? $0.reviewId
                $0.status = .posted
                $0.error = nil
            }
            try await state.markReviewed(runID: run.id, closedAs: .posted)
            // What landed without being recorded is the interrupted post's: an earlier one's was recorded before the
            // journal began. Noted there, as the start's recovery may come after a preview that recorded it.
            if journal?.stage == .started {
                try? await state.advancePost(runID: run.id, stage: .reviewSent, reviewID: gathered.landedReviewID)
            }
            await pin(gathered.pr.ref, sha: run.headSha)
            var entries = (try? gathered.artifacts.read([PostedEntry].self, from: "posted.json")) ?? []
            entries.append(PostedEntry(
                postedAt: now(), reviewID: gathered.landedReviewID, reviewURL: nil, pending: gathered.landedReviewID == nil,
                replies: [], resolved: [],
                warnings: ["Recorded afterwards from what is on GitHub: PR Patrol quit before it could note this post."]
            ))
            try? gathered.artifacts.write(entries, to: "posted.json")
        }
        // Noted with the stack context the run had; a failure here is the next click's to retry.
        var placed = recovered
        for item in resumed {
            var item = item
            item.placement = .inline
            placed.append(item)
        }
        try? await recordDeferrals(placed, replies: [], sent: [], gathered: gathered, reviewWent: true)
        return recovered
    }

    /// What an interrupted post of a run left: said in a sentence, with what to do about it.
    public struct InterruptedPost: Equatable, Sendable {
        public var runID: String
        public var prKey: String
        public var note: String
    }

    /// Finds the posts a quit or crash cut short, records what reached GitHub, and says what is left for a click. Posts
    /// whose pull request can't be read now stay for the next time. Nothing is sent to GitHub.
    public func recoverInterruptedPosts() async -> [InterruptedPost] {
        var found: [InterruptedPost] = []
        for listed in (try? await state.interruptedPosts()) ?? [] {
            guard (try? await take(listed.prKey)) == true else { continue }
            defer { busy.remove(listed.prKey) }
            // Read once the pull request is held: a preview that had it may have noted that the review landed.
            guard let journal = try? await state.postJournal(runID: listed.runId) else { continue }
            guard (try? await state.run(journal.runId)) != nil else {
                try? await state.endPost(runID: journal.runId)
                continue
            }
            do {
                let gathered = try await gather(journal.runId, triage: (try? await state.triage(runID: journal.runId)) ?? Triage())
                let plan = PostingPlanner.plan(gathered.input)
                let recovered = try await reconcileLanded(gathered, plan: plan, resuming: true)
                let replies = plan.replies.count
                var parts: [String] = []
                if journal.sendsReview {
                    parts.append(recovered.isEmpty && plan.review != nil && journal.stage == .started
                        ? "PR Patrol quit while posting these findings, before they reached GitHub, so nothing was sent."
                        : "PR Patrol quit while posting these findings. They had reached GitHub, and are recorded now.")
                } else {
                    parts.append("PR Patrol quit while sending replies.")
                }
                if replies > 0 {
                    parts.append("\(replies == 1 ? "1 reply" : "\(replies) replies") to fixed threads \(replies == 1 ? "wasn't" : "weren't") sent.")
                }
                if recovered.isEmpty ? plan.review != nil || replies > 0 : replies > 0 { parts.append("Post sends what is left.") }
                let note = parts.joined(separator: " ")
                try? await state.notePosting(runID: journal.runId, note, at: now())
                try? await state.endPost(runID: journal.runId)
                found.append(InterruptedPost(runID: journal.runId, prKey: journal.prKey, note: note))
            } catch PostingError.unavailable {
                // The run can't be posted from any more, so there is nothing for a journal to wait for. What did reach
                // GitHub is still found by its markers if the run comes back.
                try? await state.endPost(runID: journal.runId)
            } catch {
                // Left as it is: the next attempt reads GitHub again.
                continue
            }
        }
        return found
    }

    private func record(
        _ findings: [PlannedFinding], gathered: Gathered, reviewID: Int?, reviewDealtWith: Bool, settled: Bool
    ) async throws {
        guard reviewDealtWith else { return }
        let records = findings.compactMap { item -> FindingRecord? in
            let status: FindingStatus
            switch item.placement {
            case .inline: status = .posted
            case .body: status = .overflow
            case .skipped(.duplicate): status = .duplicate
            case .skipped(.dismissed), .skipped(.dismissedByYou): status = .dismissed
            case .skipped(.triagedOut): status = .triagedOut
            case .skipped(.alreadyPosted), .skipped(.noRoom), .skipped(.belowFloor): return nil
            }
            // Nothing was sent if there was no review to carry it.
            if reviewID == nil, status == .posted || status == .overflow { return nil }
            return FindingRecord(
                runId: gathered.run.id, findingId: item.finding.id, prKey: gathered.pr.key, fingerprint: item.fingerprint,
                path: item.finding.path, requestedLine: item.finding.line,
                postedLine: status == .posted ? item.line : nil, anchorCorrected: item.anchor?.corrected == true,
                severity: item.finding.severity, category: item.finding.category, quote: item.finding.quote, status: status
            )
        }
        try await state.save(records)
        guard settled else { return }
        try await state.modifyRun(gathered.run.id) {
            $0.reviewId = reviewID ?? $0.reviewId
            $0.status = .posted
            $0.error = nil
        }
        // Only now has the PR been reviewed: the findings went out, or a pending review holds them.
        try await state.markReviewed(runID: gathered.run.id, closedAs: .posted)
        await pin(gathered.pr.ref, sha: gathered.run.headSha)
    }

    /// Notes each finding sent as fixed later in the stack, and each thread told so, with what the pull request above
    /// does to the file, so a poll can tell when that fix goes.
    private func recordDeferrals(
        _ findings: [PlannedFinding], replies: [PlannedReply], sent: [PostedEntry.Reply], gathered: Gathered, reviewWent: Bool
    ) async throws {
        guard let stack = gathered.input.stack else { return }
        let pr = gathered.pr
        let records = try await state.findings(prKey: pr.key)
        func deferral(fingerprint: String, path: String, severity: Severity, findingID: String?, threadID: String?, number: Int) async -> StackDeferralRecord {
            let holder = stack.above.first { $0.number == number }
            var digest: String?
            if let head = holder?.headSha, let base = holder?.mergeBase {
                digest = try? await mirrors.pathDigest(in: pr.ref.repo, from: base, to: head, path: path)
            }
            let laterKey = PRRef(repo: pr.ref.repo, number: number).key
            // Without a digest the first push to it counts as a change, which takes knowing where it is now: with
            // no head either, the next poll would take the fix for lost though nothing was pushed.
            var head = holder?.headSha
            if head == nil { head = (try? await state.pr(laterKey))?.headSha }
            return StackDeferralRecord(
                prKey: pr.key, repoKey: pr.repoKey, fingerprint: fingerprint, path: path, severity: severity,
                runId: gathered.run.id, findingId: findingID, threadId: threadID,
                laterKey: laterKey, laterNumber: number, laterHeadSha: head, laterDigest: digest, createdAt: now()
            )
        }
        if reviewWent {
            for item in findings {
                guard let later = item.later else { continue }
                switch item.placement {
                case .inline, .body: break
                case .skipped: continue
                }
                let record = records.first { $0.runId == gathered.run.id && $0.findingId == item.finding.id && $0.fingerprint == item.fingerprint }
                try await state.record(await deferral(
                    fingerprint: item.fingerprint, path: item.finding.path, severity: item.finding.severity,
                    findingID: item.finding.id, threadID: record?.threadId, number: later.number
                ))
            }
        }
        let replied = Set(sent.map(\.thread))
        for reply in replies where !reply.resolve && replied.contains(reply.threadID) {
            guard let number = gathered.input.document.resolutions.first(where: { $0.threadId == reply.threadID })?.number else { continue }
            let record = records.first { $0.threadId == reply.threadID }
            let thread = gathered.input.threads.first { $0.threadID == reply.threadID }
            guard let path = record?.path ?? pr.detail?.threads.first(where: { $0.id == reply.threadID })?.path else { continue }
            try await state.record(await deferral(
                fingerprint: record?.fingerprint ?? thread?.fingerprint ?? reply.threadID, path: path,
                // Not knowing how serious it is, it is taken to be serious enough to hold back an approval.
                severity: record?.severity ?? .high, findingID: record?.findingId, threadID: reply.threadID, number: number
            ))
        }
    }

    /// Keeps the reviewed commit reachable. Failing to isn't a reason to fail the post.
    private func pin(_ pr: PRRef, sha: String) async {
        try? await mirrors.pinReviewed(pr, sha: sha)
    }

    /// Closes a run whose findings aren't to be posted. The PR counts as reviewed, and nothing is sent.
    public func closeWithoutPosting(runID: String) async throws {
        guard let prKey = try await state.run(runID)?.prKey else { throw PostingError.unavailable("That run is no longer known.") }
        guard try await take(prKey) else { throw PostingError.busy }
        defer { busy.remove(prKey) }
        // Read once the pull request is held: a preview that had it may have recorded the run as posted.
        guard let run = try await state.run(runID) else { throw PostingError.unavailable("That run is no longer known.") }
        guard run.status == .findingsReady else {
            throw PostingError.unavailable("Only a run with findings waiting can be closed this way.")
        }
        try await state.markReviewed(runID: runID, closedAs: .nothingToPost, status: .finished)
        try? await state.settleHeldReview(runID: runID, as: .closed, at: now())
        try? await state.endPost(runID: runID)
        if let pr = try await state.pr(run.prKey) { await pin(pr.ref, sha: run.headSha) }
    }

    /// Whether the viewer already has a pending review on the pull request, for a warning that must never hold anything up.
    public func hasPendingReview(prKey: String) async -> Bool {
        guard let (pr, client) = try? await target(prKey), let viewer = try? await client.viewerLogin() else { return false }
        return ((try? await client.pendingReviewID(on: pr.ref, by: viewer)) ?? nil) != nil
    }

    // MARK: Replying to and resolving threads, one explicit click at a time

    /// What a reply would send, exactly. Only one of these can be sent, so the text shown is the text sent.
    public struct ThreadReplyPreview: Equatable, Sendable {
        public var prKey: String
        public var threadID: String
        public var commentID: Int
        public var text: String
    }

    /// Prepares a reply to a thread. Nothing is sent.
    public func replyPreview(prKey: String, threadID: String, text: String) async throws -> ThreadReplyPreview {
        guard let pr = try await state.pr(prKey) else { throw PostingError.unavailable("That pull request is no longer known.") }
        guard let thread = pr.detail?.threads.first(where: { $0.id == threadID }),
              let commentID = thread.comments.first?.databaseId
        else { throw PostingError.unavailable("That thread has no comment to reply to.") }
        // Whatever was typed or pasted, known token patterns don't go out.
        let cleaned = Redactor().redact(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw PostingError.unavailable("There is nothing to send.") }
        return ThreadReplyPreview(prKey: prKey, threadID: threadID, commentID: commentID, text: cleaned)
    }

    /// Sends a prepared reply.
    @discardableResult
    public func send(_ reply: ThreadReplyPreview) async throws -> PostedComment {
        let (pr, client) = try await target(reply.prKey)
        guard pr.state == .open else { throw PostingError.unavailable("That pull request isn't open.") }
        return try await client.reply(toComment: reply.commentID, body: reply.text, on: pr.ref)
    }

    /// Resolves a thread on GitHub.
    public func resolve(prKey: String, threadID: String) async throws {
        let (pr, client) = try await target(prKey)
        guard pr.state == .open else { throw PostingError.unavailable("That pull request isn't open.") }
        guard pr.detail?.threads.contains(where: { $0.id == threadID }) == true else {
            throw PostingError.unavailable("That thread isn't on this pull request.")
        }
        try await client.resolveThread(id: threadID)
        // A thread this app doesn't track yet is picked up by the next poll.
        if var record = try await state.threads(prKey: prKey).first(where: { $0.threadId == threadID }) {
            record.isResolved = true
            try await state.save(record)
        }
        // Shown resolved straight away; the next poll replaces this with what GitHub says.
        let viewer = try await state.repo(pr.repoKey)?.viewerLogin
        try await state.modifyPR(prKey) { record in
            guard let index = record.detail?.threads.firstIndex(where: { $0.id == threadID }) else { return }
            record.detail?.threads[index].isResolved = true
            record.detail?.threads[index].resolvedBy = viewer
        }
    }

    private func target(_ prKey: String) async throws -> (PRRecord, any GitHubClient) {
        let config = await config.current.config
        guard let pr = try await state.pr(prKey) else { throw PostingError.unavailable("That pull request is no longer known.") }
        guard let host = config.github.hosts.first(where: { $0.host.caseInsensitiveCompare(pr.host) == .orderedSame }) else {
            throw PostingError.unavailable("\(pr.repo) is no longer configured.")
        }
        return (pr, await clients.client(for: host))
    }

    /// Finds the threads GitHub made for the inline comments.
    private func link(_ gathered: Gathered, reviewID: Int) async throws {
        let comments = try await gathered.client.comments(inReview: reviewID, on: gathered.pr.ref)
        guard !comments.isEmpty else { return }
        let detail = try await gathered.client.pullRequestDetails([gathered.pr.number], in: gathered.pr.ref.repo).first
        var records = try await state.findings(runID: gathered.run.id)
        for comment in comments {
            guard let marker = Marker.parse(comment.body),
                  let index = records.firstIndex(where: { $0.fingerprint == marker.fingerprint && Marker.sanitize($0.findingId) == marker.findingID })
            else { continue }
            records[index].commentId = comment.databaseId
            if let thread = detail?.threads.first(where: { $0.comments.first?.databaseId == comment.databaseId }) {
                records[index].threadId = thread.id
                try await state.save(ThreadRecord(
                    threadId: thread.id, prKey: gathered.pr.key, origin: .prpatrol, isResolved: thread.isResolved,
                    lastCommentId: thread.comments.last?.id
                ))
            }
        }
        try await state.save(records)
    }

    private func send(
        _ replies: [PlannedReply], gathered: Gathered, into result: inout PostingResult,
        sent: inout [PostedEntry.Reply], resolved: inout [String]
    ) async {
        for reply in replies {
            do {
                if let body = reply.body {
                    let comment = try await gathered.client.reply(toComment: reply.commentID, body: body, on: gathered.pr.ref)
                    sent.append(.init(thread: reply.threadID, commentID: comment.databaseId))
                    result.replied += 1
                    if reply.drafted != nil { result.answered += 1 }
                }
            } catch {
                result.warnings.append("Couldn't reply to a fixed thread: \(error.localizedDescription)")
                result.owe(error)
                continue
            }
            guard reply.resolve else { continue }
            do {
                try await gathered.client.resolveThread(id: reply.threadID)
                result.resolved += 1
                resolved.append(reply.threadID)
                var record = try await state.threads(prKey: gathered.pr.key).first { $0.threadId == reply.threadID }
                    ?? ThreadRecord(threadId: reply.threadID, prKey: gathered.pr.key, origin: .prpatrol, isResolved: true)
                record.isResolved = true
                record.resolvedByPRPatrol = true
                try await state.save(record)
            } catch {
                result.warnings.append("Replied, but couldn't resolve the thread: \(error.localizedDescription)")
                // One that won't pass, such as no permission to resolve, stays a warning: the reply is what mattered.
                if Self.isPassing(error) { result.owe(error) }
            }
        }
    }

    /// How long a held post that will post on its own keeps trying: from the first failure, or the first time a pending
    /// review of the user's stopped it. After that it waits for a click, and says so.
    public static let retryWindow: TimeInterval = 24 * 3600

    /// Posts findings that need no confirmation, according to the run's mode and post mode.
    public func automatic(_ snapshot: FindingsSnapshot) async -> AutomaticPosting {
        guard snapshot.document != nil, let run = try? await state.run(snapshot.runID) else {
            return .held("There are no findings to post.")
        }
        let interactivePost = await config.current.config.review.interactivePost
        if run.postMode == .triage { return .held("Triage mode: choose what to post in the Findings tab.") }
        if run.wasAttended, interactivePost == .confirm { return .held("Waiting for you to post.") }
        return await attempt(run)
    }

    /// What PR Patrol does on its own with a run's findings: posts them, or holds them in Ready to Post with the reason.
    /// A held post that will post on its own is tried again through here, so it meets the same gate and floor.
    ///
    /// For a run an automatic trigger started, the repository's gate holds everything, and the confidence floor leaves
    /// out findings below it and holds those. A run the user started has neither. Whoever started it, the whole post is
    /// held when any of it may load from outside `review.imageDomains`.
    public func attempt(_ run: RunRecord) async -> AutomaticPosting {
        var settings: EffectiveAutopilot?
        let pr = try? await state.pr(run.prKey)
        // As the last poll saw it, in case GitHub can't be asked: `post` asks GitHub itself.
        if let pr, pr.state != .open { return .held(Self.notOpen) }
        if run.trigger.isAutomatic, let repoKey = pr?.repoKey {
            settings = await config.current.config.autopilot(forRepositoryKey: repoKey)
        }
        do {
            if settings?.gate == true {
                // Held only if something would have gone out: a review whose findings are all already there has no post.
                let preview = try await self.preview(runID: run.id)
                if !preview.plan.isEmpty {
                    if !preview.isOpen { return .held(Self.notOpen) }
                    await hold(run, .gate)
                    await supersedeOlder(than: run)
                    return .held("Held by the gate: it waits in Ready to Post.")
                }
            }
            while true {
                do {
                    let result = try await post(runID: run.id, options: PostingOptions(
                        sendReplies: run.postMode == .comment, confidenceFloor: settings?.confidenceFloor,
                        stopIfAnythingLoads: true, stopIfNotOpen: true
                    ))
                    if result.unsentReplies > 0 {
                        // Ahead of the floor: the next try applies that again.
                        await hold(run, .postFailed, detail: result.unsentWhy, retries: result.unsentCanPass)
                        try? await state.markHeldReviewOwesReplies(runID: run.id)
                    } else if result.belowFloor > 0 {
                        await hold(run, .confidenceFloor)
                    }
                    await supersedeOlder(than: run)
                    if result.unsentReplies > 0, result.reviewID == nil, result.replied == 0, result.resolved == 0 {
                        return .held(result.warnings.joined(separator: " "))
                    }
                    return .posted(result)
                } catch PostingError.busy {
                    // A rewrite that arrives mid-post is sent once the earlier one is done.
                    try await Task.sleep(for: .milliseconds(200))
                }
            }
        } catch {
            return .held(await holdAfterFailure(run, error))
        }
    }

    static let notOpen = "That pull request isn't open, so nothing was posted."

    /// Whether a failure is one that passes by itself: GitHub having a bad moment, a limit that resets, no network.
    static func isPassing(_ error: any Error) -> Bool {
        switch error {
        case GitHubError.server, GitHubError.rateLimited, is URLError: true
        default: false
        }
    }

    /// Makes a row of a failure, and says what it was.
    private func holdAfterFailure(_ run: RunRecord, _ error: any Error) async -> String {
        switch error {
        case PostingError.unavailable:
            return error.localizedDescription
        case PostingError.wouldLoad(let what):
            await hold(run, .renderCheck, detail: SafeguardReport.list(what))
        case PostingError.headMoved:
            await hold(run, .headMoved)
        case PostingError.pendingReview:
            await hold(run, .pendingReview, retries: true)
        default:
            await hold(run, .postFailed, detail: error.localizedDescription, retries: Self.isPassing(error))
        }
        await supersedeOlder(than: run)
        return error.localizedDescription
    }

    /// Keeps a run's one waiting `review` row, made or brought up to date. `retries` is whether the row will post on its
    /// own, until `retryWindow` after it first did.
    private func hold(_ run: RunRecord, _ reason: HeldPostReason, detail: String? = nil, retries: Bool = false) async {
        let at = now()
        var until: Date?
        var existing = try? await state.waitingReview(runID: run.id)
        if !retries {
            // A failure that won't pass ends the retries, even when the row was held for one that would.
            until = nil
        } else if let row = existing, row.reason == reason {
            until = row.retryUntil
        } else {
            until = at.addingTimeInterval(Self.retryWindow)
        }
        var note = detail
        if let limit = until, limit <= at {
            until = nil
            note = [detail, "Stopped trying again after 24 hours."].compactMap { $0 }.joined(separator: " ")
        }
        if var row = existing {
            row.reason = reason
            row.detail = note
            row.retryUntil = until
            row.lastTriedAt = at
            try? await state.update(row)
        } else {
            existing = try? await state.insert(HeldPostRecord(
                prKey: run.prKey, kind: .review, runId: run.id, reason: reason, headSha: run.headSha, createdAt: at,
                detail: note, retryUntil: until, lastTriedAt: at
            ))
        }
    }

    /// A later automatic run has posted or been held, so what an older one still holds is stale.
    private func supersedeOlder(than run: RunRecord) async {
        guard run.trigger.isAutomatic else { return }
        try? await state.supersedeHeldReviews(prKey: run.prKey, olderThan: run, at: now())
    }
}
