import PRPatrolCore
import SwiftUI

enum SidebarItem: Hashable {
    case needsAttention, myPRs, allEligible, readyToApprove, sessions, history
    case yourMove, waitingOnOthers, done
    case readyToPost
    case autopilot
    case harnesses
    case repository(key: String, name: String)
    case fromNotification(keys: [String])

    /// How it is kept across launches. A list opened from a notification is a moment's, so it isn't kept.
    var kept: String? {
        switch self {
        case .needsAttention: "needsAttention"
        case .myPRs: "myPRs"
        case .allEligible: "allEligible"
        case .readyToApprove: "readyToApprove"
        case .sessions: "sessions"
        case .history: "history"
        case .yourMove: "yourMove"
        case .waitingOnOthers: "waitingOnOthers"
        case .done: "done"
        case .readyToPost: "readyToPost"
        case .autopilot: "autopilot"
        case .harnesses: "harnesses"
        case .repository(let key, let name): "repository:\(key)|\(name)"
        case .fromNotification: nil
        }
    }

    init?(kept: String) {
        let simple: [String: SidebarItem] = [
            "needsAttention": .needsAttention, "myPRs": .myPRs, "allEligible": .allEligible, "readyToApprove": .readyToApprove,
            "sessions": .sessions, "history": .history, "yourMove": .yourMove, "waitingOnOthers": .waitingOnOthers,
            "done": .done, "readyToPost": .readyToPost, "autopilot": .autopilot, "harnesses": .harnesses,
        ]
        if let item = simple[kept] {
            self = item
        } else if kept.hasPrefix("repository:"), let bar = kept.firstIndex(of: "|") {
            // The key has no bar in it; the name may.
            self = .repository(key: String(kept[kept.index(kept.startIndex, offsetBy: 11)..<bar]), name: String(kept[kept.index(after: bar)...]))
        } else {
            return nil
        }
    }

    var title: String {
        switch self {
        case .needsAttention: "Needs Attention"
        case .yourMove: "Your Move"
        case .readyToPost: "Ready to Post"
        case .autopilot: "Autopilot"
        case .waitingOnOthers: "Waiting on Others"
        case .done: "Done"
        case .myPRs: "My PRs"
        case .allEligible: "All Eligible"
        case .readyToApprove: "Ready to Approve"
        case .sessions: "Sessions"
        case .history: "History"
        case .harnesses: "Review Harnesses"
        case .repository(_, let name): name
        case .fromNotification: "From Notification"
        }
    }

    var symbol: String {
        switch self {
        case .needsAttention: "bell.badge"
        case .yourMove: "arrowshape.turn.up.right"
        case .readyToPost: "tray.and.arrow.up"
        case .autopilot: "bolt.circle"
        case .waitingOnOthers: "hourglass"
        case .done: "checkmark.circle"
        case .myPRs: "person"
        case .allEligible: "tray.full"
        case .readyToApprove: "checkmark.seal"
        case .sessions: "terminal"
        case .history: "clock"
        case .harnesses: "doc.text"
        case .repository: "folder"
        case .fromNotification: "bell"
        }
    }

