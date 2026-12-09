import PRPatrolCore
import SwiftUI

struct TerminalTab: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview
    @State private var latest: RunRecord?
    /// The newest session on the branch, kept.
    @State private var branchSession: BranchSessionRecord?

    private var prKey: String { overview.id }

    var body: some View {
        let session = model.activeSession(prKey)
        // A pull request a Fix Stack session holds may still show an earlier session's ended terminal.
        let terminal = session?.heldBy == nil ? model.terminals.byPR[prKey] : nil
        // A session on the branch pushes to the pull request itself, so the head moving under it is no news.
        let onBranch = terminal.map { SessionKind.of(runID: $0.runID).isOnBranch } ?? (session?.kind.isOnBranch == true)
        VStack(spacing: 0) {
            if !onBranch, let latest, let drift = HeadDrift.of(run: latest, pr: overview.pr) {
                Banner(symbol: "arrow.triangle.2.circlepath", tint: .orange) {
                    Text("The pull request was pushed to after this review started.").bold()
                    Text("Reviewing @\(shortSHA(drift.reviewing)); the pull request is now at @\(shortSHA(drift.current)). Findings may not fit the new code.")
                        .font(.callout)
                } actions: {
                    if let compare = FindingLinks.compare(prURL: overview.pr.url, from: drift.reviewing, to: drift.current) {
                        Button("Compare on GitHub") { model.openWeb(compare.absoluteString) }
                    }
                }
            }
            if let runID = terminal?.runID ?? session?.runID ?? latest?.id {
                if let snapshot = model.findings[runID] { FindingsBanner(snapshot: snapshot) }
                if let brief = model.briefs[runID] { BriefProblemBanner(snapshot: brief) }
            }
            if let terminal {
                toolbar(terminal)
                Divider()
                TerminalHost(session: terminal).padding(4)
            } else if model.preparing.contains(prKey) {
                ProgressView("Preparing the session…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let index = model.reviewQueue.firstIndex(where: { $0.prKey == prKey }) {
                waiting(ahead: index)
            } else if model.pausedQueue.contains(where: { $0.prKey == prKey }) {
                pausedReview
            } else if let session, session.mode == .headless {
                headless(session)
            } else if let anchor = session?.heldBy {
                held(by: anchor)
            } else {
                idle
            }
        }
        .task(id: model.runsRevision) {
            latest = await model.runs(prKey: prKey).first
            branchSession = await model.branchSessions(prKey: prKey).first
            if let latest { await model.loadFindings(runID: latest.id) }
        }
    }

    private func toolbar(_ terminal: TerminalSession) -> some View {
        let kind = SessionKind.of(runID: terminal.runID)
        let status = switch kind {
        case .fix: terminal.isRunning ? "Fixing feedback" : "Fix session ended"
        case .fixStack: terminal.isRunning ? "Fixing the stack" : "Fix Stack session ended"
        case .blank: terminal.isRunning ? "Session on the branch" : "Session ended"
        case .rebase: terminal.isRunning ? "Rebasing the branch" : "Rebase session ended"
        case .split: terminal.isRunning ? "Splitting into a stack" : "Split into Stack session ended"
        case .review: terminal.isRunning ? "Session running" : "Session ended"
        }
        return HStack {
            Text(status).foregroundStyle(.secondary)
            if kind.isOnBranch {
                if let worktree = model.fixWorktreePath(prKey: prKey) { FolderPath.fixWorktree(worktree) }
            } else if let worktree = model.worktree(prKey: prKey) {
                FolderPath.worktree(worktree)
            }
            Spacer()
            Button("Find", systemImage: "magnifyingglass") { terminal.find() }
                .help("Find in the terminal output.")
            Button("Smaller Text", systemImage: "textformat.size.smaller") { model.terminals.changeFontSize(by: -1) }
                .help("Make the terminal text smaller.")
            Button("Larger Text", systemImage: "textformat.size.larger") { model.terminals.changeFontSize(by: 1) }
                .help("Make the terminal text larger.")
            if terminal.isRunning {
                Button("End Session", systemImage: "xmark.circle") { model.endingSession = prKey }
                    .help(kind.isOnBranch
                        ? "Stop the agent and end the session. The branch worktree keeps its changes and commits."
                        : "Stop the agent and end the session. Its transcript and findings are kept.")
            } else {
                Button("Close Tab", systemImage: "xmark") { model.terminals.close(prKey) }
                    .help(kind.isOnBranch
                        ? "Close this terminal. The branch worktree, and the session's transcript in it, stay until discarded."
                        : "Close this terminal. The run stays in the Runs tab.")
            }
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }

    private func headless(_ session: SessionInfo) -> some View {
        VStack(spacing: 0) {
            HStack {
                ProgressView().controlSize(.small)
                Text(latest?.status == .queued ? "Waiting for a free slot" : "Reviewing in the background")
                if let worktree = model.worktree(prKey: prKey) {
                    FolderPath.worktree(worktree)
                }
                Spacer()
                Button("Cancel Run") { model.endingSession = prKey }
            }
            .padding(8)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(model.headlessOutput[session.runID]?.lines ?? []) { line in
                        Text(line.text).font(.callout.monospaced()).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .defaultScrollAnchor(.bottom)
        }
    }

    /// A review that was waiting when PR Patrol last quit, held until the queue is resumed.
    private var pausedReview: some View {
        ContentUnavailableView {
            Label("Waiting since PR Patrol quit", systemImage: "pause.circle")
        } description: {
            Text("This review was queued before PR Patrol quit. It starts when you resume the queue.")
        } actions: {
            Button("Resume Queue") { model.resumeQueue() }
            Button("Remove") { model.cancelQueuedReview(prKey) }
        }
    }

    /// A review of a batch, waiting for one of the terminals the batch may have open at once.
    private func waiting(ahead: Int) -> some View {
        let limit = model.config.review.maxConcurrent
        return ContentUnavailableView {
            Label("Waiting for a terminal", systemImage: "hourglass")
        } description: {
            Text(ahead == 0
                ? "Its review opens here once fewer than \(limit) reviews are running."
                : "Its review opens here once fewer than \(limit) reviews are running and the \(ahead == 1 ? "one" : "\(ahead)") ahead of it have started.")
        } actions: {
            Button("Cancel") { model.cancelQueuedReview(prKey) }
        }
    }

    /// Fixed or reviewed by a Fix Stack or Review Stack session whose terminal is on another pull request of the stack.
    private func held(by anchor: String) -> some View {
        let number = model.overviews.first { $0.id == anchor }?.pr.number
        let reviewing = model.activeSession(prKey)?.kind == .review
        return ContentUnavailableView {
            Label(reviewing ? "Part of a Review Stack session" : "Part of a Fix Stack session", systemImage: "square.stack.3d.up")
        } description: {
            Text("The session \(reviewing ? "reviewing" : "fixing") this pull request runs on "
                + "\(number.map { "#\($0)" } ?? "another pull request of the stack"), with its terminal there.")
        } actions: {
            Button("Show It") {
                model.selectedPR = anchor
                model.detailTab = .terminal
            }
        }
    }

    private var idle: some View {
        ContentUnavailableView {
            Label("No session", systemImage: "terminal")
        } description: {
            if let latest, let error = latest.error {
                Text("The last run failed: \(error)").textSelection(.enabled)
            } else {
                Text("Start a review to open a session.")
            }
        } actions: {
            ReviewButton(pr: overview.pr)
            FixFeedbackButton(pr: overview.pr)
            RebaseButton(pr: overview.pr)
            OpenSessionButton(pr: overview.pr)
            if let latest, latest.sessionId != nil, latest.endedAt != nil {
                Button("Continue in Terminal") { model.continueInTerminal(runID: latest.id, prKey: prKey) }
                    .disabled(overview.pr.state != .open)
            }
            if let branchSession, model.canContinue(branchSession, newest: true) {
                Button(branchSession.status == .interrupted ? "Continue Interrupted \(branchSession.kind.title)" : "Continue \(branchSession.kind.title)") {
                    model.continueBranchSession(branchSession)
                }
            }
        }
    }
}

/// A folder to look into, with its path in full and ways to open or copy it.
struct FolderPath: View {
    @Environment(AppModel.self) private var model
    let title: String
    let url: URL
    let explanation: String

    static func worktree(_ url: URL) -> FolderPath {
        FolderPath(
            title: "Worktree", url: url,
            explanation: "The pull request's checkout, where the agent works. PR Patrol's files for the agent (prompt, "
                + "context, findings) are in its hidden .prpatrol folder: press ⇧⌘. in Finder to show it. The next "
                + "review of this pull request checks it out again."
        )
    }

    static func fixWorktree(_ url: URL) -> FolderPath {
        FolderPath(
            title: "Branch worktree", url: url,
            explanation: "Where Fix Feedback, Rebase and Open Session work, on the pull request's own branch. It is kept, with any "
                + "changes and commits, until you discard it, or until the pull request has closed and nothing in it is left "
                + "to commit or push. Agent configuration is kept out of it, even through a rebase. Session transcripts are "
                + "in its hidden .prpatrol folder."
        )
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            Text((url.path as NSString).abbreviatingWithTildeInPath)
                .monospaced()
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help("\(explanation)\n\n\(url.path)")
            Button("Open in Finder", systemImage: "folder") { model.openFolder(url) }
                .help("Open \(url.lastPathComponent) in Finder.")
            Button("Copy Path", systemImage: "doc.on.doc") { model.copyPath(url) }
                .help("Copy the full path.")
        }
        .font(.caption)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }
}
