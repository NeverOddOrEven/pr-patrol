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
                case .findings: PendingTab(title: "Findings")
                case .threads: ThreadsTab(overview: overview)
                case .runs: RunsTab(overview: overview)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("\(overview.pr.repo)#\(String(overview.pr.number))")
    }
}

private struct PendingTab: View {
    let title: String
    var body: some View {
        ContentUnavailableView(title, systemImage: "hammer", description: Text("Not built yet."))
    }
}

private struct OverviewTab: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview
    @State private var events: [EventRecord] = []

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
                            Text([event.actor, event.summary].compactMap { $0 }.joined(separator: ": "))
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task(id: overview) {
            events = (try? await model.services?.state.events(prKey: pr.key)) ?? []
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
        let threads = overview.pr.detail?.threads ?? []
        let tracked = Dictionary(overview.trackedThreads.map { ($0.threadId, $0) }, uniquingKeysWith: { first, _ in first })
        List(threads.filter { tracked[$0.id] != nil }) { thread in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Tag(origin(tracked[thread.id]?.origin))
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
        .overlay {
            if tracked.isEmpty {
                ContentUnavailableView("No tracked threads", systemImage: "bubble.left.and.bubble.right")
            }
        }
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
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
