import Foundation

/// Computes the fingerprint of a PR's change content (SPEC §5).
public protocol ChangeFingerprinting: Sendable {
    func change(for pr: PRRef, host: GitHubHost, baseRef: String, headSha: String) async throws -> ChangeFingerprint
}

/// Hears about PRs that were closed or merged.
public protocol ClosedPRHandling: Sendable {
    func pullRequestClosed(_ pr: PRRef) async
}

public struct PolledEvent: Equatable, Sendable {
    public var pr: PRRef
    public var title: String
    public var event: PatrolEvent

    public init(pr: PRRef, title: String, event: PatrolEvent) {
        self.pr = pr
        self.title = title
        self.event = event
    }
}

public struct RepoPollResult: Sendable {
    public var repo: RepoRef
    public var events: [PolledEvent] = []
    /// The first sync of a repository shows what is there without interrupting.
    public var isFirstSync = false
    public var error: String?
    /// A problem that left part of the sync for the next poll.
    public var warning: String?
    public var rateLimit: RateLimit?
}

public actor SyncEngine {
    private let store: StateStore
    private let clients: any GitHubClientProviding
    private let fingerprinter: (any ChangeFingerprinting)?
    private let branchChecker: (any BranchChecking)?
    private let closedHandler: (any ClosedPRHandling)?
    private let stackFixChecker: (any StackFixChecking)?
    private let now: @Sendable () -> Date

    public init(
        store: StateStore,
        clients: any GitHubClientProviding,
        fingerprinter: (any ChangeFingerprinting)? = nil,
        branchChecker: (any BranchChecking)? = nil,
        closedHandler: (any ClosedPRHandling)? = nil,
        stackFixChecker: (any StackFixChecking)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.clients = clients
        self.fingerprinter = fingerprinter
        self.branchChecker = branchChecker
        self.closedHandler = closedHandler
        self.stackFixChecker = stackFixChecker
        self.now = now
    }

    private struct Unfingerprinted {
        var ref: PRRef
        var summary: PullRequestSummary
        var host: GitHubHost
        var isNewlyEligible: Bool
    }

    /// - Parameters:
    ///   - only: The keys of the repositories to poll. Nil for every enabled one.
    ///   - listed: Called once the PR lists are stored, ahead of the fetches that
    ///     fingerprinting needs (the first of which clones the repository).
    public func poll(
        config: Config, only: Set<String>? = nil, listed: (@Sendable () async -> Void)? = nil
    ) async -> [RepoPollResult] {
        var results: [RepoPollResult] = []
        var pending: [[Unfingerprinted]] = []
        for repository in config.repositories where repository.enabled && only?.contains(RepoRef(repository).key) != false {
            if Task.isCancelled { break }
            let (result, unfingerprinted) = await list(repository, config: config)
            results.append(result)
            pending.append(unfingerprinted)
        }
        await listed?()
        for index in results.indices {
            for item in pending[index] where !Task.isCancelled {
                await fingerprint(item, into: &results[index])
            }
            // After fingerprinting, which fetches these pull requests and so the base, most need no fetch. The rest
            // of the open ones are left alone: each could cost a fetch, and a repository can have hundreds.
            for item in pending[index] where !Task.isCancelled {
                await checkBranch(item)
            }
            if !Task.isCancelled, results[index].error == nil {
                await checkDeferrals(in: results[index].repo, config: config, into: &results[index])
            }
        }
        return results
    }

    /// Whether the fixes findings were posted as waiting for, higher in a stack, are still there (SPEC §8.4). One event
    /// per pull request that lost any. A check that fails is tried again next poll rather than taken for a loss.
    private func checkDeferrals(in repo: RepoRef, config: Config, into result: inout RepoPollResult) async {
        guard let deferrals = try? await store.activeDeferrals(repoKey: repo.key), !deferrals.isEmpty else { return }
        let host = config.github.hosts.first { $0.host.caseInsensitiveCompare(repo.host) == .orderedSame }
        var changed: [StackDeferralRecord] = []
        var losses: [String: [Int: String]] = [:]
        var lowers: [String: PRRecord] = [:]
        for var deferral in deferrals {
            func settle() {
                deferral.status = .settled
                changed.append(deferral)
            }
            func lose(_ reason: String) {
                deferral.status = .lost
                deferral.lostAt = now()
                deferral.lostReason = reason
                changed.append(deferral)
                losses[deferral.prKey, default: [:]][deferral.laterNumber] = reason
            }
            guard let lower = try? await store.pr(deferral.prKey) else { continue }
            lowers[lower.key] = lower
            if lower.state != .open { settle(); continue }
            if let thread = deferral.threadId, lower.detail?.threads.first(where: { $0.id == thread })?.isResolved == true {
                settle()
                continue
            }
            guard let holder = try? await store.pr(deferral.laterKey) else { continue }
            switch holder.state {
            case .merged:
                settle()
            case .closed:
                lose("#\(holder.number) closed without merging.")
            case .open:
                guard holder.headSha != deferral.laterHeadSha, let stackFixChecker, let host,
                      let digest = try? await stackFixChecker.pathDigest(
                          for: holder.ref, host: host, baseRef: holder.baseRef, baseSha: holder.baseSha,
                          headSha: holder.headSha, path: deferral.path
                      )
                else { continue }
                if digest == deferral.laterDigest {
                    deferral.laterHeadSha = holder.headSha
                    changed.append(deferral)
                } else {
                    lose("#\(holder.number) was pushed to, and what it changes in \(deferral.path) is different now.")
                }
            }
        }
        var events: [String: [PatrolEvent]] = [:]
        for (prKey, reasons) in losses {
            let numbers = reasons.keys.sorted()
            let summary = "The fix in \(CommentRenderer.list(numbers)) may be gone: "
                + numbers.compactMap { reasons[$0] }.joined(separator: " ")
            events[prKey] = [PatrolEvent(.stackFixLost, summary: summary)]
        }
        do {
            try await store.update(changed, events: events, at: now())
        } catch {
            result.warning = "Couldn't record what changed higher in a stack: \(error.localizedDescription)"
            return
        }
        for (prKey, raised) in events.sorted(by: { $0.key < $1.key }) {
            guard let lower = lowers[prKey] else { continue }
            result.events += raised.map { PolledEvent(pr: lower.ref, title: lower.title, event: $0) }
        }
    }

    /// - Returns: The result, and the eligible pull requests, to fingerprint and to check the branch of.
    private func list(_ repository: RepositoryConfig, config: Config) async -> (RepoPollResult, [Unfingerprinted]) {
        let repo = RepoRef(repository)
        var result = RepoPollResult(repo: repo)
        var record = (try? await store.repo(repo.key))
            ?? RepoRecord(key: repo.key, host: repo.host, name: repo.fullName)
        guard let host = config.github.hosts.first(where: { $0.host.caseInsensitiveCompare(repo.host) == .orderedSame }) else {
            result.error = "\(repo.host) isn't in github.hosts."
            return (result, [])
        }
        var unfingerprinted: [Unfingerprinted] = []
        let client = await clients.client(for: host)
        result.isFirstSync = record.lastPollAt == nil
        let previousPoll = record.lastPollAt
        let started = now()
        do {
            let viewer = try await client.viewerLogin()
            let snapshot = try await client.openPullRequests(in: repo)
            let known = try await store.prs(inRepo: repo.key)
            let byNumber = Dictionary(uniqueKeysWithValues: known.map { ($0.number, $0) })

            var evaluated: [(summary: PullRequestSummary, eligibility: Eligibility)] = []
            var needsDetail: [Int] = []
            for summary in snapshot.pullRequests {
                let eligibility = Eligibility.evaluate(summary, repository: repository, ownPRs: config.ownPRs, viewer: viewer)
                evaluated.append((summary, eligibility))
                var tracked = false
                if let previous = byNumber[summary.number] {
                    tracked = !(try await store.threads(prKey: previous.key)).isEmpty
                }
                if eligibility.isEligible || tracked { needsDetail.append(summary.number) }
            }

            let open = Set(snapshot.pullRequests.map(\.number))
            var dropped: [PRRecord] = []
            for previous in known where previous.state == .open && !open.contains(previous.number) {
                dropped.append(previous)
            }
            let fetched = try await client.pullRequestDetails(needsDetail + dropped.map(\.number), in: repo)
            let details = Dictionary(fetched.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })

            for (summary, eligibility) in evaluated {
                let ref = PRRef(repo: repo, number: summary.number)
                let previous = byNumber[summary.number]
                let events = try await process(
                    ref: ref, summary: summary, eligibility: eligibility, previous: previous,
                    detail: details[summary.number], viewer: viewer, host: host, config: config,
                    previousPoll: previousPoll
                )
                result.events += events.map { PolledEvent(pr: ref, title: summary.title, event: $0) }
                if eligibility.isEligible {
                    unfingerprinted.append(Unfingerprinted(
                        ref: ref, summary: summary, host: host, isNewlyEligible: events.contains { $0.type == .newEligible }
                    ))
                }
            }

            for previous in dropped {
                // Without an answer the PR is left as it was and asked about again next time.
                guard let detail = details[previous.number], detail.state != .open else { continue }
                var closed = previous
                closed.state = detail.state
                closed.closedAt = now()
                closed.eligible = false
                closed.detail = detail
                let threads = try await store.threads(prKey: previous.key)
                let followed = previous.eligible || !threads.isEmpty
                let event = PatrolEvent(
                    detail.state == .merged ? .merged : .closed,
                    summary: detail.state == .merged ? "Merged" : "Closed"
                )
                // My own merging or closing isn't news.
                let isNews = followed && detail.closedBy?.caseInsensitiveCompare(viewer) != .orderedSame
                try await store.commit(pr: closed, threads: [], seen: [], events: isNews ? [event] : [], at: now())
                try await store.settleHeldPosts(prKey: previous.key, as: .closed, at: now())
                if isNews {
                    result.events.append(PolledEvent(pr: previous.ref, title: previous.title, event: event))
                }
                await closedHandler?.pullRequestClosed(previous.ref)
            }

            record.lastPollAt = started
            record.lastError = nil
            record.viewerLogin = viewer
            record.viewerPermission = snapshot.viewerPermission
        } catch {
            result.error = error.localizedDescription
            record.lastError = error.localizedDescription
        }
        result.rateLimit = await client.rateLimit()
        do {
            try await store.save(record)
        } catch {
            result.error = error.localizedDescription
        }
        return (result, unfingerprinted)
    }

    private func fingerprint(_ item: Unfingerprinted, into result: inout RepoPollResult) async {
        guard let fingerprinter else { return }
        do {
            guard let record = try await store.pr(item.ref.key), record.fingerprintedRevision != record.revision
            else { return }
            let change = try await fingerprinter.change(
                for: item.ref, host: item.host, baseRef: item.summary.baseRefName, headSha: item.summary.headOid
            )
            let fingerprint = change.fingerprint
            let baseline = record.lastReviewedFingerprint ?? record.lastSeenFingerprint
            // A change of mind about the same content (a rebase, or a revert to it) stays quiet.
            let changed = baseline != nil && fingerprint != baseline && fingerprint != record.diffFingerprint
            let revision = record.revision
            // Pushes to my own PR are taken to be mine.
            let events = changed && !item.isNewlyEligible && !record.isMine
                ? [PatrolEvent(.updated, summary: "The change was updated")] : []
            // The settle clock (Queue Autopilot) restarts when the content differs from what was last fingerprinted, or
            // when none has been fingerprinted yet. A rebase leaves the fingerprint as it was and so leaves the clock.
            let contentChanged = record.diffFingerprint != fingerprint || record.contentChangedAt == nil
            let at = now()
            try await store.modifyPR(item.ref.key, adding: events, at: at) {
                $0.diffFingerprint = fingerprint
                $0.diffSummary = change.summary
                $0.lastSeenFingerprint = fingerprint
                $0.fingerprintedRevision = revision
                if contentChanged { $0.contentChangedAt = at }
            }
            result.events += events.map { PolledEvent(pr: item.ref, title: item.summary.title, event: $0) }
        } catch {
            // The revision stays unrecorded, so the next poll tries again.
            let warning = "Couldn't compare #\(item.ref.number) with its earlier version: \(error.localizedDescription)"
            result.warning = warning
            if var repo = try? await store.repo(item.ref.repo.key) {
                repo.lastError = warning
                try? await store.save(repo)
            }
        }
    }

    /// Again whenever the head or the base branch moves. A failure is left for the next poll: fingerprinting reports
    /// trouble reaching the repository.
    private func checkBranch(_ item: Unfingerprinted) async {
        guard let branchChecker, let record = try? await store.pr(item.ref.key), record.state == .open,
              record.branchStatus?.describes(record) != true,
              let status = try? await branchChecker.branchStatus(
                  for: item.ref, host: item.host, baseRef: record.baseRef, baseSha: record.baseSha, headSha: record.headSha
              )
        else { return }
        _ = try? await store.modifyPR(item.ref.key) { $0.branchStatus = status }
    }

    private func process(
        ref: PRRef, summary: PullRequestSummary, eligibility: Eligibility, previous: PRRecord?,
        detail: PullRequestDetail?, viewer: String, host: GitHubHost, config: Config, previousPoll: Date?
    ) async throws -> [PatrolEvent] {
        var record = PRRecord(ref: ref, summary: summary, eligibility: eligibility)
        if let previous {
            record.detail = previous.detail
            record.diffFingerprint = previous.diffFingerprint
            record.diffSummary = previous.diffSummary
            record.lastSeenFingerprint = previous.lastSeenFingerprint
            record.lastReviewedFingerprint = previous.lastReviewedFingerprint
            record.lastReviewedSha = previous.lastReviewedSha
            record.fingerprintedRevision = previous.fingerprintedRevision
            record.branchStatus = previous.branchStatus
            // One carried over from before the settle clock existed starts it at the first poll that sees it.
            record.contentChangedAt = previous.contentChangedAt ?? (previous.diffFingerprint == nil ? nil : now())
        }

        var events: [PatrolEvent] = []
        let reopened = previous.map { $0.state != .open } ?? false
        // Opening or labelling your own PR is your doing, so it isn't news.
        if eligibility.isEligible, !eligibility.isMine, previous?.eligible != true || reopened {
            events.append(PatrolEvent(.newEligible, actor: summary.author, summary: "Ready for review"))
        }

        var tracked: [TrackedThread] = []
        var seen: Set<String> = []
        if let detail {
            let threads = try await store.threads(prKey: ref.key)
            let known = Dictionary(uniqueKeysWithValues: threads.map {
                ($0.threadId, TrackedThread(threadID: $0.threadId, origin: $0.origin, isResolved: $0.isResolved))
            })
            let output = EventDiffer.diff(.init(
                detail: detail, viewer: viewer, isMine: eligibility.isMine, isEligible: eligibility.isEligible,
                trackAllFeedback: config.ownPRs.trackAllFeedback, known: known,
                seen: try await store.seenItems(prKey: ref.key),
                baseline: previous?.detail == nil ? (previousPoll ?? .distantFuture) : nil,
                resolvedByPRPatrol: Set(threads.filter(\.resolvedByPRPatrol).map(\.threadId))
            ))
            record.detail = detail
            tracked = output.tracked
            seen = output.seen
            events += output.events
        }

        try await store.commit(pr: record, threads: tracked, seen: seen, events: events, at: now())
        // An answer waiting for a click is for a thread as it stood: resolved or answered since, it is closed.
        if let detail { await AnswerPlanner.settle(prKey: ref.key, detail: detail, viewer: viewer, state: store, at: now()) }
        return events
    }
}
