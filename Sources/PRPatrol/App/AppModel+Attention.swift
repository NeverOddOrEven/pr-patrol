import PRPatrolCore
import SwiftUI

extension AppModel {
    func attention(_ overview: PROverview) -> Attention {
        Attention.of(overview, now: Date())
    }

    /// Changes a pull request's preferences and shows the result at once.
    private func prefer(_ prKey: String, _ change: @escaping @Sendable (inout PRPreferences) -> Void) {
        Task {
            try? await services?.state.updatePreferences(prKey: prKey, change)
            await reload()
        }
    }

    func snooze(_ overview: PROverview, _ kind: SnoozeKind) {
        let head = overview.pr.headSha
        let until = Snooze.tomorrow(from: Date())
        prefer(overview.id) {
            $0.snoozeSha = kind == .untilNextPush ? head : nil
            $0.snoozeUntil = kind == .untilTomorrow ? until : nil
        }
    }

    func clearSnooze(_ prKey: String) {
        prefer(prKey) {
            $0.snoozeSha = nil
            $0.snoozeUntil = nil
        }
    }

    func togglePinned(_ overview: PROverview) {
        let value = !overview.preferences.pinned
        prefer(overview.id) { $0.pinned = value }
    }

    func toggleMuted(_ overview: PROverview) {
        let value = !overview.preferences.muted
        prefer(overview.id) { $0.muted = value }
    }

    func isRepositoryMuted(_ repoKey: String) -> Bool {
        config.repositories.first { RepoRef($0).key == repoKey }?.muted == true
    }

    func toggleRepositoryMuted(_ repoKey: String) {
        update { config in
            guard let index = config.repositories.firstIndex(where: { RepoRef($0).key == repoKey }) else { return }
            config.repositories[index].muted.toggle()
        }
    }

    /// What neither the badge nor a notification should mention.
    var mutedKeys: Set<String> {
        Set(overviews.filter(\.preferences.muted).map(\.id) + config.repositories.filter(\.muted).map { RepoRef($0).key })
    }

    func markUnseen(_ prKey: String) {
        Task {
            if (try? await services?.state.markLatestUnseen(prKey: prKey)) == false {
                await fail("There is no activity on that pull request to mark unseen.")
            }
            await reload()
        }
    }

    /// Selecting by keyboard counts as reading only once the selection rests: passing through a row doesn't.
    func markSeenAfterRest(_ prKey: String) {
        restTask?.cancel()
        restTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, selectedPR == prKey else { return }
            markSeen(prKey)
        }
    }

    func selectNextUnseen() {
        let keys = overviews(in: sidebar).filter { !$0.unseen.isEmpty }.map(\.id)
        guard !keys.isEmpty else { return }
        let current = selectedPR.flatMap { keys.firstIndex(of: $0) }
        selectedPR = keys[current.map { ($0 + 1) % keys.count } ?? 0]
        markSeenAfterRest(selectedPR ?? "")
    }

    func openSelectedOnGitHub() {
        if let pr = selectedOverview?.pr { openWeb(pr.url) }
    }
}

extension AppModel {
    /// What a push did since the last review, for the Overview. Nil unless the pull request has moved on.
    func pushSummary(prKey: String) async -> PushSummary? {
        try? await services?.afterPush.summary(prKey: prKey)
    }

    /// Starts a review that only checks whether earlier findings were fixed. It goes through the normal run path.
    func recheck(_ prKey: String) {
        do {
            try HarnessStore(paths: paths).ensureRecheck()
        } catch {
            Task { await fail("Couldn't prepare the re-check harness: \(error.localizedDescription)") }
            return
        }
        library.reload()
        review(prKey, harness: HarnessTemplate.recheckID)
    }
}

extension AppModel {
    func previewReply(prKey: String, threadID: String, text: String) async throws -> PostingService.ThreadReplyPreview {
        guard let posting = services?.posting else { throw PostingError.unavailable("PR Patrol is still starting.") }
        return try await posting.replyPreview(prKey: prKey, threadID: threadID, text: text)
    }

    /// Only a prepared reply can be sent, so what was shown is what goes.
    func sendReply(_ reply: PostingService.ThreadReplyPreview) async throws {
        guard let posting = services?.posting else { return }
        try await posting.send(reply)
        syncAfterChange([reply.prKey])
    }

    func resolveThread(prKey: String, threadID: String) {
        guard let posting = services?.posting, resolvingThreads.insert(threadID).inserted else { return }
        Task {
            defer { resolvingThreads.remove(threadID) }
            do {
                try await posting.resolve(prKey: prKey, threadID: threadID)
                await reload()
                syncAfterChange([prKey])
            } catch {
                await fail("Couldn't resolve the thread: \(error.localizedDescription)")
            }
        }
    }

    /// Approves the PR on GitHub with the gh CLI, as the user. Called once they have confirmed.
    func approve(_ prKey: String) {
        guard let services, let pr = overviews.first(where: { $0.id == prKey })?.pr,
              let host = config.github.hosts.first(where: { $0.host.caseInsensitiveCompare(pr.host) == .orderedSame }),
              approvalsInFlight.insert(prKey).inserted
        else { return }
        Task {
            defer { approvalsInFlight.remove(prKey) }
            do {
                try await services.approver.approve(pr.ref, host: host)
                // The approval is read back from GitHub, which is what takes the pull request off Ready to Approve.
                syncAfterChange([prKey])
            } catch {
                await fail("Couldn't approve \(pr.repo)#\(pr.number): \(error.localizedDescription)")
            }
        }
    }
}
