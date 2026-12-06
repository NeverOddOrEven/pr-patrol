import AppKit
import PRPatrolCore

/// Where posting a run's findings stands.
struct PostingState {
    var preview: PostingPreview?
    var triage = Triage()
    var isBusy = false
    /// What happened last, or why nothing did.
    var note: String?
    var showingPayload = false
}

struct MovedHead: Identifiable {
    var runID: String
    var prKey: String
    var current: String
    var id: String { runID }
}

extension AppModel {
    func postAutomatically(_ services: Services) async {
        let posting = services.posting
        let logger = services.logger
        await services.runs.onFindings { [weak self] snapshot in
            switch await posting.automatic(snapshot) {
            case .posted(let result):
                await logger.log(.info, "\(snapshot.runID): \(result.summary)")
                await self?.settled(snapshot.runID, note: ([result.summary] + result.warnings).joined(separator: "\n"))
            case .held(let reason):
                await self?.note(reason, runID: snapshot.runID)
            }
        }
    }

    private func note(_ text: String, runID: String) {
        posts[runID, default: PostingState()].note = text
    }

    private func settled(_ runID: String, note text: String) async {
        note(text, runID: runID)
        runsRevision += 1
        await reload()
        loadPreview(runID)
    }

    func loadPreview(_ runID: String) {
        guard let posting = services?.posting else { return }
        let triage = posts[runID]?.triage ?? Triage()
        Task {
            do {
                let preview = try await posting.preview(runID: runID, triage: triage)
                var state = posts[runID, default: PostingState()]
                state.triage = state.triage.current(for: preview.input.document)
                state.preview = preview.triaged(state.triage)
                posts[runID] = state
            } catch {
                posts[runID, default: PostingState()].preview = nil
                note("Couldn't prepare a preview: \(error.localizedDescription)", runID: runID)
            }
        }
    }

    /// For a choice about a finding, which may have been rewritten since the preview was made.
    func triage(_ runID: String, about shown: ReviewFinding, _ change: (inout Triage) -> Void) {
        triage(runID) { $0.choose(about: shown, change) }
        if findings[runID]?.document?.findings.contains(shown) == false {
            note("That finding was rewritten in the meantime, so the choice wasn't applied to it.", runID: runID)
        }
    }

    func triage(_ runID: String, _ change: (inout Triage) -> Void) {
        var state = posts[runID, default: PostingState()]
        change(&state.triage)
        state.preview = state.preview?.triaged(state.triage)
        posts[runID] = state
    }

    func showFindings(_ runID: String, preview: Bool = false) {
        detailTab = .findings
        shownRun = runID
        if preview { posts[runID, default: PostingState()].showingPayload = true }
    }

    /// Sends what the preview shows. In pending mode the replies wait, being visible at once.
    func post(_ runID: String, allowMovedHead: Bool = false) {
        guard let preview = posts[runID]?.preview else { return }
        send(runID, preview: preview, options: PostingOptions(
            triage: posts[runID]?.triage ?? Triage(), allowMovedHead: allowMovedHead,
            sendReplies: preview.postMode != .pending, expected: preview.plan
        ))
    }

    /// For replies held back in pending mode, once confirmed.
    func sendReplies(_ runID: String) {
        guard let preview = posts[runID]?.preview else { return }
        send(runID, preview: preview, options: PostingOptions(
            triage: posts[runID]?.triage ?? Triage(), allowMovedHead: true, sendReview: false, expected: preview.plan
        ))
    }

    private func send(_ runID: String, preview: PostingPreview, options: PostingOptions) {
        guard let posting = services?.posting, posts[runID]?.isBusy != true else { return }
        posts[runID, default: PostingState()].isBusy = true
        posts[runID]?.note = "Posting…"
        Task {
            defer { posts[runID]?.isBusy = false }
            do {
                let result = try await posting.post(runID: runID, options: options)
                await services?.logger.log(.info, "\(runID): \(result.summary)")
                await settled(runID, note: ([result.summary] + result.warnings).joined(separator: "\n"))
            } catch PostingError.headMoved(let current) {
                note(PostingError.headMoved(current: current).localizedDescription, runID: runID)
                movedHead = MovedHead(runID: runID, prKey: preview.prKey, current: current)
            } catch {
                note(error.localizedDescription, runID: runID)
                if error as? PostingError == .changed { loadPreview(runID) }
            }
        }
    }

    /// Closes a run whose findings aren't to be posted. Nothing is sent, and the PR counts as reviewed.
    func closeWithoutPosting(_ runID: String) {
        guard let posting = services?.posting, posts[runID]?.isBusy != true else { return }
        Task {
            do {
                try await posting.closeWithoutPosting(runID: runID)
                note("Closed without posting. The pull request counts as reviewed.", runID: runID)
                runsRevision += 1
                await reload()
            } catch {
                note(error.localizedDescription, runID: runID)
            }
        }
    }

    func findingRecords(runID: String) async -> [FindingRecord] {
        (try? await services?.state.findings(runID: runID)) ?? []
    }
}
