import PRPatrolCore
import SwiftUI

struct PRListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = model.overviews(in: model.sidebar)
        VStack(spacing: 0) {
            if let error = model.configState.error {
                ConfigErrorBanner(message: error)
            }
            List(items, selection: Binding(get: { model.selectedPR }, set: { select($0) })) { overview in
                PRRow(overview: overview, sessionOpen: model.hasSession(overview.id))
                    .tag(overview.id)
            }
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
                Button("Refresh", systemImage: "arrow.clockwise") { model.refresh() }
                    .disabled(model.pollStatus.isPolling || !model.pollStatus.inhibitors.isEmpty)
            }
            ToolbarItem {
                Button("Mark All Seen", systemImage: "eye") { model.markAllSeen() }
            }
        }
    }

    private var emptyText: String {
        if model.config.repositories.isEmpty { return "Add a repository in Settings → Repositories." }
        if model.pollStatus.lastPoll == nil { return "Waiting for the first poll." }
        return "Nothing here."
    }

    private func select(_ key: String?) {
        model.selectedPR = key
        if let key { model.markSeen(key) }
    }
}

private struct PRRow: View {
    let overview: PROverview
    let sessionOpen: Bool

    var body: some View {
        let pr = overview.pr
        let activity = ThreadActivity(overview)
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(overview.unseen.isEmpty ? Color.clear : Color.accentColor)
                .frame(width: 8, height: 8)
                .padding(.top, 5)
                .accessibilityLabel(overview.unseen.isEmpty ? "" : "Unseen activity")
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("\(pr.repo)#\(String(pr.number))").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(pr.createdAt, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(pr.title).lineLimit(2)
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
                    if activity.newReplies > 0 { Label("\(activity.newReplies)", systemImage: "bubble.left") }
                    if activity.mentions > 0 { Label("\(activity.mentions)", systemImage: "at") }
                    if activity.tracked > 0 { Label("\(activity.resolved)/\(activity.tracked)", systemImage: "checkmark.circle") }
                }
                .font(.caption)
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
