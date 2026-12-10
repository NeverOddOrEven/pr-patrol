import PRPatrolCore
import SwiftUI

struct PRListView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let items = model.overviews(in: model.sidebar)
        let listed = Set(items.map(\.id))
        let continuing = Self.continuing(items, stacks: model.stacks)
        VStack(spacing: 0) {
            if let error = model.configState.error {
                ConfigErrorBanner(message: error)
            }
            if case .sessions = model.sidebar {
                InterruptedPanel()
                QueuePanel()
            }
            List(items, selection: Binding(get: { selection }, set: { select($0) })) { overview in
                let stack = model.stacks[overview.id]
                PRRow(
                    overview: overview, sessionOpen: model.hasSession(overview.id), attention: model.attention(overview),
                    stack: stack, depth: stack?.depth(of: overview.id, among: listed) ?? 0
                )
                // A gap above each pull request or stack, but not between the members of one, so a stack reads as a group.
                .padding(.top, continuing.contains(overview.id) || overview.id == items.first?.id ? 0 : 10)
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
            if let explanation = model.sidebar.explanation {
                ToolbarItem(placement: .navigation) {
                    ListHelp(title: model.sidebar.title, explanation: explanation)
                }
            }
            ToolbarItem {
                Picker("Sort", selection: $model.sort) {
                    ForEach(PRSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.menu)
                .help("Pinned pull requests always come first, and a stack's pull requests stay together.")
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
            if model.sidebar == .yourMove, !model.sweepCandidates.isEmpty {
                ToolbarItem {
                    Button("Review \(model.sweepCandidates.count) Unreviewed…", systemImage: "bolt.circle") { model.showSweep() }
                        .help("Review every pull request nobody has reviewed, in the background, without waiting for the settle time.")
                }
            }
            if model.batchCandidates.count > 1 {
                ToolbarItem {
                    Button("Review \(model.batchCandidates.count) Selected…", systemImage: "play.circle") { model.showBatch() }
                        .help("Review the selected pull requests in the background. You choose the harness, tool, and post mode first.")
                }
            }
        }
    }

    /// The pull requests listed straight after another member of their stack.
    static func continuing(_ items: [PROverview], stacks: [String: PRStack]) -> Set<String> {
        var result: Set<String> = []
        for (previous, item) in zip(items, items.dropFirst()) {
            if let stack = stacks[item.id], stacks[previous.id]?.id == stack.id { result.insert(item.id) }
        }
        return result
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
        if let key { model.markSeenAfterRest(key) }
    }
}

/// Explains a list in a popover that opens on hover; a click keeps it open.
private struct ListHelp: View {
    let title: String
    let explanation: ListExplanation
    @State private var showing = false
    @State private var pinned = false
    @State private var overButton = false
    @State private var overPopover = false
    @State private var pending: Task<Void, Never>?
    @State private var unpinnedAt: Date?

    var body: some View {
        Button("About \(title)", systemImage: "questionmark.circle") {
            pending?.cancel()
            // A click on the button dismisses a pinned popover before it gets here, and would otherwise pin it again.
            let justUnpinned = unpinnedAt.map { Date().timeIntervalSince($0) < 0.5 } ?? false
            unpinnedAt = nil
            guard !justUnpinned else { return }
            pinned.toggle()
            showing = pinned
        }
        .labelStyle(.iconOnly)
        .onHover { overButton = $0; settle() }
        .popover(isPresented: Binding(get: { showing }, set: { if !$0 { dismissed() } }), arrowEdge: .bottom) {
            ListExplanationView(title: title, explanation: explanation)
                .onHover { overPopover = $0; settle() }
        }
    }

    private func dismissed() {
        pending?.cancel()
        if pinned { unpinnedAt = Date() }
        showing = false
        pinned = false
        // A popover dismissed under the pointer never reports the pointer leaving.
        overPopover = false
    }

    // Opening waits so that passing over the button doesn't flash the popover; closing waits so the pointer can reach it.
    private func settle() {
        pending?.cancel()
        let open = pinned || overButton || overPopover
        guard open != showing else { return }
        pending = Task {
            try? await Task.sleep(for: .milliseconds(open ? 350 : 250))
            guard !Task.isCancelled else { return }
            showing = pinned || overButton || overPopover
        }
    }
}

private struct ListExplanationView: View {
    let title: String
    let explanation: ListExplanation

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(explanation.summary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(explanation.reasons, id: \.label) { reason in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text(reason.label)
                            .fontWeight(.medium)
                            .frame(width: 180, alignment: .leading)
                        Text(reason.detail)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                ForEach(explanation.notes, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .frame(width: 480, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(18)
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
        if model.hasSession(overview.id) {
            Button("End Session…") { model.endingSession = overview.id }
            Divider()
        } else if overview.pr.state == .open, model.repository(for: overview.pr) != nil {
            Button("Rebase onto \(overview.pr.baseRef)") { model.rebase(overview.id) }
                .disabled(RebaseButton.problem(for: overview.pr) != nil || model.rebasing.contains(overview.id))
            Button("Open Session") { model.openSession(overview.id) }
            Divider()
        }
        if let stack = model.stacks[overview.id] {
            Button("Review Stack…") { model.showStackReview(stack) }
            Button("Fix Stack…") { model.showStackFix(stack) }
                .disabled(model.repository(for: overview.pr) == nil)
            Divider()
        }
        if !overview.pr.isMine, overview.pr.state == .open {
            Button("Approve") { model.approve(overview.id) }
                .disabled(ApproveButton.problem(for: overview) != nil || model.approvalsInFlight.contains(overview.id))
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

struct PRRow: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview
    let sessionOpen: Bool
    let attention: Attention
    /// The stack the pull request is in, if it is in one.
    var stack: PRStack?
    /// How many of the pull requests it is stacked on are listed above it.
    var depth = 0

    var body: some View {
        let pr = overview.pr
        let activity = ThreadActivity(overview)
        let unseenLabel = overview.unseen.isEmpty ? "" : "Unseen activity"
        HStack(alignment: .top, spacing: 8) {
            if depth > 0 {
                StackConnector(depth: depth)
            }
            Circle()
                .fill(overview.unseen.isEmpty ? Color.clear : Color.accentColor)
                .frame(width: 8, height: 8)
                .padding(.top, 5)
                .accessibilityLabel(unseenLabel)
                .help(unseenLabel)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("\(pr.repo)#\(String(pr.number))").font(.caption).foregroundStyle(.secondary)
                    if let stack { StackLabel(stack: stack, key: pr.key) }
                    Spacer()
                    if model.isAwaitingSync(pr.key) {
                        ProgressView().controlSize(.mini).help(
                            model.isRetryingSync(pr.key)
                                ? "A change made from here couldn't be read back from GitHub. Trying again."
                                : "Reading a change made from here back from GitHub."
                        )
                    }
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
                    Text(model.displayName(pr.author, host: pr.host)).font(.caption).foregroundStyle(.secondary)
                        .help("@\(pr.author)")
                    if pr.isDraft { Tag("draft") }
                    if pr.diffSummary?.touchesConfiguration == true {
                        Tag("config").help("This PR changes agent files or pipelines.")
                    }
                    ForEach(pr.labels.prefix(3), id: \.self) { Tag($0) }
                }
                HStack(spacing: 10) {
                    ChipView(chip: .of(overview, sessionOpen: sessionOpen))
                    if let mark = Approval.mark(overview) { ApprovedBadge(mark: mark, host: pr.host) }
                    BranchStatusBadge(pr: pr)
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
                if let brief = BriefStanding(overview).rowLine {
                    Label(brief, systemImage: "doc.text.magnifyingglass").font(.caption).foregroundStyle(.orange)
                        .help("From the Change Brief of its current content.")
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

/// Sets a row in under the pull request it is stacked on, a step for each one listed above it.
struct StackConnector: View {
    let depth: Int

    var body: some View {
        Image(systemName: "arrow.turn.down.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
            .frame(width: 12)
            .padding(.top, 2)
            // Deep stacks stop stepping in, so a narrow list keeps room for the title.
            .padding(.leading, CGFloat(min(depth, 4) - 1) * 14)
            .accessibilityHidden(true)
    }
}

/// Says in a few words where a pull request is in its stack, and in its tooltip the rest.
struct StackLabel: View {
    let stack: PRStack
    let key: String

    var body: some View {
        let parent = stack.member(key)?.parent.flatMap(stack.member)
        Label(parent.map { "on #\($0.number)" } ?? "stack of \(stack.members.count)", systemImage: "square.stack.3d.up")
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(stack.summary(of: key))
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

/// Moves while a session is going, wherever the pull request's state is shown.
struct WorkingIcon: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "progress.indicator")
            .symbolEffect(.variableColor.iterative.dimInactiveLayers.nonReversing, options: .repeat(.continuous), isActive: !reduceMotion)
            .accessibilityLabel("In progress")
    }
}

struct ChipView: View {
    let chip: PRChip

    var body: some View {
        HStack(spacing: 4) {
            if chip.isInProgress {
                WorkingIcon()
            }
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
        case .findingsReady, .interrupted: .orange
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
                    Text(updating(status.scope))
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

    private func updating(_ scope: Set<String>?) -> String {
        guard let scope else { return "Polling…" }
        let names = model.repoRecords.filter { scope.contains($0.key) }.map(\.name).sorted()
        return names.isEmpty ? "Updating…" : "Updating \(names.joined(separator: ", "))…"
    }
}
