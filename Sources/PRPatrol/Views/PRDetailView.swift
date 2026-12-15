import PRPatrolCore
import SwiftUI

enum DetailTab: String, CaseIterable, Identifiable {
    case overview = "Overview", terminal = "Terminal", findings = "Findings", threads = "Threads", runs = "Runs"
    var id: String { rawValue }
}

struct PRDetailView: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            Picker("View", selection: $model.detailTab) {
                ForEach(DetailTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(8)
            if model.isAwaitingSync(overview.id) {
                SyncStrip(paused: !model.pollStatus.inhibitors.isEmpty, retrying: model.isRetryingSync(overview.id))
            }
            if let notice = model.sessionNotice {
                Banner(symbol: "info.circle", tint: .blue) {
                    Text(notice)
                } actions: {
                    Button("Dismiss") { model.sessionNotice = nil }
                }
            }
            ForEach(model.stackFollowUps.filter { $0.prKey == overview.id || $0.moved.contains(overview.id) }) { followUp in
                Banner(symbol: "arrow.triangle.branch", tint: .orange) {
                    Text("A session pushed before PR Patrol quit.").bold()
                    Text("The pull requests stacked on \(model.followUpNumbers(followUp)) haven't been rebased onto what it pushed.")
                        .font(.callout)
                } actions: {
                    Button("Rebase Stacked PRs") { model.rebaseStack(after: followUp) }
                    Button("Leave Them") { model.dismissFollowUp(followUp) }
                }
            }
            if model.detailTab == .overview, model.pendingReviewWarnings.contains(overview.id) {
                Banner(symbol: "exclamationmark.triangle.fill", tint: .yellow) {
                    Text("You already have a pending review on this pull request.").bold()
                    Text("Posting stops until you submit or discard it on GitHub.").font(.callout)
                } actions: {
                    Button("Open on GitHub") { model.openWeb(overview.pr.url) }
                    Button("Dismiss") { model.pendingReviewWarnings.remove(overview.id) }
                }
            }
            Divider()
            Group {
                switch model.detailTab {
                case .overview: OverviewTab(overview: overview)
                case .terminal: TerminalTab(overview: overview)
                case .findings: FindingsTab(overview: overview)
                case .threads: ThreadsTab(overview: overview)
                case .runs: RunsTab(overview: overview)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("\(overview.pr.repo)#\(String(overview.pr.number))")
    }
}

/// Says the pull request was just changed on GitHub from here, and is being read back.
private struct SyncStrip: View {
    let paused: Bool
    /// A read has failed, and another follows.
    let retrying: Bool

    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text(
                paused ? "Changed on GitHub. It will be read back when polling resumes."
                    : retrying ? "Couldn't read the change back from GitHub. Trying again…"
                    : "Reading the change back from GitHub…"
            )
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }
}

private struct OverviewTab: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview
    @State private var events: [EventRecord] = []
    @State private var briefing: ReviewBriefing?
    @State private var push: PushSummary?
    @State private var fix: FixWorktreeState?

    var body: some View {
        let pr = overview.pr
        VSplitView {
            form(pr)
            // Outside the form, which is a lazy list: a long description in one, such as a table of files, can be
            // laid out again and again while scrolling up, and the app stops responding.
            if let body = pr.detail?.body, !body.isEmpty { DescriptionPane(source: body) }
        }
        .task(id: overview) {
            events = (try? await model.services?.state.events(prKey: pr.key)) ?? []
            model.lookUpNames(events.compactMap(\.actor), host: pr.host)
        }
        // These run git, so not again when only what's unseen or a run's status changes.
        .task(id: BriefingInputs(overview)) {
            briefing = await model.defaultBriefing(prKey: pr.key)
            push = await model.pushSummary(prKey: pr.key)
        }
        .task(id: model.runsRevision) { fix = await model.fixWorktree(pr) }
    }

