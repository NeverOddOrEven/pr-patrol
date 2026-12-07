import PRPatrolCore
import SwiftUI

/// Click reviews with the repository's defaults, ⌥-click opens Run Options, and the menu picks a harness or a mode.
struct ReviewButton: View {
    @Environment(AppModel.self) private var model
    let pr: PRRecord

    var body: some View {
        let repository = model.config.repositories.first { RepoRef($0).key == pr.repoKey }
        let harnesses = model.library.entries.compactMap(\.harness).filter {
            repository?.harnesses.isEmpty != false || repository?.harnesses.contains($0.id) == true
        }
        let defaultID = repository.map(model.config.defaultHarness(for:))
        let defaultName = harnesses.first { $0.id == defaultID }?.name ?? defaultID ?? "the default harness"
        Menu("Review") {
            Section("Harness") {
                ForEach(harnesses, id: \.id) { harness in
                    Button(harness.id == defaultID ? "\(harness.name) (Default)" : harness.name) {
                        model.review(pr.key, harness: harness.id)
                    }
                }
            }
            Section("With the default harness") {
                Button("Interactive") { model.review(pr.key, overrides: SettingsOverride(mode: .interactive)) }
                Button("Headless") { model.review(pr.key, overrides: SettingsOverride(mode: .headless)) }
            }
            Button("Run Options…") { model.showRunOptions(pr.key) }
        } primaryAction: {
            if NSEvent.modifierFlags.contains(.option) {
                model.showRunOptions(pr.key)
            } else {
                model.review(pr.key)
            }
        }
        .fixedSize()
        .help("Review with \(defaultName). Option-click to choose the harness, tool, and model first.")
        .disabled(pr.state != .open || repository == nil || model.preparing.contains(pr.key))
    }
}

/// Opens a session that grills the user about the PR's open review feedback, then fixes it.
struct FixFeedbackButton: View {
    @Environment(AppModel.self) private var model
    let pr: PRRecord

    var body: some View {
        let open = FeedbackContext.openFeedback(in: pr.detail)
        // A poll reads the discussion only of pull requests that are eligible or have tracked threads. For the rest
        // the count is missing or old, and the session asks GitHub when it starts.
        let unknown = open == 0 && (pr.detail == nil || !pr.eligible)
        let comments = open > 0 ? "the \(open) open review comments" : "its open review comments"
        Button(open > 0 ? "Fix Feedback (\(open))" : "Fix Feedback", systemImage: "wrench.and.screwdriver") {
            if NSEvent.modifierFlags.contains(.option) {
                model.showRunOptions(pr.key, kind: .fix)
            } else {
                model.fixFeedback(pr.key)
            }
        }
        .help(open > 0 || unknown
            ? "Open a session that asks you about \(comments) until nothing is unclear, then fixes them "
                + "on the pull request's branch: folded into your own commits, on top of anyone else's. It pushes once you agree. "
                + "Option-click to choose the tool and model first."
            : "There's no open review feedback on this pull request.")
        .disabled(
            open == 0 && !unknown || pr.state != .open || model.repository(for: pr) == nil || model.preparing.contains(pr.key)
        )
    }
}

/// Opens the agent on the PR's branch with no task, for the user to direct.
struct OpenSessionButton: View {
    @Environment(AppModel.self) private var model
    let pr: PRRecord

    var body: some View {
        Button("Open Session", systemImage: "terminal") {
            if NSEvent.modifierFlags.contains(.option) {
                model.showRunOptions(pr.key, kind: .blank)
            } else {
                model.openSession(pr.key)
            }
        }
        .help("Open the agent on this pull request's branch with no task, for you to direct: to rebase it onto "
            + "\(pr.baseRef), for one. It can commit, and pushes to the pull request's branch when you say so. "
            + "Option-click to choose the tool and model first.")
            .disabled(pr.state != .open || model.repository(for: pr) == nil || model.preparing.contains(pr.key))
    }
}

/// Shown when the branch lacks commits from its base: red when bringing them in would conflict.
struct BranchStatusBadge: View {
    let pr: PRRecord

    var body: some View {
        if let status = pr.branchStatus, status.describes(pr), status.needsRebase {
            let help = status.summary(base: pr.baseRef) + ". Open Session to rebase it."
            if status.hasConflicts {
                Label("Conflicts", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .help(help)
            } else {
                Label("\(status.behind) behind", systemImage: "arrow.trianglehead.branch")
                    .foregroundStyle(.orange)
                    .help(help)
            }
        }
    }
}

/// The "findings ready" banner on a session.
struct FindingsBanner: View {
    @Environment(AppModel.self) private var model
    let snapshot: FindingsSnapshot

    var body: some View {
        if let document = snapshot.document {
            if model.dismissedFindingsBanners[snapshot.runID] != document {
                let state = model.posts[snapshot.runID]
                Banner(symbol: "checkmark.seal.fill", tint: .orange) {
                    Text(title(document)).bold()
                    if let note = state?.note { Text(note).font(.callout).textSelection(.enabled) }
                } actions: {
                    Button("Preview") { model.showFindings(snapshot.runID, preview: true) }
                    Button("Nothing to Post") { model.closingWithoutPosting = snapshot.runID }
                        .disabled(state?.isBusy == true)
                        .help("Close these findings without sending anything. The pull request counts as reviewed.")
                    Button("Post") { model.post(snapshot.runID) }
                        .disabled(!canPost(state))
                    Button("Dismiss") { model.dismissedFindingsBanners[snapshot.runID] = document }
                        .help("Hide this notice. The findings stay in the Findings tab.")
                }
            }
        } else if let problem = snapshot.problem {
            Banner(symbol: "exclamationmark.triangle.fill", tint: .yellow) {
                Text("findings.json can't be used yet.").bold()
                Text(problem).font(.callout).textSelection(.enabled)
            } actions: {
                Button("Ask the Agent to Fix It…") { model.askToFix(snapshot) }
                    .help("Shows exactly what would be sent to the agent. Nothing is typed until you confirm.")
            }
        }
    }

    /// Triage and held replies are dealt with in the Findings tab.
    private func canPost(_ state: PostingState?) -> Bool {
        guard let state, let preview = state.preview, !state.isBusy else { return false }
        return preview.postMode != .triage && preview.canPost
    }

    private func title(_ document: FindingsDocument) -> String {
        guard let plan = model.posts[snapshot.runID]?.preview?.plan else {
            let fixed = document.resolutions.count { $0.status == .fixed }
            return "Findings ready: \(document.findings.count) found · \(fixed) fixed"
        }
        return "Findings ready: \(plan.inlineCount) inline · \(plan.bodyCount) in body · \(plan.replies.count) fixed"
    }
}
