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
