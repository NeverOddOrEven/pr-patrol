import Foundation

/// Held reviews that post on their own (SPEC §8.1): after each poll, the rows whose reason can pass are looked at again.
/// Everything it needs is in the rows (`retryUntil`, `lastTriedAt`), so a restart loses nothing.
///
/// - A review held for the user's pending review posts once that review is gone. If the branch moved meanwhile it
///   becomes `headMoved`, and if anyone has approved the pull request at this content it becomes `approvedSince`: both
///   wait for a click.
/// - A review held for a failure that can pass is tried again after each poll until `retryUntil`.
/// - Every other reason waits for a click, always.
public actor HeldReviewRetries {
    public struct Report: Equatable, Sendable {
        /// Rows that were posted.
        public var posted: [HeldPostRecord] = []
        /// Rows that now wait for a click where they didn't before, each with its new reason.
        public var nowWaiting: [HeldPostRecord] = []
    }

    private let state: StateStore
    private let heldPosts: HeldPosts
    private let posting: PostingService
    private let now: @Sendable () -> Date

    public init(state: StateStore, heldPosts: HeldPosts, posting: PostingService, now: @escaping @Sendable () -> Date = { Date() }) {
        self.state = state
        self.heldPosts = heldPosts
        self.posting = posting
        self.now = now
    }

    /// Looks again at the rows of the repositories just polled, or of every repository.
    @discardableResult
    public func afterPoll(repoKeys: Set<String>? = nil) async -> Report {
        var report = Report()
        let rows = ((try? await state.heldPosts(status: .waiting)) ?? []).filter { $0.kind == .review && $0.retryUntil != nil }
        for var row in rows {
            guard let id = row.id, let pr = try? await state.pr(row.prKey), pr.state == .open,
                  repoKeys?.contains(pr.repoKey) ?? true else { continue }
            let at = now()
            if let until = row.retryUntil, until <= at {
                row.retryUntil = nil
                row.detail = [row.detail, "Stopped trying again after 24 hours."].compactMap { $0 }.joined(separator: " ")
                try? await state.update(row)
                report.nowWaiting.append(row)
                continue
            }
            if row.reason == .pendingReview {
                if await posting.hasPendingReview(prKey: row.prKey) { continue }
                // The review is gone. The branch or an approval may have made the findings stale meanwhile.
                if pr.headSha != row.headSha {
                    await wait(&row, as: .headMoved, &report)
                    continue
                }
                if Autopilot.isApproved(pr) {
                    await wait(&row, as: .approvedSince, &report)
                    continue
                }
            } else if row.reason != .postFailed {
                continue
            }
            do {
                try await heldPosts.retry(id: id)
                report.posted.append(row)
            } catch {
                // The post kept the row's reason up to date. One that no longer posts on its own is now for the user.
                if let after = try? await state.heldPost(id: id), after.status == .waiting, after.retryUntil == nil {
                    report.nowWaiting.append(after)
                }
            }
        }
        return report
    }

    private func wait(_ row: inout HeldPostRecord, as reason: HeldPostReason, _ report: inout Report) async {
        row.reason = reason
        row.retryUntil = nil
        row.lastTriedAt = now()
        try? await state.update(row)
        report.nowWaiting.append(row)
    }
}
