import Foundation
import PRPatrolCore

extension AppModel {
    /// Why Split into Stack can't start on the pull request, or nil.
    func splitUnavailable(_ prKey: String) async -> String? {
        guard let services else { return "PR Patrol isn't ready." }
        return await services.splitter.unavailable(prKey: prKey, hasSession: activeSession(prKey) != nil)
    }

    /// Checks what a Split into Stack session left on GitHub, and offers the pull requests to create.
    func splitEnded(_ session: SessionInfo) {
        Task { await openCreateStack(session.prKey, startHead: session.startHeads[session.prKey]) }
    }

    /// Opens the Create Stack sheet for what the pull request's split session left, or says why there is none.
    func openCreateStack(_ prKey: String, startHead: String? = nil) async {
        guard let splitter = services?.splitter else { return }
        let number = overviews.first { $0.id == prKey }?.pr.number ?? 0
        do {
            let ending = try await splitter.ended(prKey: prKey, startHead: startHead)
            if case .ready(let result) = ending {
                showMainWindow?()
                splitReady = result
            } else {
                sessionNotice = ending.notice(number: number)
            }
        } catch {
            await fail("Couldn't check what the Split into Stack session made: \(error.localizedDescription)")
        }
        await loadSplitPending(prKey)
    }

    /// The split checked against GitHub again, or nil with the reason said.
    func checkSplit(_ prKey: String) async -> SplitResult? {
        guard let splitter = services?.splitter else { return nil }
        do {
            let ending = try await splitter.ended(prKey: prKey)
            if case .ready(let result) = ending { return result }
            let number = overviews.first { $0.id == prKey }?.pr.number ?? 0
            await fail(ending.notice(number: number) ?? "There is nothing to create.")
        } catch {
            await fail("Couldn't check the split: \(error.localizedDescription)")
        }
        return nil
    }

    /// Creates what is left of the stack, and polls so it forms in the list.
    func createStack(_ result: SplitResult) async -> (SplitResult, String?) {
        guard let splitter = services?.splitter else { return (result, "PR Patrol isn't ready.") }
        let (updated, failure) = await splitter.create(result)
        if failure == nil {
            let created = updated.parts.compactMap { updated.created[$0.branch] }
            sessionNotice = "Created \(CommentRenderer.list(created)) and updated #\(updated.number)."
        }
        syncAfterChange([result.prKey])
        await loadSplitPending(result.prKey)
        return (updated, failure)
    }

    func loadSplitPending(_ prKey: String) async {
        let pending = await services?.splitter.pending(prKey: prKey) ?? false
        if splitPending[prKey] != pending { splitPending[prKey] = pending }
    }
}
