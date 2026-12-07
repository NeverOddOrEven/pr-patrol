import AppKit
import PRPatrolCore
import SwiftUI

/// The actions behind the keyboard shortcuts (SPEC §11). Each does nothing when it doesn't apply.
extension AppModel {
    private var reviewable: PRRecord? {
        guard let pr = selectedOverview?.pr, pr.state == .open, !preparing.contains(pr.key),
              config.repositories.contains(where: { RepoRef($0).key == pr.repoKey })
        else { return nil }
        return pr
    }

    func reviewSelected() {
        guard runOptions == nil, let pr = reviewable else { return }
        showMainWindow?()
        review(pr.key)
    }

    /// - Parameter kind: What the sheet starts: a review, or a session on the branch.
    func showRunOptions(_ prKey: String? = nil, kind: SessionKind = .review) {
        guard let key = prKey ?? reviewable?.key else { return }
        showMainWindow?()
        runOptions = RunOptionsRequest(prKey: key, kind: kind)
    }

    /// The selected PR's terminal, or failing that the first one running.
    func jumpToTerminal() {
        if selectedPR == nil || terminals.byPR[selectedPR ?? ""] == nil && activeSession(selectedPR ?? "") == nil {
            if let key = terminals.running.first?.prKey ?? activeSessions.first?.prKey { selectedPR = key }
        }
        guard let key = selectedPR else { return }
        showPullRequests()
        showMainWindow?()
        detailTab = .terminal
        guard let terminal = terminals.byPR[key] else { return }
        Task {
            // The view joins the window on the next pass.
            try? await Task.sleep(for: .milliseconds(100))
            terminal.view.window?.makeFirstResponder(terminal.view)
        }
    }

    /// Posts only what is already on screen: the first press brings the findings up.
    func postSelected() {
        guard let key = selectedPR else { return }
        // Judged before the window is brought up: a closed or covered one showed nothing.
        let inView = NSApp.keyWindow?.identifier?.rawValue.hasPrefix("main") == true && detailTab == .findings
        showMainWindow?()
        Task {
            let runs = await runs(prKey: key)
            for run in runs.prefix(10) { await loadFindings(runID: run.id) }
            let run = runs.first { $0.id == shownRun } ?? runs.first { findings[$0.id]?.document != nil }
            guard let run else { return }
            guard inView, let preview = posts[run.id]?.preview else {
                detailTab = .findings
                if posts[run.id]?.preview == nil { loadPreview(run.id) }
                return
            }
            if preview.canPost, posts[run.id]?.isBusy != true { post(run.id) }
        }
    }

    func endSelectedSession() {
        guard let key = selectedPR, hasSession(key) else { return }
        showMainWindow?()
        endingSession = key
    }

    func moveSelection(by step: Int) {
        let keys = overviews(in: sidebar).map(\.id)
        guard !keys.isEmpty else { return }
        let current = selectedPR.flatMap { keys.firstIndex(of: $0) }
        let next = current.map { min(max($0 + step, 0), keys.count - 1) } ?? (step > 0 ? 0 : keys.count - 1)
        selectedPR = keys[next]
        markSeenAfterRest(keys[next])
    }
}

extension PostingPreview {
    /// Whether there is a review to send. Replies held back in pending mode need their own confirmation.
    var canPost: Bool {
        !plan.isEmpty && (postMode != .pending || plan.review != nil)
    }
}

struct ReviewCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandMenu("Review") {
            Button("Refresh") { model.refresh() }
                .keyboardShortcut("r")
            Divider()
            Button("Review Selected") { model.reviewSelected() }
                .keyboardShortcut(.return)
            Button("Review with Options…") { model.showRunOptions() }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
            Button("Jump to Terminal") { model.jumpToTerminal() }
                .keyboardShortcut("t")
            Button("Post Findings") { model.postSelected() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Divider()
            Button("End Session…") { model.endSelectedSession() }
                .keyboardShortcut(".")
            Divider()
            Button("Open on GitHub") { model.openSelectedOnGitHub() }
                .keyboardShortcut("o")
            Button("Next Unseen") { model.selectNextUnseen() }
                .keyboardShortcut("j")
            Divider()
            ForEach(Array(DetailTab.allCases.enumerated()), id: \.element) { index, tab in
                Button("Show \(tab.rawValue)") { model.detailTab = tab }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
            }
        }
    }
}
