import PRPatrolCore
import SwiftUI

struct TerminalTab: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview
    @State private var latest: RunRecord?
    @State private var confirmingEnd = false

    private var prKey: String { overview.id }

    var body: some View {
        let terminal = model.terminals.byPR[prKey]
        let session = model.activeSession(prKey)
        VStack(spacing: 0) {
            if let runID = terminal?.runID ?? session?.runID ?? latest?.id, let snapshot = model.findings[runID] {
                FindingsBanner(snapshot: snapshot)
            }
            if let terminal {
                toolbar(terminal)
                Divider()
                TerminalHost(session: terminal).padding(4)
            } else if model.preparing.contains(prKey) {
                ProgressView("Preparing the review…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let session, session.mode == .headless {
                headless(session)
            } else {
                idle
            }
        }
        .task(id: model.runsRevision) {
            latest = await model.runs(prKey: prKey).first
            if let latest { await model.loadFindings(runID: latest.id) }
        }
        .confirmationDialog("End this session?", isPresented: $confirmingEnd) {
            Button("End Session", role: .destructive) { model.endSession(prKey) }
        } message: {
            Text("The agent is stopped. Its transcript and any findings are kept.")
        }
    }

    private func toolbar(_ terminal: TerminalSession) -> some View {
        HStack {
            Text(terminal.isRunning ? "Session running" : "Session ended")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Find", systemImage: "magnifyingglass") { terminal.find() }
            Button("Smaller Text", systemImage: "textformat.size.smaller") { model.terminals.changeFontSize(by: -1) }
            Button("Larger Text", systemImage: "textformat.size.larger") { model.terminals.changeFontSize(by: 1) }
            if terminal.isRunning {
                Button("End Session", systemImage: "xmark.circle") { confirmingEnd = true }
            } else {
                Button("Close Tab", systemImage: "xmark") { model.terminals.close(prKey) }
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
                Spacer()
                Button("Cancel Run") { confirmingEnd = true }
            }
            .padding(8)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array((model.headlessOutput[session.runID] ?? []).enumerated()), id: \.offset) { _, line in
                        Text(line).font(.callout.monospaced()).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            .defaultScrollAnchor(.bottom)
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
            if let latest, latest.sessionId != nil, latest.endedAt != nil {
                Button("Continue in Terminal") { model.continueInTerminal(runID: latest.id, prKey: prKey) }
                    .disabled(overview.pr.state != .open)
            }
        }
    }
}
