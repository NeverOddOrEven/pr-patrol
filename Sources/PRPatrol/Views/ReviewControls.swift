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

/// Opens the session that carries out the brief's proposed split of the user's own pull request (SPEC §7.5).
struct SplitIntoStackButton: View {
    @Environment(AppModel.self) private var model
    let pr: PRRecord
    let briefRun: String
    @State private var unavailable: String?
    @State private var checked = false

    var body: some View {
        let hasSession = model.activeSession(pr.key) != nil
        VStack(alignment: .leading, spacing: 4) {
            Button("Split into Stack…", systemImage: "square.stack.3d.up") {
                if NSEvent.modifierFlags.contains(.option) {
                    model.showRunOptions(pr.key, kind: .split)
                } else {
                    model.startOnBranch(pr.key, kind: .split)
                }
            }
            .help(unavailable ?? "Open a session that asks you about the split until it is agreed, then builds the stack and "
                + "pushes its branches once you agree. You create the pull requests afterwards, from a sheet that shows them first. "
                + "Option-click to choose the tool and model first.")
            .disabled(!checked || unavailable != nil || model.preparing.contains(pr.key))
            if let unavailable { Text(unavailable).font(.caption).foregroundStyle(.secondary) }
        }
        // Asks GitHub whether the branch names are free, so only when something that decides it changes.
        .task(id: "\(pr.headSha) \(briefRun) \(hasSession) \(pr.state)") {
            unavailable = await model.splitUnavailable(pr.key)
            checked = true
        }
    }
}

/// One click has GitHub rebase the PR's branch onto its base branch, and a session do it when GitHub refuses.
struct RebaseButton: View {
    @Environment(AppModel.self) private var model
    let pr: PRRecord

    /// Why a rebase can't be started from what is known of the pull request. Nil when it can, which includes not
    /// knowing where the branch stands. GitHub's rebase needs nowhere to push to; a session that it hands over to does,
    /// and says so when it can't start.
    static func problem(for pr: PRRecord) -> String? {
        if pr.state != .open { return "The pull request isn't open." }
        if let status = pr.branchStatus, status.describes(pr), !status.needsRebase {
            return "The branch already has everything on \(pr.baseRef)."
        }
        return nil
    }

    var body: some View {
        let problem = Self.problem(for: pr)
        let conflicts = pr.branchStatus.map { $0.describes(pr) && $0.hasConflicts } ?? false
        let working = model.rebasing.contains(pr.key)
        Button(working ? "Rebasing…" : "Rebase", systemImage: "arrow.trianglehead.branch") {
            if NSEvent.modifierFlags.contains(.option) {
                model.showRunOptions(pr.key, kind: .rebase)
            } else {
                model.rebase(pr.key)
            }
        }
        .help(problem ?? "Have GitHub rebase this pull request's branch onto \(pr.baseRef), as its Update with rebase does, "
            + "so approvals aren't dismissed as they would be by a push. No agent is involved. "
            + (conflicts
                ? "This one is expected to conflict: when GitHub refuses, nothing is changed and a session opens, in which "
                    + "the agent settles it with you and pushes it. "
                : "If GitHub refuses (a conflict, mostly), or the branch worktree holds work that isn't on GitHub, nothing "
                    + "is changed and a session opens, in which the agent does it with you and pushes it. ")
            + (model.stacks[pr.key]?.children(of: pr.key).isEmpty == false
                ? "Once it is rebased, GitHub rebases the pull requests stacked on it the same way, each onto the one below; "
                    + "one it can't is handed to a session, and the ones above it follow once that session pushes. "
                : "")
            + "Option-click to go straight to a session, choosing the tool and model.")
        .disabled(
            problem != nil || working || model.repository(for: pr) == nil || model.preparing.contains(pr.key)
                || model.hasSession(pr.key)
        )
    }
}

