import Foundation
import PRPatrolCore

extension AppModel {
    /// Loads a run's brief and the items opened in it, unless they are known already.
    func loadBrief(runID: String) async {
        if briefs[runID] == nil, let snapshot = await services?.runs.brief(runID: runID) {
            briefs[runID] = snapshot
        }
        if briefSeen[runID] == nil, let seen = try? await services?.state.briefItemsSeen(runID: runID) {
            briefSeen[runID] = seen
        }
    }

    func markBriefSeen(runID: String, itemID: String) {
        guard briefSeen[runID]?.contains(itemID) != true else { return }
        briefSeen[runID, default: []].insert(itemID)
        Task { try? await services?.state.markBriefItemSeen(runID: runID, itemID: itemID, at: Date()) }
    }

    func briefDiff(_ run: RunRecord) async -> UnifiedDiff? {
        guard let directory = runDirectory(run) else { return nil }
        return await Task.detached { RunArtifacts(directory).diff }.value
    }

    /// What Approve's tooltip adds from the brief of the pull request's current content.
    func notYetLookedAt(_ overview: PROverview) -> String? {
        guard let run = BriefStanding(overview).current, let document = briefs[run.id]?.document else { return nil }
        return BriefStanding.notYetLookedAt(document, seen: briefSeen[run.id] ?? [])
    }
}
