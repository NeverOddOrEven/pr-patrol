import PRPatrolCore
import SwiftUI

enum SidebarItem: Hashable {
    case needsAttention, myPRs, allEligible, sessions, history
    case yourMove, waitingOnOthers, done
    case repository(key: String, name: String)
    case fromNotification(keys: [String])

    var title: String {
        switch self {
        case .needsAttention: "Needs Attention"
        case .yourMove: "Your Move"
        case .waitingOnOthers: "Waiting on Others"
        case .done: "Done"
        case .myPRs: "My PRs"
        case .allEligible: "All Eligible"
        case .sessions: "Sessions"
        case .history: "History"
        case .repository(_, let name): name
        case .fromNotification: "From Notification"
        }
    }

    var symbol: String {
        switch self {
        case .needsAttention: "bell.badge"
        case .yourMove: "arrowshape.turn.up.right"
        case .waitingOnOthers: "hourglass"
        case .done: "checkmark.circle"
        case .myPRs: "person"
        case .allEligible: "tray.full"
        case .sessions: "terminal"
        case .history: "clock"
        case .repository: "folder"
        case .fromNotification: "bell"
        }
    }

    var filter: PRFilter {
        switch self {
        case .needsAttention: .needsAttention
        case .yourMove: .yourMove
        case .waitingOnOthers: .waitingOnOthers
        case .done: .done
        case .myPRs: .myPRs
        case .allEligible: .allEligible
        case .sessions: .sessions
        case .history: .history
        case .repository(let key, _): .repository(key: key)
        case .fromNotification(let keys): .keys(Set(keys))
        }
    }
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
            PRListView()
                .navigationSplitViewColumnWidth(min: 300, ideal: 380)
        } detail: {
            if let overview = model.selectedOverview {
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
        } message: { _ in
            Text("The agent is stopped. Its transcript and any findings are kept.")
        }
        .confirmationDialog(
            closed?.title ?? "",
            // Answered by run, so that dismissing one can't answer for the next.
            isPresented: .init(get: { closed != nil }, set: { if !$0, let closed { model.answer(closed, ending: false) } }),
            presenting: closed
        ) { closed in
            Button("End Session", role: .destructive) { model.answer(closed, ending: true) }
            Button("Keep Open", role: .cancel) {}
        } message: { _ in
            Text("A session is still running on it. Ending it also removes the worktree.")
        }
        .sheet(item: $model.runOptions) { RunOptionsSheet(request: $0) }
        .sheet(item: $model.batchRequest) { BatchSheet(request: $0) }
        .sheet(item: $model.fixItRequest) { FixItSheet(request: $0) }
        .alert("PR Patrol", isPresented: .init(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.failure ?? "")
        }
    }
}

private struct Sidebar: View {
    @Environment(AppModel.self) private var model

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
                row(.needsAttention)
                row(.waitingOnOthers)
                row(.done)
            }
            Section {
                row(.myPRs)
                row(.allEligible)
            }
            ForEach(model.config.github.hosts, id: \.host) { host in
                let repositories = model.config.repositories.filter {
                    $0.host.caseInsensitiveCompare(host.host) == .orderedSame
                }
                if !repositories.isEmpty {
                    Section(host.host) {
                        ForEach(repositories, id: \.name) { repository in
                            row(.repository(key: RepoRef(repository).key, name: repository.name))
                        }
                    }
                }
            }
            Section {
                row(.sessions)
                row(.history)
            }
        }
    }

    private func row(_ item: SidebarItem) -> some View {
        Label(item.title, systemImage: item.symbol)
            .badge(item == .history || item == .done ? 0 : model.overviews(in: item, keepingSelection: false).count)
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