    /// What puts a pull request in the list, for the list's help button. Nil where the title says enough.
    var explanation: ListExplanation? {
        switch self {
        case .yourMove:
            ListExplanation(
                summary: "Open pull requests waiting for you to act. Each row says why.",
                reasons: [
                    ("Findings waiting", "A review's findings haven't been posted or closed."),
                    ("Review failed", "The latest review didn't finish."),
                    ("Replies to answer", "Someone else spoke last in a thread you're in."),
                    ("Not reviewed yet", "Someone else's pull request that PR Patrol hasn't reviewed."),
                    ("Updated since your review", "Its changes differ from what was reviewed. A rebase that changes nothing doesn't count."),
                    ("Changes requested", "Someone asked for changes on your own pull request."),
                    ("Approved", "Your own pull request is approved."),
                    ("New feedback", "New comments or reviews on your own pull request."),
                ],
                notes: [
                    "A pull request counts as reviewed once a PR Patrol review's findings are posted, closed with Nothing to Post, or come back empty. Reviewing it by hand on GitHub doesn't count.",
                    Self.sorting,
                ]
            )
        case .waitingOnOthers:
            ListExplanation(
                summary: "Open pull requests where the next step is someone else's.",
                reasons: [
                    ("Snoozed", "Until the next push, or until 08:00 tomorrow. Snooze from a row's right-click menu."),
                    ("Waiting for review", "Your own pull request, with no verdict or feedback to act on."),
                    ("Waiting for a reply", "You spoke last in a thread you're in, and nothing else needs you."),
                ],
                notes: [Self.sorting]
            )
        case .done:
            ListExplanation(
                summary: "Someone else's open pull requests with nothing for you to do.",
                reasons: [
                    ("Reviewed", "You've reviewed it, it hasn't changed since, and no thread you're in is unresolved."),
                    ("Reviewing", "A review is running in the background or waiting its turn. The pull request moves on when it finishes."),
                ],
                notes: [
                    "Your own pull requests are never here; they stay in Waiting on Others until something needs you.",
                    "The sidebar shows no count for this list.",
                    Self.sorting,
                ]
            )
        case .readyToApprove:
            ListExplanation(
                summary: "Someone else's open pull requests that you've reviewed and that have nothing left open. What remains is to approve them.",
                reasons: [
                    ("Reviewed by you", "A PR Patrol review's findings were posted, closed or came back empty, or you've submitted a review on GitHub."),
                    ("Every thread resolved", "No review thread on the pull request is unresolved, whoever started it."),
                    ("Nothing waiting", "No findings of yours wait to be posted or closed, and no review is running."),
                    ("Not approved yet", "Your latest verdict on it isn't an approval."),
                ],
                notes: [
                    "A pull request that changed since your review is listed too, once its threads are resolved: its row says \"Updated since review\".",
                    "Feedback written in the body of a review can't be resolved on GitHub, so it isn't counted. Neither is someone else's request for changes.",
                    "Only pull requests that are eligible for review are here, as only their discussion is read.",
                    "Approve, in Overview or a row's right-click menu, approves one on GitHub with the gh CLI.",
                ]
            )
        case .needsAttention:
            ListExplanation(
                summary: "Pull requests with activity you haven't seen, whichever other list they're in. Closed and merged ones are included.",
                reasons: [
                    ("Ready for review", "Someone else's pull request became eligible."),
                    ("Updated", "Someone else's pull request changed."),
                    ("Replies and mentions", "Replies in a thread you're in, and anywhere you're mentioned."),
                    ("Resolved or reopened", "A thread you're in changed state."),
                    ("On your own pull requests", "Reviews and new comments."),
                    ("Your reviews", "A review you ran finished, failed, or has findings ready."),
                    ("Closed or merged", "By someone else, on a pull request you follow."),
                ],
                notes: [
                    "Your own comments, reviews, pushes and merges don't count.",
                    "Selecting a pull request marks its activity seen; it stays listed while it's selected. Mark All Seen empties this list, and Mark as Unseen in a row's right-click menu puts one back.",
                    "Muted pull requests are listed too: muting only keeps them off the Dock badge and out of notifications.",
                ]
            )
        default: nil
        }
    }

    private static let sorting = "Your Move, Waiting on Others and Done hold only open pull requests that are eligible for review, each in exactly one of the three. Eligible means in an enabled repository you've added and passing its rules for labels, drafts and authors."

    var filter: PRFilter {
        switch self {
        case .needsAttention: .needsAttention
        case .yourMove: .yourMove
        case .waitingOnOthers: .waitingOnOthers
        case .done: .done
        case .myPRs: .myPRs
        case .allEligible: .allEligible
        case .readyToApprove: .readyToApprove
        case .sessions: .sessions
        case .history: .history
        // Not a list of pull requests.
        case .harnesses, .readyToPost, .autopilot: .keys([])
        case .repository(let key, _): .repository(key: key)
        case .fromNotification(let keys): .keys(Set(keys))
        }
    }
}

