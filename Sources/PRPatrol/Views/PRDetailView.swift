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

    var body: some View {
        let pr = overview.pr
        Form {
            Section {
                Text(pr.title).font(.title2).textSelection(.enabled)
                LabeledContent("Author", value: pr.author)
                LabeledContent("Branch", value: "\(pr.headRef) → \(pr.baseRef)")
                LabeledContent("Head", value: shortSHA(pr.headSha))
                LabeledContent("Status") { ChipView(chip: .of(overview, sessionOpen: model.hasSession(pr.key))) }
                HStack {
                    ReviewButton(pr: pr)
                    Button("Open on GitHub", systemImage: "safari") { model.openWeb(pr.url) }
                }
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
                Section("Description") { Text(body).textSelection(.enabled) }
            }
            if !events.isEmpty {
                Section("Activity") {
                    ForEach(events.reversed()) { event in
                        LabeledContent {
                            Text(event.createdAt, format: .dateTime.month().day().hour().minute())
                        } label: {
                            let text = Text([event.actor, event.summary].compactMap { $0 }.joined(separator: ": "))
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
            briefing = await model.defaultBriefing(prKey: pr.key)
        }
    }

    private func names(_ list: [String]) -> String {
        list.isEmpty ? "None" : list.joined(separator: ", ")
    }
}

private struct ThreadsTab: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview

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
                Text(author).bold()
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
                    Button("Open") { model.openWeb(thread.comments.last?.url ?? overview.pr.url) }
                        .buttonStyle(.link)
                }
                if let first = thread.comments.first {
                    Text("\(first.author): \(preview(first.body))").lineLimit(2)
                }
                if thread.comments.count > 1, let last = thread.comments.last {
                    Text("↳ \(last.author): \(preview(last.body))").lineLimit(2).foregroundStyle(.secondary)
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
