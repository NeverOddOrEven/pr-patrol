import PRPatrolCore
import SwiftUI

struct PRListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let items = model.overviews(in: model.sidebar)
        VStack(spacing: 0) {
            if let error = model.configState.error {
                ConfigErrorBanner(message: error)
            }
            if case .sessions = model.sidebar { QueuePanel() }
            List(items, selection: Binding(get: { selection }, set: { select($0) })) { overview in
                PRRow(overview: overview, sessionOpen: model.hasSession(overview.id), attention: model.attention(overview))
                    .tag(overview.id)
                    .contextMenu { PRMenu(overview: overview) }
            }
            .searchable(text: $model.searchText, prompt: "Search title, repository, author, label")
            // Only while the list has focus, so letters typed elsewhere stay letters.
            .onKeyPress(characters: ["j", "k"]) { press in
                model.moveSelection(by: press.characters == "j" ? 1 : -1)
                return .handled
            }
            .overlay {
                if items.isEmpty {
                    ContentUnavailableView(model.sidebar.title, systemImage: model.sidebar.symbol, description: Text(emptyText))
                }
            }
            Divider()
            PollStatusBar()
        }
        .navigationTitle(model.sidebar.title)
        .toolbar {
            ToolbarItem {
                Picker("Sort", selection: $model.sort) {
                    ForEach(PRSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .help("Pinned pull requests always come first.")
            }
            ToolbarItem {
                Button("Refresh", systemImage: "arrow.clockwise") { model.refresh() }
                    .disabled(model.pollStatus.isPolling || !model.pollStatus.inhibitors.isEmpty)
                    .help("Check GitHub for changes now.")
            }
            ToolbarItem {
                Button("Mark All Seen", systemImage: "eye") { model.markAllSeen() }
                    .help("Mark every pull request as seen, not only the ones in this list.")
            }
            if model.batchCandidates.count > 1 {
                ToolbarItem {
                    Button("Review \(model.batchCandidates.count) Selected…", systemImage: "play.circle") { model.showBatch() }
                        .help("Review the selected pull requests in the background. You choose the harness, agent, and post mode first.")
                }
            }
        }
    }

    private var emptyText: String {
        if model.config.repositories.isEmpty { return "Add a repository in Settings → Repositories." }
        if model.pollStatus.lastPoll == nil { return "Waiting for the first poll." }
        return "Nothing here."
    }

    private var selection: Set<String> {
        model.multiSelection.isEmpty ? Set(model.selectedPR.map { [$0] } ?? []) : model.multiSelection
    }

    private func select(_ keys: Set<String>) {
        if keys.count > 1 {
            model.toggleSelected(keys)
            model.selectedPR = nil
            return
        }
        model.toggleSelected([])
        let key = keys.first
        model.selectedPR = key
        if let key { model.markSeen(key) }
    }
}

/// What can be done to a pull request from its row.
struct PRMenu: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview

    var body: some View {
        let preferences = overview.preferences
        if model.batchCandidates.count > 1, model.multiSelection.contains(overview.id) {
            Button("Review \(model.batchCandidates.count) Selected…") { model.showBatch() }
            Divider()
        }
        if preferences.snoozeSha != nil || preferences.snoozeUntil != nil {
            Button("Stop Snoozing") { model.clearSnooze(overview.id) }
        } else {
            Button("Snooze Until Next Push") { model.snooze(overview, .untilNextPush) }
            Button("Snooze Until Tomorrow") { model.snooze(overview, .untilTomorrow) }
        }
        Divider()
        Button(preferences.pinned ? "Unpin" : "Pin to Top") { model.togglePinned(overview) }
        Button(preferences.muted ? "Unmute Pull Request" : "Mute Pull Request") { model.toggleMuted(overview) }
        Button(model.isRepositoryMuted(overview.pr.repoKey) ? "Unmute \(overview.pr.repo)" : "Mute \(overview.pr.repo)") {
            model.toggleRepositoryMuted(overview.pr.repoKey)
        }
        Divider()
        Button("Mark as Unseen") { model.markUnseen(overview.id) }
            .disabled(overview.unseen.isEmpty == false)
        Button("Open on GitHub") { model.openWeb(overview.pr.url) }
    }
}

