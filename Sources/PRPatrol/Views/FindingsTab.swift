import PRPatrolCore
import SwiftUI

struct FindingsTab: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview
    @State private var runs: [RunRecord] = []
    @State private var records: [FindingRecord] = []
    @State private var minimum = Severity.nit
    @State private var editing: Editing?
    @State private var sortByConfidence = false
    @State private var selected: String?
    @State private var dismissing: DismissRequest?
    @State private var answering: AnswerEdit?
    @State private var context = RowContext()

    /// A resolve answer to an author's reply, opened for rewriting. `drafted` is the answer as the agent wrote it.
    private struct AnswerEdit: Identifiable {
        var runID: String
        var threadID: String
        var drafted: String
        var current: String
        var id: String { runID + threadID }
    }

    private struct DismissRequest: Identifiable {
        var runID: String
        var findings: [PlannedFinding]
        var id: String { findings.map(\.id).joined(separator: ",") }
    }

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
            // The worktree may have changed with the runs.
            context.editorFiles = [:]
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
        .sheet(item: $answering) { request in
            AnswerEditor(drafted: request.drafted, text: request.current) { text in
                model.triage(request.runID) { $0.editReply(thread: request.threadID, drafted: request.drafted, to: text) }
            }
        }
        .sheet(item: $dismissing) { request in
            DismissSheet(count: request.findings.count) { reason in
                model.dismiss(request.runID, findings: request.findings, reason: reason)
            }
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
                        Text("\(item.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(item.harnessId) · @\(shortSHA(item.headSha))" + (item.trigger.isAutomatic ? " · \(item.trigger.title)" : ""))
                            .tag(item.id)
                    }
                }
                Picker("Show", selection: $minimum) {
                    ForEach(Severity.allCases, id: \.self) { Text($0 == .nit ? "all" : "\($0.rawValue) and up").tag($0) }
                }
                .fixedSize()
                Toggle("By confidence", isOn: $sortByConfidence).toggleStyle(.checkbox)
            }
            HStack {
                Tag("post mode: \(run.postMode.rawValue)")
                if let preview { Text(counts(preview.plan)).foregroundStyle(.secondary) }
                Spacer()
                if state?.isBusy == true || preview == nil && state?.note == nil { ProgressView().controlSize(.small) }
                Button("Refresh", systemImage: "arrow.clockwise") { model.loadPreview(run.id) }
                    .labelStyle(.iconOnly)
                    .help("Check the pull request on GitHub again and update what would be posted.")
                Button("Preview Payload") { model.posts[run.id]?.showingPayload = true }
                    .disabled(preview == nil)
                if run.status == .findingsReady {
                    Button("Nothing to Post") { model.closingWithoutPosting = run.id }
                        .disabled(state?.isBusy == true)
                        .help("Close these findings without sending anything. The pull request counts as reviewed.")
                }
                if let preview, run.postMode == .pending, preview.plan.review == nil, !preview.plan.replies.isEmpty {
                    Button("Send Replies") { model.sendReplies(run.id) }
                        .disabled(state?.isBusy == true)
                        .help("Reply to and resolve the fixed threads on GitHub now; others see them as soon as they're sent. "
                            + "Submit your pending review first."
                            + (preview.headMoved ? " The pull request has moved since this review." : ""))
                } else {
                    Button(model.interruptedPosts.contains(run.id) ? "Finish Posting"
                        : run.postMode == .triage ? "Post Selected" : run.postMode == .pending ? "Create Pending Review" : "Post") {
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
            if let warning = preview?.plan.safeguards.warning {
                Label("This \(warning).", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
            if preview?.hasPendingReview == true {
                Label("You have a pending review on this pull request. Submit or delete it before posting.", systemImage: "pencil.circle")
                    .foregroundStyle(.orange)
            }
            if let note = state?.note {
                Text(note).font(.callout).textSelection(.enabled)
            }
            if run.status == .findingsReady {
                Text(run.postMode == .comment && run.mode == .headless
                     ? "These were held back, so you can still leave findings out or dismiss them before posting."
                     : "Untick a finding to leave it out, or dismiss it so it isn't raised again on this pull request.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(8)
    }

    private func counts(_ plan: PostingPlan) -> String {
        plan.isEmpty ? "Nothing left to send"
            : "\(plan.inlineCount) inline · \(plan.bodyCount) in body · \(plan.replies.count) fixed"
                + (plan.briefCount > 0 ? " · \(plan.briefCount) from the brief" : "")
                + (plan.safeguards.changes.map { " · \($0)" } ?? "")
    }

    private func list(_ run: RunRecord, _ document: FindingsDocument) -> some View {
        let preview = model.posts[run.id]?.preview
        let planned = Dictionary((preview?.plan.findings ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let limit = Severity.allCases.firstIndex(of: minimum) ?? 0
        let triage = model.posts[run.id]?.triage.current(for: document) ?? Triage()
        let originals = Dictionary(document.findings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let shown = document.findings.map { triage.edits[$0.id] ?? $0 }
            .filter { (Severity.allCases.firstIndex(of: $0.severity) ?? 0) <= limit }
        let held = run.status == .findingsReady
        let dismissals = Dictionary(
            (model.dismissals[run.prKey] ?? []).map { ($0.fingerprint, $0) }, uniquingKeysWith: { first, _ in first }
        )
        let pr = overview.pr
        let recordsByFinding = Dictionary(grouping: records, by: \.findingId)

        func row(_ finding: ReviewFinding) -> some View {
            let item = planned[finding.id]
            let original = originals[finding.id] ?? finding
            let line = item?.line ?? finding.line
            return FindingRow(
                finding: finding, planned: item,
                record: recordsByFinding[finding.id]?.first { item == nil || $0.fingerprint == item?.fingerprint },
                excerpt: preview.flatMap { context.excerpt(for: finding, anchor: item?.anchor, in: $0) },
                confidence: Confidence(finding.confidence),
                isSelected: selected == finding.id,
                selection: held ? selection(run.id, finding: original, included: !triage.excludedFindings.contains(finding.id)) : nil,
                edit: held ? { editing = Editing(runID: run.id, original: original, shown: finding) } : nil,
                dismiss: held && item != nil ? { dismissing = DismissRequest(runID: run.id, findings: [item].compactMap { $0 }) } : nil,
                undo: item.flatMap { dismissals[$0.fingerprint]?.id }.map { id in { model.undoDismissal(run.id, id: id) } },
                onGitHub: finding.side == .right ? { model.openOnGitHub(finding, line: line, pr: pr, sha: run.headSha) } : nil,
                inEditor: context.inEditor(finding.path) { model.editorFile(path: $0, pr: pr) != nil }
                    ? { model.openInEditor(path: finding.path, pr: pr, runID: run.id) } : nil
            )
            .tag(finding.id)
        }

        let files = Dictionary(grouping: shown, by: \.path)
        // Most certain first; findings with no stated confidence follow, and ties keep the agent's order.
        let byConfidence = shown.enumerated().sorted {
            let (a, b) = (Confidence($0.element.confidence), Confidence($1.element.confidence))
            if a != b { return (a?.rawValue ?? -1) > (b?.rawValue ?? -1) }
            return $0.offset < $1.offset
        }.map(\.element)
        return List(selection: $selected) {
            if !document.summary.isEmpty {
                Section("Summary") {
                    Text(SafeMarkdown.attributed(document.summary)).textSelection(.enabled)
                        .environment(\.openURL, OpenURLAction { url in
                            model.openWeb(url.absoluteString)
                            return .handled
                        })
                }
            }
            if sortByConfidence {
                Section("By confidence") {
                    ForEach(byConfidence) { finding in row(finding) }
                }
            } else {
                ForEach(files.keys.sorted(), id: \.self) { path in
                    Section(path) {
                        ForEach(files[path] ?? []) { finding in row(finding) }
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
            if let entries = preview?.plan.brief, !entries.isEmpty {
                Section {
                    ForEach(entries) { entry in briefRow(run, entry, held: held) }
                } header: {
                    Text("From the brief")
                } footer: {
                    Text("Posted in the review body. They are the agent's reading of the description, so they can be left out but not edited.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        // Only while the list has focus, so letters typed elsewhere stay letters.
        .onKeyPress(characters: ["j", "k", "x", "e", "d"]) { press in
            keyPressed(press.characters, run: run, order: sortByConfidence ? byConfidence : shown.sorted { ($0.path, $0.line) < ($1.path, $1.line) },
                       held: held, originals: originals, planned: planned, triage: triage)
        }
    }

    private func keyPressed(
        _ key: String, run: RunRecord, order: [ReviewFinding], held: Bool, originals: [String: ReviewFinding],
        planned: [String: PlannedFinding], triage: Triage
    ) -> KeyPress.Result {
        let ids = order.map(\.id)
        switch key {
        case "j", "k":
            guard !ids.isEmpty else { return .ignored }
            let index = selected.flatMap { ids.firstIndex(of: $0) }
            let next = key == "j" ? (index.map { min($0 + 1, ids.count - 1) } ?? 0) : (index.map { max($0 - 1, 0) } ?? ids.count - 1)
            selected = ids[next]
            return .handled
        default:
            guard held, let id = selected, let shown = order.first(where: { $0.id == id }), let original = originals[id] else { return .ignored }
            switch key {
            case "x":
                model.triage(run.id, about: original) {
                    if $0.excludedFindings.contains(id) { $0.excludedFindings.remove(id) } else { $0.excludedFindings.insert(id) }
                }
            case "e":
                editing = Editing(runID: run.id, original: original, shown: shown)
            default:
                if let item = planned[id] { dismissing = DismissRequest(runID: run.id, findings: [item]) }
            }
            return .handled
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

    private func briefRow(_ run: RunRecord, _ entry: PlannedBriefEntry, held: Bool) -> some View {
        let excluded = entry.skipped == .triagedOut
        return HStack(alignment: .top) {
            if held, entry.skipped == nil || excluded {
                Toggle("Include", isOn: Binding(
                    get: { !excluded },
                    set: { included in
                        model.triage(run.id) {
                            if included { $0.excludedBrief.remove(entry.fingerprint) } else { $0.excludedBrief.insert(entry.fingerprint) }
                        }
                    }
                ))
                .labelsHidden()
                .help("Post this with the review. Untick to leave it out.")
            }
            VStack(alignment: .leading, spacing: 3) {
                switch entry.kind {
                case .mismatch(let claim):
                    HStack {
                        Tag(claim.status.label)
                        Text(claim.claim)
                    }
                    Text("From \(claim.source). \(claim.evidence)").font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                case .question(let question):
                    HStack {
                        Tag("question")
                        Text(question.question).textSelection(.enabled)
                    }
                }
                if let skipped = entry.skipped, skipped != .triagedOut {
                    Text(skipped == .repeated ? "already in one of your reviews" : "didn't fit: post again to send it")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func resolutionRow(_ run: RunRecord, _ resolution: ThreadResolution, _ preview: PostingPreview?) -> some View {
        let thread = overview.pr.detail?.threads.first { $0.id == resolution.threadId }
        let reply = preview?.plan.replies.first { $0.threadID == resolution.threadId }
        let ignored = preview?.plan.ignored.first { $0.id == resolution.threadId }
        let excluded = model.posts[run.id]?.triage.excludedResolutions.contains(resolution.threadId) == true
        return HStack(alignment: .top) {
            if run.status == .findingsReady, reply != nil || excluded {
                Toggle(resolution.status == .fixedLater ? "Reply" : "Reply and resolve", isOn: Binding(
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
                .help(resolution.status == .fixedLater
                    ? "Reply that a pull request stacked on this one deals with it, leaving the thread open. Untick to leave it as it is."
                    : "Reply to this thread and resolve it when posting. Untick to leave it as it is.")
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Tag(resolution.status.rawValue.replacingOccurrences(of: "_", with: " ") + (resolution.number.map { " in #\($0)" } ?? ""))
                    if let thread { Text("\(thread.path)\(thread.line.map { ":\($0)" } ?? "")").font(.caption.monospaced()) }
                    Spacer()
                    Text(reply.map { $0.resolve ? "will reply and resolve" : "will reply, leaving it open" } ?? ignored?.reason ?? "")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(resolution.evidence).textSelection(.enabled)
                // An answer to an author's reply goes with this resolution, in the "Fixed in" form.
                if let reply, let drafted = reply.drafted {
                    let shown = model.posts[run.id]?.triage.replyEdits[resolution.threadId] ?? drafted
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(reply.isEdited ? "Your answer to the author" : "Answer to the author").font(.caption.bold())
                            Text(shown).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Spacer()
                        if run.status == .findingsReady, !excluded {
                            Button("Edit…") {
                                answering = AnswerEdit(runID: run.id, threadID: resolution.threadId, drafted: drafted, current: shown)
                            }
                            .buttonStyle(.link)
                            .help("Say it in your own words. The agent's draft is kept beside it.")
                        }
                    }
                }
            }
        }
    }
}

/// Rewrites a resolve answer. Saving what the draft said, or nothing, goes back to the draft.
private struct AnswerEditor: View {
    @Environment(\.dismiss) private var dismiss
    let drafted: String
    @State var text: String
    let save: (String?) -> Void

    init(drafted: String, text: String, save: @escaping (String?) -> Void) {
        self.drafted = drafted
        _text = State(initialValue: text)
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Answer to the author").font(.headline)
            TextEditor(text: $text).font(.body).frame(minHeight: 110)
            Text("It posts as \"Fixed in <commit>: …\" with your words after it. The agent's draft: \(drafted)")
                .font(.caption).foregroundStyle(.secondary).lineLimit(3)
            if text.count > ThreadAnswer.replyLimit {
                Text("At most \(ThreadAnswer.replyLimit) characters; this has \(text.count).").foregroundStyle(.red).font(.caption)
            }
            HStack {
                Button("Use the Draft") { save(nil); dismiss() }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") { save(text); dismiss() }
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.count > ThreadAnswer.replyLimit)
            }
        }
        .padding()
        .frame(width: 480)
    }
}

/// What each row shows that takes work to find out, kept between redraws: a row is drawn again whenever the
/// selection or any choice changes.
private final class RowContext {
    private struct Excerpt {
        let finding: ReviewFinding
        let anchor: PRPatrolCore.Anchor?
        let heads: [String]
        let excerpt: HunkExcerpt?
    }

    private var excerpts: [String: Excerpt] = [:]
    var editorFiles: [String: Bool] = [:]

    func excerpt(for finding: ReviewFinding, anchor: PRPatrolCore.Anchor?, in preview: PostingPreview) -> HunkExcerpt? {
        let heads = [preview.runID, preview.reviewedHead, preview.currentHead]
        if let kept = excerpts[finding.id], kept.finding == finding, kept.anchor == anchor, kept.heads == heads {
            return kept.excerpt
        }
        let excerpt = FindingContext.excerpt(for: finding, anchor: anchor, in: preview.input.diff)
        excerpts[finding.id] = Excerpt(finding: finding, anchor: anchor, heads: heads, excerpt: excerpt)
        return excerpt
    }

    func inEditor(_ path: String, check: (String) -> Bool) -> Bool {
        if let known = editorFiles[path] { return known }
        let found = check(path)
        editorFiles[path] = found
        return found
    }
}

private struct FindingRow: View {
    let finding: ReviewFinding
    let planned: PlannedFinding?
    let record: FindingRecord?
    let excerpt: HunkExcerpt?
    let confidence: Confidence?
    let isSelected: Bool
    let selection: Binding<Bool>?
    let edit: (() -> Void)?
    let dismiss: (() -> Void)?
    let undo: (() -> Void)?
    let onGitHub: (() -> Void)?
    let inEditor: (() -> Void)?
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .top) {
            if let selection {
                Toggle("Include", isOn: selection).labelsHidden()
                    .help("Post this finding. Untick to leave it out.")
            }
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 6) {
                    if let excerpt { ExcerptView(excerpt: excerpt) }
                    if let later = finding.laterInStack {
                        section("Fixed later in the stack, in #\(later.number)", planned?.laterIgnored ?? later.evidence)
                    }
                    section("Problem", finding.problem)
                    section("Consequence", finding.consequence)
                    section("Recommendation", finding.recommendation)
                    if let suggestion = finding.suggestion {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Suggestion").font(.caption.bold())
                            ExcerptView(excerpt: HunkExcerpt(
                                header: "", rows: FindingContext.suggestionRows(quote: finding.quote, suggestion: suggestion),
                                cutBefore: false, cutAfter: false
                            ))
                        }
                    }
                    HStack {
                        if let edit { Button("Edit…", action: edit) }
                        if let dismiss { Button("Dismiss…", action: dismiss).help("Don't raise this again on this pull request.") }
                        if let onGitHub { Button("Open on GitHub", action: onGitHub) }
                        if let inEditor { Button("Open in Editor", action: inEditor) }
                    }
                    .buttonStyle(.link)
                }
                .padding(.top, 4)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(CommentRenderer.emoji(finding.severity)) \(finding.finding)")
                        .help("Severity: \(finding.severity.rawValue)")
                    HStack(spacing: 6) {
                        Text("line \(planned?.line ?? finding.line)").font(.caption.monospaced())
                        if planned?.anchor?.corrected == true, planned?.line != finding.line {
                            Tag("moved from line \(finding.line)")
                        }
                        Tag(finding.category)
                        if let confidence {
                            Tag("\(String(describing: confidence)) confidence")
                                .help(finding.confidence.map { String(format: "%.2f", $0) } ?? "")
                        }
                        Tag(status)
                        if let later = finding.laterInStack {
                            if let ignored = planned?.laterIgnored {
                                Tag("not taken as later in stack").help(ignored)
                            } else {
                                Tag("later in stack (#\(later.number))")
                                    .help("A pull request stacked on this one deals with it. \(later.evidence)")
                            }
                        }
                        if let undo { Button("Undo", action: undo).buttonStyle(.link).font(.caption) }
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 1)
        .background(isSelected ? Color.accentColor.opacity(0.06) : .clear)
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
            case .laterInStack: return "body: addressed later in the stack"
            }
        case .skipped(let reason):
            switch reason {
            case .duplicate: return "skipped: already on the PR"
            case .dismissed: return "skipped: dismissed earlier"
            case .alreadyPosted: return "already posted"
            case .triagedOut: return "not selected"
            case .dismissedByYou: return "skipped: you dismissed this"
            case .noRoom: return "didn't fit: post again to send it"
            case .belowFloor: return "below the confidence floor"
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


/// A few lines of diff, as plain text. The lines are the pull request's own, so nothing here is interpreted.
struct ExcerptView: View {
    let excerpt: HunkExcerpt

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if excerpt.cutBefore { Text("…").foregroundStyle(.secondary) }
            ForEach(Array(excerpt.rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 6) {
                    Text(number(row)).foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                    Text(sign(row) + row.text).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 4)
                .background(background(row))
                .overlay(alignment: .leading) {
                    if row.quoted { Rectangle().fill(Color.accentColor).frame(width: 2) }
                }
            }
            if excerpt.cutAfter { Text("…").foregroundStyle(.secondary) }
        }
        .font(.caption.monospaced())
        .textSelection(.enabled)
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 4))
    }

    private func number(_ row: HunkExcerpt.Row) -> String {
        (row.new ?? row.old).map(String.init) ?? ""
    }

    private func sign(_ row: HunkExcerpt.Row) -> String {
        switch row.kind {
        case .added: "+ "
        case .removed: "- "
        case .context: "  "
        }
    }

    private func background(_ row: HunkExcerpt.Row) -> Color {
        switch row.kind {
        case .added: .green.opacity(row.quoted ? 0.28 : 0.14)
        case .removed: .red.opacity(row.quoted ? 0.28 : 0.14)
        case .context: row.quoted ? Color.accentColor.opacity(0.18) : .clear
        }
    }
}

private struct DismissSheet: View {
    @Environment(\.dismiss) private var dismiss
    let count: Int
    let confirm: (String?) -> Void
    @State private var reason = ""

    var body: some View {
        Form {
            Text(count == 1 ? "Don't raise this finding again on this pull request?" : "Don't raise these \(count) findings again on this pull request?")
                .font(.headline)
            Text("Nothing is sent to GitHub. The finding returns if the code it quotes changes, and you can undo this from the Findings tab.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("Why (optional; the next review is told)", text: $reason)
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Dismiss") {
                    confirm(reason)
                    dismiss()
                }
            }
        }
    }
}
