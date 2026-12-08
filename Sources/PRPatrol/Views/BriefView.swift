import PRPatrolCore
import SwiftUI

/// Overview's Brief: the newest Change Brief written for the pull request (SPEC §11).
struct BriefSection: View {
    @Environment(AppModel.self) private var model
    let overview: PROverview
    @State private var diff: UnifiedDiff?

    var body: some View {
        let standing = BriefStanding(overview)
        let pr = overview.pr
        let snapshot = standing.run.flatMap { model.briefs[$0.id] }
        Section {
            if pr.isMine, model.splitPending[pr.key] == true {
                HStack {
                    Label("A split of this pull request has pull requests still to create.", systemImage: "square.stack.3d.up")
                    Spacer()
                    Button("Create Stack…") { Task { await model.openCreateStack(pr.key) } }
                        .disabled(model.activeSession(pr.key) != nil)
                }
            }
            if standing.writing {
                Label { Text("Writing the brief…") } icon: { ProgressView().controlSize(.small) }
                    .foregroundStyle(.secondary)
            } else if standing.newestWroteNone {
                HStack {
                    Text(standing.run == nil ? "No review has written a brief yet." : "The latest review wrote no brief.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    ReviewButton(pr: pr)
                }
            }
            if let run = standing.run {
                if standing.stale {
                    HStack {
                        Label("Brief of \(shortSHA(run.headSha)) · changed since", systemImage: "clock.arrow.circlepath")
                            .foregroundStyle(.orange)
                        Spacer()
                        if let compare = FindingLinks.compare(prURL: pr.url, from: run.headSha, to: pr.headSha) {
                            Button("Compare on GitHub") { model.openWeb(compare.absoluteString) }
                        }
                    }
                }
                if standing.running {
                    Label("Review still running", systemImage: "hourglass").foregroundStyle(.secondary)
                }
                if let document = snapshot?.document {
                    BriefContent(run: run, document: document, diff: diff, pr: pr)
                } else if let snapshot, let problem = snapshot.problem {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("brief.json can't be used.").bold()
                        Text(problem).font(.callout).textSelection(.enabled)
                        Button("Ask the Agent to Fix It…") { model.askToFix(snapshot) }
                            .help("Shows exactly what would be sent to the agent. Nothing is typed until you confirm.")
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        } header: {
            HStack {
                Text("Brief")
                Spacer()
                if let run = standing.run {
                    Text("\(run.harnessId) · \(run.startedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } footer: {
            if standing.run != nil {
                Text("The agent's reading of the pull request, which is untrusted. The review itself still covers the whole diff.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: standing.run?.id) {
            guard let run = standing.run else { diff = nil; return }
            await model.loadBrief(runID: run.id)
            diff = await model.briefDiff(run)
        }
        .task(id: "\(pr.key) \(pr.headSha) \(model.activeSession(pr.key) != nil)") {
            if pr.isMine { await model.loadSplitPending(pr.key) }
        }
    }
}

/// The brief itself, in the order SPEC §11 gives.
private struct BriefContent: View {
    @Environment(AppModel.self) private var model
    let run: RunRecord
    let document: BriefDocument
    let diff: UnifiedDiff?
    let pr: PRRecord

    var body: some View {
        let claims = document.claims.filter { $0.status != .implemented } + document.claims.filter { $0.status == .implemented }
        let order = document.readingOrder
        let uncovered = diff.map { BriefMap.uncovered(by: document.map, in: $0) } ?? []
        let seen = model.briefSeen[run.id] ?? []
        VStack(alignment: .leading, spacing: 10) {
            BriefText(document.overview)
            if !claims.isEmpty {
                part("Claims", summary: claimsSummary, expanded: !document.notFound.isEmpty || !document.partial.isEmpty) {
                    ForEach(claims) { claim in
                        BriefItem(locations: claim.locations, diff: diff, run: run, pr: pr) {
                            HStack(alignment: .firstTextBaseline) {
                                Tag(claim.status.label).foregroundStyle(claim.status == .implemented ? Color.secondary : Color.orange)
                                Text(claim.claim)
                            }
                        } detail: {
                            Text(claim.source).font(.caption).foregroundStyle(.secondary)
                            if !claim.evidence.isEmpty { BriefText(claim.evidence) }
                        }
                    }
                }
            }
            if !order.isEmpty || !uncovered.isEmpty {
                part("Change map", summary: "\(order.count) group\(order.count == 1 ? "" : "s") in reading order", expanded: true) {
                    ForEach(order.filter { !$0.skimmable }) { group in mapGroup(group) }
                    let skimmable = order.filter(\.skimmable)
                    if !skimmable.isEmpty {
                        DisclosureGroup("Skimmable: \(skimmable.count) group\(skimmable.count == 1 ? "" : "s")") {
                            ForEach(skimmable) { group in mapGroup(group) }
                        }
                    }
                    if !uncovered.isEmpty, let diff {
                        DisclosureGroup {
                            ForEach(uncovered, id: \.self) { part in UncoveredPart(part: part, diff: diff) }
                        } label: {
                            Label("Not in the agent's map: \(uncovered.count) part\(uncovered.count == 1 ? "" : "s") of the diff",
                                  systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                                .help("Changes no group of the map points at. Read them too: an incomplete map can't hide code.")
                        }
                    }
                }
            }
            if !document.unclaimed.isEmpty {
                part("Unclaimed changes", summary: "\(document.unclaimed.count) nothing mentions", expanded: true) {
                    ForEach(document.unclaimed) { item in
                        BriefItem(locations: item.locations, diff: diff, run: run, pr: pr) { Text(item.change) } detail: { EmptyView() }
                    }
                }
            }
            if !document.verify.isEmpty {
                let open = document.verify.count { !seen.contains($0.id) }
                part("Verify yourself", summary: open == 0 ? "all looked at" : "\(open) not looked at yet", expanded: true) {
                    ForEach(document.verify) { item in
                        BriefItem(
                            locations: item.locations, diff: diff, run: run, pr: pr,
                            onOpen: { model.markBriefSeen(runID: run.id, itemID: item.id) }
                        ) {
                            HStack(alignment: .firstTextBaseline) {
                                Image(systemName: seen.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(seen.contains(item.id) ? Color.green : Color.secondary)
                                    .help(seen.contains(item.id) ? "Looked at" : "Not looked at yet: open it to mark it")
                                Text(item.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                                Tag(item.why.label)
                                Text(item.what)
                            }
                        } detail: { EmptyView() }
                    }
                }
            }
            if !document.questions.isEmpty {
                part("Questions for the author", summary: "\(document.questions.count)", expanded: true) {
                    ForEach(document.questions) { item in
                        BriefItem(locations: item.locations, diff: diff, run: run, pr: pr) { Text(item.question) } detail: { EmptyView() }
                    }
                }
            }
            if let split = document.split {
                part("Proposed split", summary: "\(split.parts.count) parts", expanded: true) {
                    BriefText(split.reason)
                    ForEach(Array(split.parts.enumerated()), id: \.offset) { index, part in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(index + 1). \(part.title)").bold()
                            if !part.summary.isEmpty { Text(part.summary) }
                            Text(part.groups.map { id in document.group(id).map { "\(id) \($0.title)" } ?? id }.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    DisclosureGroup("For the author's agent") {
                        Text(split.prompt).font(.callout.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if pr.isMine { SplitIntoStackButton(pr: pr, briefRun: run.id) }
                }
            }
        }
    }

    private var claimsSummary: String {
        var parts = ["\(document.claims.count)"]
        if !document.notFound.isEmpty { parts.append("\(document.notFound.count) not found") }
        if !document.partial.isEmpty { parts.append("\(document.partial.count) partial") }
        return parts.joined(separator: " · ")
    }

    private func mapGroup(_ group: BriefGroup) -> some View {
        BriefItem(locations: group.locations, diff: diff, run: run, pr: pr) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(group.order).").font(.caption.monospaced()).foregroundStyle(.secondary)
                Text(group.title)
                if group.skimmable { Tag("skimmable") }
            }
        } detail: {
            if !group.note.isEmpty { BriefText(group.note).foregroundStyle(.secondary) }
        }
    }

    private func part<Content: View>(
        _ title: String, summary: String, expanded: Bool, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        BriefPart(title: title, summary: summary, initiallyExpanded: expanded, content: content)
    }
}

private struct BriefPart<Content: View>: View {
    let title: String
    let summary: String
    let initiallyExpanded: Bool
    @ViewBuilder let content: () -> Content
    @State private var expanded: Bool?

    var body: some View {
        DisclosureGroup(isExpanded: Binding(get: { expanded ?? initiallyExpanded }, set: { expanded = $0 })) {
            VStack(alignment: .leading, spacing: 6, content: content).padding(.top, 4)
        } label: {
            HStack {
                Text(title).bold()
                Text(summary).foregroundStyle(.secondary)
            }
        }
    }
}

/// An entry of the brief that expands into the code it points at.
private struct BriefItem<Label: View, Detail: View>: View {
    @Environment(AppModel.self) private var model
    let locations: [BriefLocation]
    let diff: UnifiedDiff?
    let run: RunRecord
    let pr: PRRecord
    var onOpen: (() -> Void)?
    @ViewBuilder let label: () -> Label
    @ViewBuilder let detail: () -> Detail
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                detail()
                ForEach(Array(locations.enumerated()), id: \.offset) { _, location in place(location) }
            }
            .padding(.top, 2)
        } label: {
            label()
        }
        .onChange(of: expanded) { _, open in if open { onOpen?() } }
    }

    @ViewBuilder
    private func place(_ location: BriefLocation) -> some View {
        let excerpts = diff.map { BriefMap.excerpts(for: location, in: $0) } ?? []
        let note = diff.flatMap { BriefMap.note(for: location.path, in: $0) }
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(location.label).font(.caption.monospaced()).textSelection(.enabled)
                if diff != nil, excerpts.isEmpty, note == nil { Tag("not in the diff") }
                if let note { Tag(note) }
                Spacer()
                if let line = githubLine(location, excerpts: excerpts),
                   let url = FindingLinks.github(prURL: pr.url, path: location.path, line: line, sha: run.headSha) {
                    Button("Open on GitHub") { model.openWeb(url.absoluteString) }
                }
                if model.editorFile(path: location.path, pr: pr) != nil {
                    Button("Open in Editor") { model.openInEditor(path: location.path, pr: pr, runID: run.id) }
                }
            }
            .buttonStyle(.link)
            ForEach(Array(excerpts.enumerated()), id: \.offset) { _, excerpt in ExcerptView(excerpt: excerpt) }
        }
    }

    /// Only the new side has a line to open at.
    private func githubLine(_ location: BriefLocation, excerpts: [HunkExcerpt]) -> Int? {
        guard location.side == .right else { return nil }
        return location.startLine ?? location.line ?? excerpts.first?.rows.first { $0.new != nil }?.new
    }
}

/// A part of the diff that no group of the map points at.
private struct UncoveredPart: View {
    let part: DiffPart
    let diff: UnifiedDiff

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(part.path).font(.caption.monospaced()).textSelection(.enabled)
                if let note = BriefMap.note(for: part.path, in: diff) { Tag(note) }
            }
            if let excerpt = BriefMap.excerpt(of: part, in: diff) { ExcerptView(excerpt: excerpt) }
        }
    }
}

/// Text from the brief, which comes from an agent that read untrusted content: Markdown under the description's limits.
private struct BriefText: View {
    @Environment(AppModel.self) private var model
    let source: String

    init(_ source: String) { self.source = source }

    var body: some View {
        Text(SafeMarkdown.attributed(source))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.openURL, OpenURLAction { url in
                model.openWeb(url.absoluteString)
                return .handled
            })
    }
}

extension BriefClaim.Status {
    var label: String {
        switch self {
        case .implemented: "implemented"
        case .partial: "partial"
        case .notFound: "not found"
        }
    }
}
