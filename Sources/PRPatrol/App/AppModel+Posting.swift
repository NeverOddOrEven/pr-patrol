import AppKit
import UniformTypeIdentifiers
import PRPatrolCore

/// Where posting a run's findings stands.
struct PostingState {
    var preview: PostingPreview?
    var triage = Triage()
    var isBusy = false
    /// What happened last, or why nothing did.
    var note: String?
    var showingPayload = false
    /// Whether choices saved earlier have been read in.
    var triageLoaded = false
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
            let automatic = (try? await services.state.run(snapshot.runID))?.trigger.isAutomatic == true
            switch await posting.automatic(snapshot) {
            case .posted(let result):
                await logger.log(.info, "\(snapshot.runID): \(result.summary)")
                await self?.settled(
                    snapshot.runID, prKey: snapshot.prKey, note: ([result.summary] + result.warnings).joined(separator: "\n")
                )
                if automatic {
                    await self?.announceAutopilot(PatrolEvent(.autopilotPosted, summary: result.summary), prKey: snapshot.prKey)
                }
                // Replies that didn't go wait in Ready to Post.
                if result.unsentReplies > 0, let waiting = (try? await services.state.waitingReview(runID: snapshot.runID)) ?? nil {
                    await self?.loadHeldPosts()
                    if automatic {
                        await self?.announceAutopilot(PatrolEvent(.autopilotHeld, summary: waiting.label), prKey: snapshot.prKey)
                    }
                }
            case .held(let reason):
                await self?.outcome(reason, runID: snapshot.runID)
                // Only a post that went to Ready to Post is news; a run in triage mode was never going to post.
                let waiting = (try? await services.state.waitingReview(runID: snapshot.runID)) ?? nil
                if let waiting {
                    await self?.loadHeldPosts()
                    if automatic {
                        await self?.announceAutopilot(PatrolEvent(.autopilotHeld, summary: waiting.label), prKey: snapshot.prKey)
                    }
                }
            }
            // Counters and concessions always wait for a click, whatever happened to the rest.
            let answers = ((try? await services.state.heldPosts(prKey: snapshot.prKey, kind: .reply)) ?? [])
                .filter { $0.runId == snapshot.runID && $0.status == .waiting }
            if !answers.isEmpty {
                await self?.loadHeldPosts()
                if automatic {
                    let summary = answers.count == 1 ? "An answer to a reply waits for you." : "\(answers.count) answers to replies wait for you."
                    await self?.announceAutopilot(PatrolEvent(.autopilotHeld, summary: summary), prKey: snapshot.prKey)
                }
            }
        }
    }

    private func note(_ text: String, runID: String) {
        posts[runID, default: PostingState()].note = text
    }

    /// What happened to a post, or why none happened: shown now and kept, so that after a restart the run doesn't
    /// say "Findings waiting" with no reason. Feedback on a click of another kind stays in `note`.
    private func outcome(_ text: String, runID: String) {
        note(text, runID: runID)
        Task { try? await services?.state.notePosting(runID: runID, text, at: Date()) }
    }

    func dismissBanner(_ runID: String, findings document: FindingsDocument) {
        let digest = document.digest
        dismissedFindingsBanners[runID] = digest
        Task { try? await services?.state.dismissBanner(runID: runID, digest: digest) }
    }

    func isBannerDismissed(_ runID: String, findings document: FindingsDocument) -> Bool {
        dismissedFindingsBanners[runID] == document.digest
    }

    /// Reads back what was kept about a run's posting when it is first shown after a restart.
    func restoreKept(runID: String) async {
        guard let run = try? await services?.state.run(runID) else { return }
        if posts[runID]?.note == nil, let note = run.postNote {
            posts[runID, default: PostingState()].note = note
        }
        if dismissedFindingsBanners[runID] == nil, let digest = run.bannerDismissed {
            dismissedFindingsBanners[runID] = digest
        }
    }

    /// After posting, which changed the pull request on GitHub.
    /// Finds what a quit or crash left of a post, from GitHub's own copy, and says so. Nothing is sent.
    func recoverPosts() async {
        guard let services else { return }
        let found = await services.posting.recoverInterruptedPosts()
        await recoverAnswers(services)
        guard !found.isEmpty else { return }
        for item in found {
            await services.logger.log(.warning, "\(item.runID): \(item.note)")
            posts[item.runID, default: PostingState()].note = item.note
            interruptedPosts.insert(item.runID)
        }
        runsRevision += 1
        await reload()
        for item in found where posts[item.runID]?.preview != nil { loadPreview(item.runID) }
    }

    /// After the run journal: a held answer's post was cut short the same way, and nothing is sent either way. Then the
    /// answers a kill kept from being made are made from their runs' findings.
    private func recoverAnswers(_ services: Services) async {
        for (item, note) in await services.heldPosts.recoverInterrupted() {
            await services.logger.log(.warning, "\(item.prKey): \(note)")
            heldNotice = note
        }
        let made = await AnswerPlanner.sweepAll(state: services.state, paths: services.paths, at: Date())
        if made > 0 { await services.logger.log(.info, "Made \(made) held answers from earlier reviews.") }
        let fixed = await PostFixAnswers.sweepAll(state: services.state, paths: services.paths, at: Date())
        if fixed > 0 { await services.logger.log(.info, "Made \(fixed) held answers from earlier fix sessions.") }
        await loadHeldPosts()
    }

    private func settled(_ runID: String, prKey: String, note text: String) async {
        interruptedPosts.remove(runID)
        outcome(text, runID: runID)
        runsRevision += 1
        await reload()
        loadPreview(runID)
        syncAfterChange([prKey])
    }

    func loadPreview(_ runID: String) {
        guard let posting = services?.posting else { return }
        Task {
            do {
                // What was chosen before a quit is picked up the first time a run is shown.
                let triage: Triage
                if let held = posts[runID]?.triage, posts[runID]?.triageLoaded == true {
                    triage = held
                } else {
                    triage = (try? await services?.state.triage(runID: runID)) ?? posts[runID]?.triage ?? Triage()
                }
                let preview = try await posting.preview(runID: runID, triage: triage)
                var state = posts[runID, default: PostingState()]
                state.triage = triage.current(for: preview.input.document)
                state.triageLoaded = true
                state.preview = preview.triaged(state.triage)
                posts[runID] = state
                await loadDismissals(prKey: preview.prKey)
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
        // Saved as it is made, so quitting loses nothing.
        let saved = state.triage
        Task { try? await services?.state.saveTriage(saved, runID: runID, at: Date()) }
    }

    func loadDismissals(prKey: String) async {
        dismissals[prKey] = (try? await services?.state.activeDismissals(prKey: prKey)) ?? []
    }

    /// Says these findings aren't to be raised again on this pull request. Nothing is sent to GitHub.
    func dismiss(_ runID: String, findings planned: [PlannedFinding], reason: String?) {
        guard let posting = services?.posting, let prKey = findings[runID]?.prKey ?? posts[runID]?.preview?.prKey else { return }
        Task {
            do {
                try await posting.dismiss(planned, runID: runID, reason: reason)
                await loadDismissals(prKey: prKey)
                loadPreview(runID)
                note("Dismissed. It won't be raised again on this pull request unless the code it quotes changes.", runID: runID)
            } catch {
                note(error.localizedDescription, runID: runID)
            }
        }
    }

    func undoDismissal(_ runID: String, id: Int64) {
        guard let posting = services?.posting, let prKey = posts[runID]?.preview?.prKey else { return }
        Task {
            try? await posting.undoDismissal(id: id)
            await loadDismissals(prKey: prKey)
            loadPreview(runID)
        }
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
                await settled(runID, prKey: preview.prKey, note: ([result.summary] + result.warnings).joined(separator: "\n"))
            } catch PostingError.headMoved(let current) {
                outcome(PostingError.headMoved(current: current).localizedDescription, runID: runID)
                movedHead = MovedHead(runID: runID, prKey: preview.prKey, current: current)
            } catch {
                outcome(error.localizedDescription, runID: runID)
                if error as? PostingError == .changed { loadPreview(runID) }
            }
        }
    }

    /// Closes a run whose findings aren't to be posted. Nothing is sent, and the PR counts as reviewed.
    func closeWithoutPosting(_ runID: String, dismissing: Bool = false) {
        guard let posting = services?.posting, posts[runID]?.isBusy != true else { return }
        Task {
            do {
                if dismissing { try await posting.dismissAll(runID: runID, reason: nil) }
                try await posting.closeWithoutPosting(runID: runID)
                interruptedPosts.remove(runID)
                outcome(
                    dismissing
                        ? "Closed without posting, and these findings won't be raised again unless the code they quote changes."
                        : "Closed without posting. The pull request counts as reviewed.",
                    runID: runID
                )
                runsRevision += 1
                await reload()
            } catch {
                note(error.localizedDescription, runID: runID)
            }
        }
    }

    /// The finding's file in the worktree, if the worktree is still there and the path leads to a file inside it.
    func editorFile(path: String, pr: PRRecord) -> URL? {
        FindingLinks.worktreeFile(path: path, worktree: paths.worktree(for: pr.ref))
    }

    func openInEditor(path: String, pr: PRRecord, runID: String) {
        guard let file = editorFile(path: path, pr: pr) else {
            note("That file isn't in the worktree any more.", runID: runID)
            return
        }
        let plainText = NSWorkspace.shared.urlForApplication(toOpen: .plainText)
        switch FindingLinks.editor(named: config.review.editorApp, plainText: plainText) {
        case .application(let app):
            NSWorkspace.shared.open([file], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        case .reveal:
            reveal(file)
        case .missing(let name):
            note("Couldn't find the editor \"\(name)\" set in review.editorApp.", runID: runID)
        }
    }

    func openOnGitHub(_ finding: ReviewFinding, line: Int, pr: PRRecord, sha: String) {
        guard let url = FindingLinks.github(prURL: pr.url, path: finding.path, line: line, sha: sha) else { return }
        openWeb(url.absoluteString)
    }

    func findingRecords(runID: String) async -> [FindingRecord] {
        (try? await services?.state.findings(runID: runID)) ?? []
    }
}