/// Approves the PR on GitHub with the gh CLI, once the user has confirmed. No agent is involved.
struct ApproveButton: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview

    /// Why it can't be approved from here. Nil when it can.
    static func problem(for overview: PROverview) -> String? {
        if overview.pr.state != .open { return "The pull request isn't open." }
        if overview.pr.isMine { return "GitHub doesn't let you approve your own pull request." }
        if Approval.isApprovedByMe(overview) { return "You've already approved this pull request." }
        return nil
    }

    var body: some View {
        let problem = Self.problem(for: overview)
        let sending = model.approvalsInFlight.contains(overview.id)
        let approved = Approval.isApprovedByMe(overview)
        let reservations = Approval.reservations(overview) + (Approval.stackNote(overview).map { [$0] } ?? [])
        let brief = BriefStanding(overview).current
        Button(sending ? "Approving…" : approved ? "Approved" : "Approve", systemImage: approved ? "checkmark.seal.fill" : "checkmark.seal") {
            model.approve(overview.id)
        }
            .help(problem ?? "Approve this pull request on GitHub now, as you, with the gh CLI, at whatever commit is its head "
                + "on GitHub. Others see it straight away."
                + (reservations.isEmpty ? "" : " Still open: \(reservations.joined(separator: "; ")).")
                + (model.notYetLookedAt(overview).map { " \($0)." } ?? ""))
            // Also until a change made from here is read back, which may be an approval that disables it for good.
            .disabled(problem != nil || sending || model.isAwaitingSync(overview.id))
            .task(id: brief?.id) { if let brief { await model.loadBrief(runID: brief.id) } }
    }
}

/// Marks a pull request as approved: by the user when it is someone else's, by its reviewers when it is the user's.
struct ApprovedBadge: View {
    @Environment(AppModel.self) private var model
    let mark: ApprovalMark
    let host: String
    /// Says whose approval it is in the label and not only in the tooltip, where there is room.
    var named = false

    var body: some View {
        let others = mark.others.map { model.displayName($0, host: host) }.joined(separator: ", ")
        let label = mark.byMe ? "Approved by you" : others.isEmpty ? "Approved" : "Approved by \(others)"
        let help = mark.byMe
            ? "You approved this pull request" + (others.isEmpty ? "." : ", as did \(others).")
            : others.isEmpty ? "GitHub counts this pull request as approved." : "Approved by \(others)."
        Label(named ? label : "Approved", systemImage: "checkmark.seal.fill")
            .foregroundStyle(.green)
            .help(help)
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
        .help("Open the agent on this pull request's branch with no task, for you to direct. "
            + "It can commit, and pushes to the pull request's branch when you say so. "
            + "Option-click to choose the tool and model first.")
            .disabled(pr.state != .open || model.repository(for: pr) == nil || model.preparing.contains(pr.key))
    }
}

/// Shown when the branch lacks commits from its base: red when bringing them in would conflict.
struct BranchStatusBadge: View {
    let pr: PRRecord

    var body: some View {
        if let status = pr.branchStatus, status.describes(pr), status.needsRebase {
            let help = status.summary(base: pr.baseRef) + ". Rebase brings it up to date."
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

/// Says a session's brief can't be used, and offers to ask the agent to fix it.
struct BriefProblemBanner: View {
    @Environment(AppModel.self) private var model
    let snapshot: BriefSnapshot

    var body: some View {
        if let problem = snapshot.problem {
            Banner(symbol: "exclamationmark.triangle.fill", tint: .yellow) {
                Text("brief.json can't be used yet.").bold()
                Text(problem).font(.callout).textSelection(.enabled)
            } actions: {
                Button("Ask the Agent to Fix It…") { model.askToFix(snapshot) }
                    .help("Shows exactly what would be sent to the agent. Nothing is typed until you confirm.")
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
            let later = document.resolutions.count { $0.status == .fixedLater }
            return "Findings ready: \(document.findings.count) found · \(fixed) fixed" + (later > 0 ? " · \(later) fixed later in the stack" : "")
        }
        let later = plan.replies.count { !$0.resolve }
        return "Findings ready: \(plan.inlineCount) inline · \(plan.bodyCount) in body · \(plan.replies.count - later) fixed"
            + (later > 0 ? " · \(later) fixed later in the stack" : "")
            + (plan.briefCount > 0 ? " · \(plan.briefCount) from the brief" : "")
    }
}
