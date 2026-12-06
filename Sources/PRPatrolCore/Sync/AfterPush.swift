import Foundation

/// What happened to the quoted code of one of my earlier threads since the head I reviewed.
public struct ThreadChange: Equatable, Sendable, Identifiable {
    public enum State: Equatable, Sendable {
        /// The code the finding quoted is no longer in the file.
        case quoteChanged
        case untouched
        case fileRemoved
        /// Too large to look through.
        case notChecked
    }

    public var threadId: String
    public var path: String
    public var state: State

    public var id: String { threadId }

    public var label: String {
        switch state {
        case .quoteChanged: "quoted code changed"
        case .untouched: "untouched"
        case .fileRemoved: "file removed"
        case .notChecked: "not checked"
        }
    }
}

/// What a push did since I last reviewed: for a pull request "updated since review".
public struct PushSummary: Equatable, Sendable {
    public var reviewedSha: String
    public var currentSha: String
    /// Nil when the reviewed commit can no longer be found in the mirror, as after a force-push that predates pinning.
    public var changes: ChangedFiles?
    public var compare: URL?
    public var threads: [ThreadChange]
}

public struct AfterPush: Sendable {
    private let state: StateStore
    private let mirrors: MirrorManager

    public init(state: StateStore, mirrors: MirrorManager) {
        self.state = state
        self.mirrors = mirrors
    }

    /// Nil unless the pull request has a head different from the one last reviewed.
    public func summary(prKey: String) async throws -> PushSummary? {
        guard let pr = try await state.pr(prKey), let reviewed = pr.lastReviewedSha, reviewed != pr.headSha else { return nil }
        let changes = try? await mirrors.changedFiles(in: pr.ref.repo, from: reviewed, to: pr.headSha)
        return PushSummary(
            reviewedSha: reviewed, currentSha: pr.headSha, changes: changes ?? nil,
            compare: FindingLinks.compare(prURL: pr.url, from: reviewed, to: pr.headSha),
            threads: try await threadChanges(pr)
        )
    }

    /// For each of my own threads that is still open: whether the code it quoted is still there at the current head.
    func threadChanges(_ pr: PRRecord) async throws -> [ThreadChange] {
        let open = try await state.threads(prKey: pr.key).filter { $0.origin == .prpatrol && !$0.isResolved }
        let findings = try await state.findings(prKey: pr.key)
        var result: [ThreadChange] = []
        for thread in open {
            guard let finding = findings.first(where: { $0.threadId == thread.threadId }) else { continue }
            let lines: [String]?
            do {
                lines = try await mirrors.lines(of: finding.path, at: pr.headSha, in: pr.ref.repo)
            } catch {
                result.append(ThreadChange(threadId: thread.threadId, path: finding.path, state: .notChecked))
                continue
            }
            guard let lines else {
                result.append(ThreadChange(threadId: thread.threadId, path: finding.path, state: .fileRemoved))
                continue
            }
            let probe = ReviewFinding(id: "probe", path: finding.path, line: 1, quote: finding.quote, finding: "")
            // Findings arrive redacted, so the code they quote is compared the same way.
            let found = AnchorCorrector.locate(probe, in: lines.map(Redactor().redact), preferred: []) != nil
            result.append(ThreadChange(threadId: thread.threadId, path: finding.path, state: found ? .untouched : .quoteChanged))
        }
        return result
    }
}
