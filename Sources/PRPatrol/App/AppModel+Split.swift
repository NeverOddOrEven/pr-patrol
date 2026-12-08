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
        guard let splitter = services?.splitter else { return }
        let number = overviews.first { $0.id == session.prKey }?.pr.number ?? 0
        Task {
            do {
                let ending = try await splitter.ended(prKey: session.prKey, startHead: session.startHeads[session.prKey])
                if case .ready(let result) = ending {
                    splitReady = result
                    sessionNotice = "The split of #\(number) is ready to create: \(result.parts.count) parts."
                        + (result.warnings.isEmpty ? "" : " " + result.warnings.joined(separator: " "))
                } else {
                    sessionNotice = ending.notice(number: number)
                }
            } catch {
                await fail("Couldn't check what the Split into Stack session made: \(error.localizedDescription)")
            }
        }
    }
}
