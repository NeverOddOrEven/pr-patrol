import PRPatrolCore
import SwiftUI

struct FindingsTab: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview
    @State private var runs: [RunRecord] = []
    @State private var records: [FindingRecord] = []
    @State private var minimum = Severity.nit
    @State private var editing: Editing?
    @State private var confirmingReplies: String?

    /// What the editor was opened on, which a rewrite doesn't change under it.
    private struct Editing: Identifiable {
        var runID: String
        var original: ReviewFinding
        var shown: ReviewFinding
        var id: String { original.id }
    }

    private var run: RunRecord? {
        runs.first { $0.id == model.shownRun } ?? runs.first { model.findings[$0.id]?.document != nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let run, let document = model.findings[run.id]?.document {
                header(run, document)
                Divider()
                list(run, document)
            } else {
                ContentUnavailableView(
                    "No findings", systemImage: "checklist",
                    description: Text("Findings appear here once a review writes them.")
                )
            }
        }
        .task(id: model.runsRevision) {
            runs = await model.runs(prKey: overview.id)
            for run in runs.prefix(10) { await model.loadFindings(runID: run.id) }
            if let run { records = await model.findingRecords(runID: run.id) }
        }
        .task(id: run?.id) {
            guard let run else { return }
            records = await model.findingRecords(runID: run.id)
            if model.posts[run.id]?.preview == nil { model.loadPreview(run.id) }
        }
        .sheet(item: $editing) { editing in
            FindingEditor(finding: editing.shown) { edited in
                model.triage(editing.runID, about: editing.original) { $0.edits[edited.id] = edited }
            }
        }
        .confirmationDialog(
            "Reply to and resolve the fixed threads?",
            isPresented: .init(get: { confirmingReplies != nil }, set: { if !$0 { confirmingReplies = nil } }),
            presenting: confirmingReplies
        ) { runID in
            Button("Send Replies") { model.sendReplies(runID) }
            Button("Cancel", role: .cancel) {}
        } message: { runID in
            let moved = model.posts[runID]?.preview?.headMoved == true
            Text("Others see them as soon as they're sent." + (moved ? " The pull request has moved since this review." : ""))
        }
        .sheet(isPresented: showingPayload) {
            if let run, let preview = model.posts[run.id]?.preview {
                PayloadSheet(preview: preview)
            }
        }
    }

    private var showingPayload: Binding<Bool> {
        Binding(
            get: { run.map { model.posts[$0.id]?.showingPayload == true && model.posts[$0.id]?.preview != nil } ?? false },
            set: { value in if let run { model.posts[run.id]?.showingPayload = value } }
        )
    }

    private func header(_ run: RunRecord, _ document: FindingsDocument) -> some View {
        let state = model.posts[run.id]
        let preview = state?.preview
        let candidates = runs.filter { model.findings[$0.id]?.document != nil }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Run", selection: Binding(get: { run.id }, set: { model.shownRun = $0 })) {
                    ForEach(candidates) { item in
                        Text("\(item.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(item.harnessId) · @\(shortSHA(item.headSha))")
                            .tag(item.id)
                    }
                }
                Picker("Show", selection: $minimum) {
                    ForEach(Severity.allCases, id: \.self) { Text($0 == .nit ? "all" : "\($0.rawValue) and up").tag($0) }
                }
                .fixedSize()
            }
            HStack {
                Tag("post mode: \(run.postMode.rawValue)")
                if let preview { Text(counts(preview.plan)).foregroundStyle(.secondary) }
                Spacer()
                if state?.isBusy == true || preview == nil && state?.note == nil { ProgressView().controlSize(.small) }
                Button("Refresh", systemImage: "arrow.clockwise") { model.loadPreview(run.id) }
                    .labelStyle(.iconOnly)
                Button("Preview Payload") { model.posts[run.id]?.showingPayload = true }
                    .disabled(preview == nil)
                if run.status == .findingsReady {
                    Button("Nothing to Post") { model.closingWithoutPosting = run.id }
                        .disabled(state?.isBusy == true)
                        .help("Close these findings without sending anything. The pull request counts as reviewed.")
                }
                if let preview, run.postMode == .pending, preview.plan.review == nil, !preview.plan.replies.isEmpty {
                    Button("Send Replies…") { confirmingReplies = run.id }
                        .disabled(state?.isBusy == true)
                        .help("Submit your pending review first.")
                } else {
                    Button(run.postMode == .triage ? "Post Selected" : run.postMode == .pending ? "Create Pending Review" : "Post") {
                        model.post(run.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(preview == nil || preview?.plan.isEmpty == true || state?.isBusy == true)
                }
            }
            if let preview, preview.headMoved {
                Label("The pull request has moved to \(shortSHA(preview.currentHead)).", systemImage: "arrow.triangle.branch")
                    .foregroundStyle(.orange)
            }
            if preview?.hasPendingReview == true {
                Label("You have a pending review on this pull request. Submit or delete it before posting.", systemImage: "pencil.circle")
                    .foregroundStyle(.orange)
            }
            if let note = state?.note {
                Text(note).font(.callout).textSelection(.enabled)
            }
        }
        .padding(8)
    }

    private func counts(_ plan: PostingPlan) -> String {
        plan.isEmpty ? "Nothing left to send" : "\(plan.inlineCount) inline · \(plan.bodyCount) in body · \(plan.replies.count) fixed"
    }

    private func list(_ run: RunRecord, _ document: FindingsDocument) -> some View {
        let preview = model.posts[run.id]?.preview
        let planned = Dictionary((preview?.plan.findings ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let limit = Severity.allCases.firstIndex(of: minimum) ?? 0
        let triage = model.posts[run.id]?.triage.current(for: document) ?? Triage()
        let originals = Dictionary(document.findings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let shown = document.findings.map { triage.edits[$0.id] ?? $0 }
            .filter { (Severity.allCases.firstIndex(of: $0.severity) ?? 0) <= limit }
        let files = Dictionary(grouping: shown, by: \.path)
        return List {
            if !document.summary.isEmpty {
                Section("Summary") {
                    Text(SafeMarkdown.attributed(document.summary)).textSelection(.enabled)
                        .environment(\.openURL, OpenURLAction { url in
                            model.openWeb(url.absoluteString)
                            return .handled
                        })
                }
            }
            ForEach(files.keys.sorted(), id: \.self) { path in
                Section(path) {
                    ForEach(files[path] ?? []) { finding in
                        let item = planned[finding.id]
                        let original = originals[finding.id] ?? finding
                        FindingRow(
                            finding: finding, planned: item,
                            record: records.first { $0.findingId == finding.id && (item == nil || $0.fingerprint == item?.fingerprint) },
                            selection: run.postMode == .triage
                                ? selection(run.id, finding: original, included: !triage.excludedFindings.contains(finding.id))
                                : nil,
                            edit: run.postMode == .triage
                                ? { editing = Editing(runID: run.id, original: original, shown: finding) } : nil
                        )
                    }
                }
            }
            if !document.resolutions.isEmpty {
                Section("Earlier findings") {
                    ForEach(document.resolutions, id: \.threadId) { resolution in
                        resolutionRow(run, resolution, preview)
                    }
                }
            }
        }
    }

    private func selection(_ runID: String, finding: ReviewFinding, included: Bool) -> Binding<Bool> {
        Binding(
            get: { included },
            set: { included in
                model.triage(runID, about: finding) {
                    if included { $0.excludedFindings.remove(finding.id) } else { $0.excludedFindings.insert(finding.id) }
                }
            }
        )
    }

    private func resolutionRow(_ run: RunRecord, _ resolution: ThreadResolution, _ preview: PostingPreview?) -> some View {
        let thread = overview.pr.detail?.threads.first { $0.id == resolution.threadId }
        let reply = preview?.plan.replies.first { $0.threadID == resolution.threadId }
        let ignored = preview?.plan.ignored.first { $0.id == resolution.threadId }
        let excluded = model.posts[run.id]?.triage.excludedResolutions.contains(resolution.threadId) == true
        return HStack(alignment: .top) {
            if run.postMode == .triage, reply != nil || excluded {
                Toggle("Reply and resolve", isOn: Binding(
                    get: { !excluded },
                    set: { included in
                        model.triage(run.id) {
                            if included {
                                $0.excludedResolutions.remove(resolution.threadId)
                            } else {
                                $0.excludedResolutions.insert(resolution.threadId)
                            }
                        }
                    }
                ))
                .labelsHidden()
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Tag(resolution.status.rawValue.replacingOccurrences(of: "_", with: " "))
                    if let thread { Text("\(thread.path)\(thread.line.map { ":\($0)" } ?? "")").font(.caption.monospaced()) }
                    Spacer()
                    Text(reply != nil ? "will reply and resolve" : ignored?.reason ?? "").font(.caption).foregroundStyle(.secondary)
                }
                Text(resolution.evidence).textSelection(.enabled)
            }
        }
    }
}

private struct FindingRow: View {
    let finding: ReviewFinding
    let planned: PlannedFinding?
    let record: FindingRecord?
    let selection: Binding<Bool>?
    let edit: (() -> Void)?
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .top) {
            if let selection {
                Toggle("Include", isOn: selection).labelsHidden()
            }
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 6) {
                    section("Problem", finding.problem)
                    section("Consequence", finding.consequence)
                    section("Recommendation", finding.recommendation)
                    if let suggestion = finding.suggestion {
                        Text(suggestion).font(.callout.monospaced()).textSelection(.enabled)
                            .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                    }
                    if let edit { Button("Edit…", action: edit) }
                }
                .padding(.top, 4)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(CommentRenderer.emoji(finding.severity)) \(finding.finding)")
                    HStack(spacing: 6) {
                        Text("line \(planned?.line ?? finding.line)").font(.caption.monospaced())
                        if planned?.anchor?.corrected == true, planned?.line != finding.line {
                            Tag("moved from line \(finding.line)")
                        }
                        Tag(finding.category)
                        Tag(status)
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            VStack(alignment: .leading) {
                Text(title).font(.caption.bold())
                Text(text).textSelection(.enabled)
            }
        }
    }

    private var status: String {
        if let record {
            switch record.status {
            case .posted: return "posted inline"
            case .overflow: return "posted in the body"
            case .skipped: return "skipped"
            case .duplicate: return "skipped: already on the PR"
            case .dismissed: return "skipped: dismissed earlier"
            case .triagedOut: break
            }
        }
        switch planned?.placement {
        case .inline: return "inline"
        case .body(let reason):
            switch reason {
            case .unanchored: return "body: quote not found"
            case .outsideDiff: return "body: outside the diff"
            case .excludedPath: return "body: excluded path"
            case .belowSeverity: return "body: below minimum severity"
            case .overLimit: return "body: over the inline limit"
            }
        case .skipped(let reason):
            switch reason {
            case .duplicate: return "skipped: already on the PR"
            case .dismissed: return "skipped: dismissed earlier"
            case .alreadyPosted: return "already posted"
            case .triagedOut: return "not selected"
            case .noRoom: return "didn't fit: post again to send it"
            }
        case nil: return "…"
        }
    }
}

private struct FindingEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var finding: ReviewFinding
    let save: (ReviewFinding) -> Void

    var body: some View {
        Form {
            Picker("Severity", selection: $finding.severity) {
                ForEach(Severity.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            TextField("Finding", text: $finding.finding)
            field("Problem", $finding.problem)
            field("Consequence", $finding.consequence)
            field("Recommendation", $finding.recommendation)
            field("Suggestion", Binding(
                get: { finding.suggestion ?? "" },
                set: { finding.suggestion = $0.isEmpty ? nil : $0 }
            ))
        }
        .formStyle(.grouped)
        .frame(width: 600, height: 560)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    save(finding)
                    dismiss()
                }
                .disabled(finding.finding.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        Section(title) {
            TextEditor(text: text).font(.body.monospaced()).frame(minHeight: 50)
        }
    }
}

private struct PayloadSheet: View {
    @Environment(\.dismiss) private var dismiss
    let preview: PostingPreview

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(preview.postMode == .pending
                 ? "The review is created pending. Replies are sent separately, after you confirm."
                 : "This is what Post sends.")
                .padding(10)
            ScrollView {
                Text(preview.payload)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
        }
        .frame(width: 720, height: 560)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(preview.payload, forType: .string)
                }
            }
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
}