private struct PRRow: View {
    let overview: PROverview
    let sessionOpen: Bool
    let attention: Attention

    var body: some View {
        let pr = overview.pr
        let activity = ThreadActivity(overview)
        let unseenLabel = overview.unseen.isEmpty ? "" : "Unseen activity"
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(overview.unseen.isEmpty ? Color.clear : Color.accentColor)
                .frame(width: 8, height: 8)
                .padding(.top, 5)
                .accessibilityLabel(unseenLabel)
                .help(unseenLabel)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("\(pr.repo)#\(String(pr.number))").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(pr.createdAt, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    if overview.preferences.pinned {
                        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.orange)
                            .help("Pinned: always listed first.")
                    }
                    if overview.preferences.muted {
                        Image(systemName: "bell.slash").font(.caption2).foregroundStyle(.secondary)
                            .help("Muted: no badge and no notification.")
                    }
                    Text(pr.title).lineLimit(2)
                }
                HStack(spacing: 4) {
                    Text(pr.author).font(.caption).foregroundStyle(.secondary)
                    if pr.isDraft { Tag("draft") }
                    if pr.diffSummary?.touchesConfiguration == true {
                        Tag("config").help("This PR changes agent files or pipelines.")
                    }
                    ForEach(pr.labels.prefix(3), id: \.self) { Tag($0) }
                }
                HStack(spacing: 10) {
                    ChipView(chip: .of(overview, sessionOpen: sessionOpen))
                    if activity.newReplies > 0 {
                        Label("\(activity.newReplies)", systemImage: "bubble.left").help("Unseen replies and feedback")
                    }
                    if activity.mentions > 0 { Label("\(activity.mentions)", systemImage: "at").help("Unseen mentions of you") }
                    if activity.tracked > 0 {
                        Label("\(activity.resolved)/\(activity.tracked)", systemImage: "checkmark.circle")
                            .help("Tracked threads resolved, out of the total")
                    }
                }
                .font(.caption)
                if let reason = attention.headline {
                    Text(reason).font(.caption).foregroundStyle(attention.group == .yourMove ? Color.accentColor : .secondary)
                }
                HStack(spacing: 8) {
                    if let summary = pr.diffSummary { Text(summary.sizeLine) }
                    if case .notReviewed(let since?) = attention.reasons.first {
                        Text("seen \(since.formatted(.relative(presentation: .named, unitsStyle: .narrow)))")
                    }
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }
}

struct Tag: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption2)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
    }
}

struct ChipView: View {
    let chip: PRChip

    var body: some View {
        HStack(spacing: 4) {
            Text(chip.title)
            if case .reviewing(let since) = chip {
                Text(since, style: .timer).monospacedDigit()
            }
        }
        .font(.caption)
        .lineLimit(1)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.18), in: Capsule())
    }

    private var tint: Color {
        switch chip {
        case .eligible, .updatedSinceReview: .blue
        case .sessionOpen, .reviewing: .purple
        case .findingsReady: .orange
        case .reviewed, .reviewedWithoutFindings, .merged: .green
        case .failed: .red
        case .closed, .notEligible: .gray
        }
    }
}

private struct PollStatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let status = model.pollStatus
        let failures = model.repoRecords.filter { $0.lastError != nil }
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                if status.isPolling {
                    ProgressView().controlSize(.small)
                    Text("Polling…")
                } else if !status.inhibitors.isEmpty {
                    Text("Polling paused while the Mac is locked, inactive, or asleep.")
                } else {
                    if let last = status.lastPoll { Text("Last poll \(last, format: .dateTime.hour().minute())") }
                    if let next = status.nextPoll { Text("Next \(next, format: .dateTime.hour().minute())") }
                }
                Spacer()
                if model.preventingSleep {
                    Label("Awake", systemImage: "cup.and.saucer")
                        .help("PR Patrol is preventing idle sleep. Change this in Settings → General.")
                }
            }
            ForEach(failures, id: \.key) { repo in
                Label("\(repo.name): \(repo.lastError ?? "")", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .help(repo.lastError ?? "")
            }
        }
        .font(.caption)
        .padding(8)
    }
}
