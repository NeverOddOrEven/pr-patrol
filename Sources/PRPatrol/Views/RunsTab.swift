import PRPatrolCore
import SwiftUI

struct RunsTab: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview
    @State private var runs: [RunRecord] = []
    @State private var files: [String: RunFiles] = [:]

    var body: some View {
        List(runs) { run in
            RunRow(
                overview: overview, run: run, isActive: model.activeSessions.contains { $0.runID == run.id },
                isLatest: run.id == runs.first?.id, files: files[run.id] ?? RunFiles()
            )
        }
        .overlay {
            if runs.isEmpty {
                ContentUnavailableView("No runs yet", systemImage: "play.circle")
            }
        }
        .task(id: model.runsRevision) {
            runs = await model.runs(prKey: overview.id)
            files = RunFiles.find(for: runs, model: model)
        }
    }
}

/// What a run row shows from the disk, read once each time the runs are, and not each time a row is drawn.
private struct RunFiles {
    var harnessEdited = false
    var worktree: URL?
    var directory: URL?

    static func find(for runs: [RunRecord], model: AppModel) -> [String: RunFiles] {
        var edited: [String: Bool] = [:]
        var files: [String: RunFiles] = [:]
        for (index, run) in runs.enumerated() {
            let key = "\(run.harnessId) \(run.harnessSha)"
            let harnessEdited = edited[key] ?? model.harnessChanged(since: run)
            edited[key] = harnessEdited
            files[run.id] = RunFiles(
                harnessEdited: harnessEdited, worktree: index == 0 ? model.worktree(prKey: run.prKey) : nil,
                directory: model.runDirectory(run)
            )
        }
        return files
    }
}

private struct RunRow: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview
    let run: RunRecord
    let isActive: Bool
    /// The worktree holds only the latest run's checkout.
    let isLatest: Bool
    let files: RunFiles
    @State private var showsRecord = false
    @State private var confirmingDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(run.harnessId).bold()
                Tag(run.agent.rawValue)
                Tag(run.mode.rawValue)
                Tag(status)
                if files.harnessEdited { Tag("harness edited").help("The harness has been edited since this run.") }
                Spacer()
                Text(run.startedAt, format: .dateTime.month().day().hour().minute())
                if let ended = run.endedAt {
                    Text(Duration.seconds(ended.timeIntervalSince(run.startedAt)), format: .time(pattern: .minuteSecond))
                        .monospacedDigit()
                }
            }
            Text(details).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            if let error = run.error {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(4).textSelection(.enabled).help(error)
            }
            if let worktree = files.worktree {
                FolderPath.worktree(worktree)
            }
            if let directory = files.directory {
                FolderPath(
                    title: "Run files", url: directory,
                    explanation: "What this run was given and produced, with secrets removed: the prompt, context, "
                        + "findings, transcript and launch line. Kept after the worktree is gone."
                )
            }
            HStack {
                if isActive {
                    Button("Show") { model.detailTab = .terminal }
                    Button("Cancel") { model.cancelRun(run) }
                } else {
                    if run.sessionId != nil {
                        Button("Continue in Terminal") { model.continueInTerminal(runID: run.id, prKey: run.prKey) }
                            .disabled(overview.pr.state != .open)
                    }
                    if run.status == .failed || run.status == .cancelled {
                        Button("Retry") { model.reviewAgain(run.id) }
                            .disabled(overview.pr.state != .open)
                        Button("Retry with…") { model.retryWithOptions(run) }
                            .disabled(overview.pr.state != .open)
                    }
                }
                Button(showsRecord ? "Hide Setup" : "Show Setup") { showsRecord.toggle() }
                if !isActive {
                    Button("Delete…") { confirmingDelete = true }
                        .help("Delete this run and its files.")
                }
            }
            .buttonStyle(.link)
            if showsRecord {
                let logs = model.runLogs(run)
                if let errors = logs.errors { LogExcerpt(title: "End of the error output", text: errors) }
                if let transcript = logs.transcript { LogExcerpt(title: "End of the transcript", text: transcript) }
                let record = model.runRecord(run)
                if record.launch == nil && record.instructions == nil {
                    Text("This run was made before its setup was kept.").font(.caption).foregroundStyle(.secondary)
                }
                if let launch = record.launch { LaunchDetail(launch: launch) }
                if let instructions = record.instructions {
                    InstructionDetail(analysis: instructions.analysis, expected: instructions.expected, agent: run.agent)
                }
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Delete Run…") { confirmingDelete = true }.disabled(isActive)
        }
        .confirmationDialog("Delete this run?", isPresented: $confirmingDelete) {
            Button("Delete Run", role: .destructive) { model.deleteRun(run) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deletionMessage)
        }
    }

    private var deletionMessage: String {
        var parts = ["Its record, its kept files and its findings that weren't posted are deleted, and it can't be continued in a terminal."]
        parts.append("Comments already on GitHub stay there, and dismissed findings stay dismissed.")
        if isLatest { parts.append("The worktree is removed too; the next review checks it out again.") }
        parts.append("\(AgentAdapters.adapter(for: run.agent).displayName)'s own history of the conversation isn't touched.")
        return parts.joined(separator: " ")
    }

    private var status: String {
        switch run.status {
        case .findingsReady: "findings ready"
        default: run.status.rawValue
        }
    }

    private var details: String {
        var parts = ["@\(shortSHA(run.headSha))", "model \(run.modelRequested ?? "CLI default")"]
        if let reported = run.modelReported { parts.append("reported \(reported)") }
        parts.append("effort \(run.effort)")
        parts.append("context \(run.context)")
        parts.append("post \(run.postMode.rawValue)")
        return parts.joined(separator: " · ")
    }
}


/// The last of a log, as plain text.
private struct LogExcerpt: View {
    let title: String
    let text: String

    var body: some View {
        DisclosureGroup(title) {
            ScrollView {
                Text(text).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 160)
        }
        .font(.caption)
    }
}