    private func form(_ pr: PRRecord) -> some View {
        Form {
            BriefSection(overview: overview)
            Section {
                Text(pr.title).font(.title2).textSelection(.enabled)
                LabeledContent("Author", value: model.identity(pr.author, host: pr.host))
                LabeledContent("Branch", value: "\(pr.headRef) → \(pr.baseRef)")
                if pr.state == .open { LabeledContent("Base") { BaseLine(pr: pr) } }
                LabeledContent("Head", value: shortSHA(pr.headSha))
                LabeledContent("Status") {
                    HStack(spacing: 10) {
                        ChipView(chip: .of(overview, sessionOpen: model.hasSession(pr.key)))
                        if let mark = Approval.mark(overview) { ApprovedBadge(mark: mark, host: pr.host, named: true) }
                    }
                }
                HStack {
                    ReviewButton(pr: pr)
                    FixFeedbackButton(pr: pr)
                    RebaseButton(pr: pr)
                    OpenSessionButton(pr: pr)
                    if !pr.isMine { ApproveButton(overview: overview) }
                    Button("Open on GitHub", systemImage: "safari") { model.openWeb(pr.url) }
                }
            }
            if let stack = model.stacks[pr.key] {
                Section {
                    StackList(stack: stack, current: pr.key)
                } header: {
                    HStack {
                        Text("Stack")
                        Spacer()
                        Button("Review Stack…", systemImage: "square.stack.3d.up") { model.showStackReview(stack) }
                            .help("Review each eligible pull request in the stack, each shown the ones stacked above it. "
                                + "Approved ones aren't chosen to start with.")
                        Button("Fix Stack…", systemImage: "wrench.and.screwdriver") { model.showStackFix(stack) }
                            .help("Open one session that fixes the open feedback on the pull requests you choose in the "
                                + "stack, from the bottom up, checking what the ones above each already deal with.")
                            .disabled(model.repository(for: pr) == nil)
                    }
                }
            }
            if !overview.deferrals.isEmpty {
                StackFixesSection(overview: overview)
            }
            if let fix {
                FixSection(pr: pr, state: fix) { Task { self.fix = await model.fixWorktree(pr) } }
            }
            if let summary = pr.diffSummary, summary.touchesConfiguration {
                Section("Changes to configuration") {
                    if !summary.agentConfig.isEmpty {
                        LabeledContent("Agent files", value: summary.agentConfig.joined(separator: ", "))
                    }
                    if !summary.ci.isEmpty {
                        LabeledContent("Pipelines", value: summary.ci.joined(separator: ", "))
                    }
                }
            }
            if let push { PushSection(overview: overview, push: push) }
            if !pr.isMine, let briefing {
                Section("Review") {
                    LabeledContent("Defaults", value: "\(briefing.harnessName) · \(briefing.defaults)")
                    BriefingView(briefing: briefing)
                }
            }
            if pr.isMine {
                let standing = ReviewStanding(pr)
                Section("Review status") {
                    LabeledContent("Approvals", value: names(standing.approvals))
                    LabeledContent("Changes requested", value: names(standing.changesRequested))
                    LabeledContent("Open threads", value: String(standing.openThreads))
                }
            }
            if !events.isEmpty {
                Section("Activity") {
                    ForEach(events.reversed()) { event in
                        LabeledContent {
                            Text(event.createdAt, format: .dateTime.month().day().hour().minute())
                        } label: {
                            let actor = event.actor.map { model.displayName($0, host: pr.host) }
                            let text = Text([actor, event.summary].compactMap { $0 }.joined(separator: ": "))
                            if let thread = event.threadId {
                                // The entry opens the conversation it is about.
                                Button {
                                    model.focusedThread = thread
                                    model.detailTab = .threads
                                } label: { text }
                                    .buttonStyle(.link)
                            } else {
                                text
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(minHeight: 200, idealHeight: 640)
        .layoutPriority(1)
    }

    private func names(_ list: [String]) -> String {
        list.isEmpty ? "None" : list.map { model.displayName($0, host: overview.pr.host) }.joined(separator: ", ")
    }
}

private struct DescriptionPane: View {
    let source: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Description").font(.headline).padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
            ScrollView {
                MarkdownView(source: source).padding(12)
            }
        }
        .frame(minHeight: 160)
    }
}

/// What the briefing and the push summary are made from.
private struct BriefingInputs: Equatable {
    let pr: PRRecord
    let threads: [ThreadRecord]
    let runs: [String?]

    init(_ overview: PROverview) {
        pr = overview.pr
        threads = overview.trackedThreads
        runs = [overview.latestRun?.id, overview.pendingRun?.id]
    }
}

/// How the branch stands against its base, which every poll keeps current for an eligible pull request.
private struct BaseLine: View {
    let pr: PRRecord

    var body: some View {
        if let status = pr.branchStatus, status.describes(pr) {
            let text = Text(status.summary(base: pr.baseRef)).textSelection(.enabled)
            if status.hasConflicts {
                Label { text } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            } else if status.needsRebase {
                Label { text } icon: { Image(systemName: "arrow.trianglehead.branch").foregroundStyle(.orange) }
            } else {
                text
            }
        } else {
            Text(pr.eligible ? "Not checked yet" : "Not checked, as it isn't eligible for review. Open Session to see.")
                .foregroundStyle(.secondary)
        }
    }
}

/// Where sessions on the branch work, and whether anything in it would be lost.
private struct FixSection: View {
    @Environment(AppModel.self) private var model
    let pr: PRRecord
    let state: FixWorktreeState
    let refresh: () -> Void

    var body: some View {
        Section("Branch worktree") {
            FolderPath.fixWorktree(state.url)
            LabeledContent("Branch", value: "\(state.branch) @\(shortSHA(state.tip))")
            LabeledContent("Not committed", value: state.uncommitted.isEmpty ? "Nothing" : count(state.uncommitted.count, "file"))
            LabeledContent("Not pushed", value: unpushed)
            HStack {
                Button("Refresh", systemImage: "arrow.clockwise", action: refresh)
                    .help("Look at the branch worktree again.")
                Button("Discard…", systemImage: "trash") { model.askToDiscardFix(pr) }
                    .help("Remove the branch worktree. Commits that aren't pushed are kept in PR Patrol's copy of the repository, under refs/prpatrol/kept.")
                    .disabled(model.hasSession(pr.key))
            }
        }
    }

    private var unpushed: String {
        guard let commits = state.unpushed else { return "Can't tell: the pull request's head isn't in PR Patrol's copy" }
        return commits == 0 ? "Nothing" : commits == 1 ? "1 commit" : "\(commits) commits"
    }

    private func count(_ n: Int, _ noun: String) -> String { n == 1 ? "1 \(noun)" : "\(n) \(noun)s" }
}

/// What changed since the last review, and what became of the threads left behind.
private struct PushSection: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview
    let push: PushSummary

    var body: some View {
        Section("Since your review") {
            LabeledContent("Reviewed", value: "@\(shortSHA(push.reviewedSha)) → @\(shortSHA(push.currentSha))")
            if let changes = push.changes {
                LabeledContent("Files changed", value: changes.files.isEmpty ? "none" : String(changes.files.count) + (changes.truncated ? "+" : ""))
                ForEach(Array(changes.files.prefix(12).enumerated()), id: \.offset) { _, file in
                    Text("\(file.status)  \(file.oldPath.map { "\($0) → " } ?? "")\(file.path)")
                        .font(.caption.monospaced()).textSelection(.enabled)
                }
                if changes.files.count > 12 { Text("and \(changes.files.count - 12) more").font(.caption).foregroundStyle(.secondary) }
            } else {
                Text("The reviewed commit is no longer in the local copy, so the changed files can't be listed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(push.threads) { thread in
                LabeledContent("\(thread.path)", value: thread.label)
            }
            HStack {
                if let compare = push.compare { Button("Compare on GitHub") { model.openWeb(compare.absoluteString) } }
                if !push.threads.isEmpty {
                    Button("Re-check Earlier Findings") { model.recheck(overview.id) }
                        .help("A short review that only checks whether your earlier findings were fixed.")
                        .disabled(overview.pr.state != .open || model.preparing.contains(overview.id))
                }
            }
        }
    }
}

/// Findings posted as fixed later in the stack: which still wait for their fix, and which fixes may be gone.
struct StackFixesSection: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview

    var body: some View {
        let lost = overview.deferrals.filter { $0.status == .lost }
        let waiting = overview.deferrals.filter { $0.status == .active }
        Section("Fixed later in the stack") {
            ForEach(lost) { deferral in
                VStack(alignment: .leading, spacing: 2) {
                    Label("\(deferral.path): the fix in #\(deferral.laterNumber) may be gone", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    if let reason = deferral.lostReason { Text(reason).font(.caption).foregroundStyle(.secondary) }
                }
            }
            if !waiting.isEmpty {
                let numbers = Set(waiting.map(\.laterNumber)).sorted().map { "#\($0)" }.joined(separator: ", ")
                Text("\(waiting.count == 1 ? "1 finding waits" : "\(waiting.count) findings wait") for \(numbers).")
                    .foregroundStyle(.secondary)
            }
            if !lost.isEmpty {
                HStack {
                    Button("Re-check Earlier Findings") { model.recheck(overview.id) }
                        .help("A short review that says whether PR Patrol's open threads here are fixed.")
                    Button("Review Again") { model.review(overview.id) }
                        .help("A full review, which also looks again at findings posted in the review body.")
                }
            }
        }
    }
}

/// The pull requests stacked with this one, from the branch they all rest on upwards. Each other one is a way to it.
struct StackList: View {
    @Environment(AppModel.self) private var model
    let stack: PRStack
    let current: String

    var body: some View {
        let overviews = Dictionary(model.overviews.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        VStack(alignment: .leading, spacing: 6) {
            if let bottom = stack.members.first.flatMap({ overviews[$0.key] }) {
                Label(bottom.pr.baseRef, systemImage: "arrow.triangle.branch")
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .help("The branch the stack rests on.")
            }
            ForEach(stack.members) { member in
                HStack(spacing: 6) {
                    StackConnector(depth: member.depth + 1)
                    row(member, overview: overviews[member.key])
                }
            }
        }
    }

    @ViewBuilder private func row(_ member: PRStack.Member, overview: PROverview?) -> some View {
        let isCurrent = member.key == current
        let title = HStack(spacing: 6) {
            Text("#\(String(member.number))").monospacedDigit().foregroundStyle(.secondary)
            Text(member.title).lineLimit(1).fontWeight(isCurrent ? .semibold : .regular)
            if isCurrent { Tag("this one") }
        }
        HStack(spacing: 8) {
            if isCurrent {
                title
            } else {
                Button { model.show(member.key) } label: { title }
                    .buttonStyle(.link)
                    .help("Show #\(member.number), on `\(member.headRef)`.")
            }
            Spacer(minLength: 8)
            if let overview {
                BranchStatusBadge(pr: overview.pr).font(.caption)
                ChipView(chip: .of(overview, sessionOpen: model.hasSession(member.key)))
            }
        }
    }
}