struct ListExplanation {
    var summary: String
    /// Each as a row shows it, and what it means.
    var reasons: [(label: String, detail: String)]
    var notes: [String]
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        let closed = model.closedSession
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 190, ideal: 220)
        } content: {
            if model.sidebar == .harnesses {
                HarnessList()
                    .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            } else if model.sidebar == .readyToPost {
                ReadyToPostList()
                    .navigationSplitViewColumnWidth(min: 300, ideal: 380)
            } else if model.sidebar == .autopilot {
                AutopilotList()
                    .navigationSplitViewColumnWidth(min: 340, ideal: 420)
            } else {
                PRListView()
                    .navigationSplitViewColumnWidth(min: 300, ideal: 380)
            }
        } detail: {
            if model.sidebar == .harnesses {
                HarnessDetail()
            } else if let overview = model.selectedOverview {
                PRDetailView(overview: overview)
                    .id(overview.id)
            } else if model.batchCandidates.count > 1 {
                ContentUnavailableView {
                    Label("\(model.batchCandidates.count) pull requests selected", systemImage: "square.stack")
                } actions: {
                    Button("Review Them…") { model.showBatch() }
                }
            } else {
                ContentUnavailableView("No pull request selected", systemImage: "arrow.triangle.pull")
            }
        }
        // A copy run against another home, as for testing, says so, so it isn't taken for the real one.
        .navigationSubtitle(model.homeLabel.map { "Home: \($0)" } ?? "")
        .onAppear { model.showMainWindow = { [openWindow] in openWindow(id: "main") } }
        .confirmationDialog(
            "This pull request already has a session.",
            isPresented: .init(get: { model.sessionConflict != nil }, set: { if !$0 { model.sessionConflict = nil } }),
            presenting: model.sessionConflict
        ) { conflict in
            Button("Switch to It") { model.detailTab = .terminal }
            Button("End It and Start Fresh", role: .destructive) { model.replaceSession(conflict) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "The pull request has moved since this review.",
            isPresented: .init(get: { model.movedHead != nil }, set: { if !$0 { model.movedHead = nil } }),
            presenting: model.movedHead
        ) { moved in
            Button("Post Anyway") { model.post(moved.runID, allowMovedHead: true) }
            Button("Start a Fresh Session") { model.reviewAgain(moved.runID) }
            Button("Cancel", role: .cancel) {}
        } message: { moved in
            Text("The head is now \(shortSHA(moved.current)). Posting anyway anchors the comments to the reviewed commit.")
        }
        .confirmationDialog(
            "Close these findings without posting?",
            isPresented: .init(get: { model.closingWithoutPosting != nil }, set: { if !$0 { model.closingWithoutPosting = nil } }),
            presenting: model.closingWithoutPosting
        ) { runID in
            Button("Close Without Posting") { model.closeWithoutPosting(runID) }
            Button("Close and Don't Raise These Again") { model.closeWithoutPosting(runID, dismissing: true) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Nothing is sent to GitHub. The pull request counts as reviewed until it changes. Not raising them again lasts for this pull request, and a finding returns if the code it quotes changes.")
        }
        .confirmationDialog(
            "End this session?",
            isPresented: .init(get: { model.endingSession != nil }, set: { if !$0 { model.endingSession = nil } }),
            presenting: model.endingSession
        ) { prKey in
            Button("End Session", role: .destructive) { model.endSession(prKey) }
            Button("Keep Running", role: .cancel) {}
        } message: { prKey in
            if model.activeSession(prKey)?.kind.isOnBranch == true {
                Text("The agent is stopped. The branch worktree keeps its changes and commits.")
            } else {
                Text("The agent is stopped. Its transcript and any findings are kept.")
            }
        }
        .confirmationDialog(
            closed?.title ?? "",
            // Answered by run, so that dismissing one can't answer for the next.
            isPresented: .init(get: { closed != nil }, set: { if !$0, let closed { model.answer(closed, ending: false) } }),
            presenting: closed
        ) { closed in
            Button("End Session", role: .destructive) { model.answer(closed, ending: true) }
            Button("Keep Open", role: .cancel) {}
        } message: { closed in
            if closed.kind.isOnBranch {
                Text("A session is still running on its branch. Ending it also removes the branch worktree, unless it holds changes or commits that aren't pushed.")
            } else {
                Text("A session is still running on it. Ending it also removes the worktree.")
            }
        }
        .confirmationDialog(
            "Discard the branch worktree?",
            isPresented: .init(get: { model.discardingFix != nil }, set: { if !$0 { model.discardingFix = nil } }),
            presenting: model.discardingFix
        ) { discard in
            Button("Discard", role: .destructive) { model.discardFix(discard.pr) }
            Button("Cancel", role: .cancel) {}
        } message: { discard in
            Text(FixDiscardText.message(discard.state))
        }
        .sheet(item: $model.runOptions) { RunOptionsSheet(request: $0) }
        .sheet(item: $model.batchRequest) { BatchSheet(request: $0) }
        .sheet(item: $model.stackFixRequest) { StackFixSheet(request: $0) }
        .sheet(item: $model.fixItRequest) { FixItSheet(request: $0) }
        .sheet(item: $model.heldPreview) { HeldPreviewSheet(request: $0) }
        .sheet(item: $model.sweepRequest) { SweepSheet(request: $0) }
        .sheet(item: $model.splitReady) { CreateStackSheet(result: $0) }
        .alert("PR Patrol", isPresented: .init(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.failure ?? "")
        }
    }
}

private struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var adding: RepositoryDraft?

    var body: some View {
        List(selection: Binding(get: { model.sidebar }, set: { if let item = $0 { model.showList(item) } })) {
            if !model.notificationKeys.isEmpty {
                Section {
                    row(.fromNotification(keys: model.notificationKeys))
                        .contextMenu { Button("Dismiss") { model.dismissNotificationList() } }
                }
            }
            Section {
                row(.yourMove)
                row(.readyToPost)
                row(.needsAttention)
                row(.waitingOnOthers)
                row(.done)
            }
            Section {
                row(.myPRs)
                row(.allEligible)
                row(.readyToApprove)
            }
            ForEach(model.config.github.hosts, id: \.host) { host in
                let repositories = model.config.repositories.filter {
                    $0.host.caseInsensitiveCompare(host.host) == .orderedSame
                }
                // Shown with no repositories too, as the place to add the first one.
                Section {
                    ForEach(repositories, id: \.name) { repository in
                        row(.repository(key: RepoRef(repository).key, name: repository.name))
                    }
                } header: {
                    hostHeader(host.host)
                }
            }
            Section("Activity") {
                row(.autopilot)
                row(.sessions)
                row(.history)
            }
            Section("Configuration") {
                row(.harnesses)
            }
        }
        .sheet(item: $adding) { RepositoryEditor(draft: $0) }
    }

    private func hostHeader(_ host: String) -> some View {
        HStack {
            Text(host)
            Spacer()
            Button {
                adding = RepositoryDraft(host: host)
            } label: {
                Image(systemName: "plus")
            }
            .help("Add a repository on \(host).")
            .accessibilityLabel("Add repository")
            Button {
                model.settingsTab = .repositories
                openSettings()
            } label: {
                Image(systemName: "gearshape")
            }
            .help("Open Settings → Repositories.")
            .accessibilityLabel("Repository settings")
        }
        .buttonStyle(.borderless)
        .disabled(model.configState.error != nil)
    }

    private func row(_ item: SidebarItem) -> some View {
        Label(item.title, systemImage: item.symbol)
            .badge([.history, .done, .harnesses].contains(item) ? 0 : model.count(in: item))
            .tag(item)
    }
}

struct ConfigErrorBanner: View {
    @Environment(AppModel.self) private var model
    let message: String

    var body: some View {
        Banner(symbol: "exclamationmark.triangle.fill", tint: .yellow) {
            Text("config.yaml has an error. Still using the last valid settings.").bold()
            Text(message).font(.callout.monospaced()).textSelection(.enabled)
        } actions: {
            Button("Open config.yaml") { model.openConfigFile() }
        }
    }
}

struct Banner<Content: View, Actions: View>: View {
    let symbol: String
    let tint: Color
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: symbol).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 4) { content }
            Spacer()
            actions
        }
        .padding(10)
        .background(tint.opacity(0.12))
    }
}
