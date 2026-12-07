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
            if let notice = model.sessionNotice {
                Banner(symbol: "info.circle", tint: .blue) {
                    Text(notice)
                } actions: {
                    Button("Dismiss") { model.sessionNotice = nil }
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

private struct OverviewTab: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview
    @State private var events: [EventRecord] = []
    @State private var briefing: ReviewBriefing?
    @State private var push: PushSummary?
    @State private var fix: FixWorktreeState?

    var body: some View {
        let pr = overview.pr
        Form {
            Section {
                Text(pr.title).font(.title2).textSelection(.enabled)
                LabeledContent("Author", value: model.identity(pr.author, host: pr.host))
                LabeledContent("Branch", value: "\(pr.headRef) → \(pr.baseRef)")
                if pr.state == .open { LabeledContent("Base") { BaseLine(pr: pr) } }
                LabeledContent("Head", value: shortSHA(pr.headSha))
                LabeledContent("Status") { ChipView(chip: .of(overview, sessionOpen: model.hasSession(pr.key))) }
                HStack {
                    ReviewButton(pr: pr)
                    FixFeedbackButton(pr: pr)
                    RebaseButton(pr: pr)
                    OpenSessionButton(pr: pr)
                    Button("Open on GitHub", systemImage: "safari") { model.openWeb(pr.url) }
                }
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
            if let body = pr.detail?.body, !body.isEmpty {
                Section("Description") { MarkdownView(source: body) }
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
        .task(id: overview) {
            events = (try? await model.services?.state.events(prKey: pr.key)) ?? []
            model.lookUpNames(events.compactMap(\.actor), host: pr.host)
            briefing = await model.defaultBriefing(prKey: pr.key)
            push = await model.pushSummary(prKey: pr.key)
        }
        .task(id: model.runsRevision) { fix = await model.fixWorktree(pr) }
    }

    private func names(_ list: [String]) -> String {
        list.isEmpty ? "None" : list.map { model.displayName($0, host: overview.pr.host) }.joined(separator: ", ")
    }
}

private struct ThreadsTab: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview
    @State private var replying: ReplyTarget?
    @State private var resolving: String?

    private struct ReplyTarget: Identifiable {
        var threadID: String
        var id: String { threadID }
    }

    var body: some View {
        let pr = overview.pr
        let tracked = Dictionary(overview.trackedThreads.map { ($0.threadId, $0) }, uniquingKeysWith: { first, _ in first })
        let threads = (pr.detail?.threads ?? []).filter { tracked[$0.id] != nil }
        let reviews = pr.isMine ? (pr.detail?.reviews ?? []).filter { shows($0) } : []
        let viewer = model.repoRecords.first { $0.key == pr.repoKey }?.viewerLogin ?? ""
        // On my own PRs the whole conversation counts; elsewhere, only where I'm mentioned.
        let conversation = (pr.detail?.comments ?? []).filter {
            pr.isMine || !viewer.isEmpty && $0.body.localizedCaseInsensitiveContains("@\(viewer)")
        }
        VStack(spacing: 0) {
        if FeedbackContext.openFeedback(in: pr.detail) > 0, pr.state == .open {
            HStack {
                Text("Every unresolved thread and review comment can be fixed in one session.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                FixFeedbackButton(pr: pr)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            Divider()
        }
        ScrollViewReader { proxy in
        List {
            if !threads.isEmpty {
                Section("Review threads") {
                    ForEach(threads) { thread in
                        row(thread, origin: tracked[thread.id]?.origin)
                            .id(thread.id)
                            .background(model.focusedThread == thread.id ? Color.accentColor.opacity(0.12) : .clear)
                    }
                }
            }
            if !reviews.isEmpty {
                Section("Reviews") {
                    ForEach(reviews) { review in
                        entry(review.author, tag: review.state.lowercased().replacingOccurrences(of: "_", with: " "),
                              body: review.body, date: review.submittedAt, url: review.url)
                    }
                }
            }
            if !conversation.isEmpty {
                Section("Conversation") {
                    ForEach(conversation) { comment in
                        entry(comment.author, tag: nil, body: comment.body, date: comment.createdAt, url: comment.url)
                    }
                }
            }
        }
        .overlay {
            if threads.isEmpty, reviews.isEmpty, conversation.isEmpty {
                ContentUnavailableView("No tracked threads", systemImage: "bubble.left.and.bubble.right")
            }
        }
        .onAppear { scroll(proxy) }
        .onChange(of: model.focusedThread) { scroll(proxy) }
        }
        }
        .sheet(item: $replying) { target in
            if let thread = overview.pr.detail?.threads.first(where: { $0.id == target.threadID }) {
                ReplySheet(prKey: overview.id, thread: thread)
            }
        }
        .confirmationDialog(
            "Resolve this thread on GitHub?",
            isPresented: .init(get: { resolving != nil }, set: { if !$0 { resolving = nil } }),
            presenting: resolving
        ) { id in
            Button("Resolve Thread") { model.resolveThread(prKey: overview.id, threadID: id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Others on the pull request see it as resolved straight away.")
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let id = model.focusedThread else { return }
        withAnimation { proxy.scrollTo(id, anchor: .center) }
    }

    private func shows(_ review: SubmittedReview) -> Bool {
        review.state != "PENDING" && (!review.body.isEmpty || review.state != "COMMENTED")
    }

    private func entry(_ author: String, tag: String?, body: String, date: Date?, url: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(model.displayName(author, host: overview.pr.host)).bold().help("@\(author)")
                if let tag { Tag(tag) }
                Spacer()
                if let date { Text(date, format: .dateTime.month().day().hour().minute()).font(.caption) }
                Button("Open") { model.openWeb(url) }.buttonStyle(.link)
            }
            if !preview(body).isEmpty { Text(preview(body)).lineLimit(3) }
        }
        .padding(.vertical, 3)
    }

    private func row(_ thread: ReviewThread, origin threadOrigin: ThreadOrigin?) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Tag(origin(threadOrigin))
                    Tag(thread.isResolved ? "resolved" : "open")
                    if thread.isOutdated { Tag("outdated") }
                    Text("\(thread.path)\(thread.line.map { ":\($0)" } ?? "")").font(.caption.monospaced())
                    Spacer()
                    if !thread.isResolved, overview.pr.state == .open, thread.comments.first?.databaseId != nil {
                        Button("Reply…") { replying = ReplyTarget(threadID: thread.id) }
                            .buttonStyle(.link)
                        Button("Resolve…") { resolving = thread.id }
                            .buttonStyle(.link)
                    }
                    Button("Open") { model.openWeb(thread.comments.last?.url ?? overview.pr.url) }
                        .buttonStyle(.link)
                }
                if let first = thread.comments.first {
                    Text("\(model.displayName(first.author, host: overview.pr.host)): \(preview(first.body))").lineLimit(2)
                }
                if thread.comments.count > 1, let last = thread.comments.last {
                    Text("↳ \(model.displayName(last.author, host: overview.pr.host)): \(preview(last.body))").lineLimit(2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 3)
    }

    private func origin(_ origin: ThreadOrigin?) -> String {
        switch origin {
        case .prpatrol: "PR Patrol"
        case .mine: "mine"
        case .mention: "mention"
        case .feedbackOnMyPR: "feedback"
        case nil: ""
        }
    }

    private func preview(_ body: String) -> String {
        body.replacing(/<!--.*?-->/.dotMatchesNewlines(), with: "")
            .replacing(/<\/?sub>/, with: "")
            .replacing(/\*\*([^*\n]+)\*\*/) { $0.output.1 }
            .trimmingCharacters(in: .whitespacesAndNewlines)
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
                    .help("Remove the branch worktree. The branch stays in PR Patrol's copy of the repository until the next session on it resets it.")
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


/// Writing a reply takes two steps: type it, then read exactly what will be sent and send it.
private struct ReplySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let prKey: String
    let thread: ReviewThread
    @State private var text = ""
    @State private var prepared: PostingService.ThreadReplyPreview?
    @State private var problem: String?
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The thread is someone's text, shown as plain text and nothing more.
            if let first = thread.comments.first {
                let host = model.overviews.first { $0.id == prKey }?.pr.host ?? ""
                Text("\(model.displayName(first.author, host: host)) wrote:").font(.caption.bold())
                ScrollView { Text(first.body).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 110)
                    .padding(6)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            }
            if let prepared {
                Text("This is exactly what will be posted to the thread, as you:").font(.headline)
                ScrollView { Text(prepared.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(minHeight: 80, maxHeight: 180)
                    .padding(6)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            } else {
                Text("Your reply").font(.headline)
                TextEditor(text: $text).font(.body).frame(minHeight: 100)
            }
            if let problem { Text(problem).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                if prepared != nil {
                    Button("Edit") { prepared = nil }
                    Button("Send Reply") { send() }
                        .buttonStyle(.borderedProminent)
                        .disabled(sending)
                } else {
                    Button("Review Reply") { prepare() }
                        .buttonStyle(.borderedProminent)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding()
        .frame(width: 520)
    }

    private func prepare() {
        Task {
            do {
                prepared = try await model.previewReply(prKey: prKey, threadID: thread.id, text: text)
                problem = nil
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func send() {
        guard let prepared else { return }
        sending = true
        Task {
            do {
                try await model.sendReply(prepared)
                dismiss()
            } catch {
                problem = "Couldn't send the reply: \(error.localizedDescription)"
                sending = false
            }
        }
    }
}
