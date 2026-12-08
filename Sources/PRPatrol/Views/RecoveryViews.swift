import PRPatrolCore
import SwiftUI

/// Shows what would be typed into the agent's session. It goes only when asked.
struct FixItSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: FixItRequest

    var body: some View {
        let live = model.hasLiveSession(runID: request.runID)
        VStack(alignment: .leading, spacing: 10) {
            Text(live ? "This will be typed into the agent's session:" : "This session has ended.").font(.headline)
            if live {
                ScrollView { Text(request.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(minHeight: 80, maxHeight: 200)
                    .padding(6)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                Text("It is typed as a single line and sent with Return, as if you had written it. The agent may then rewrite \(request.file.rawValue).")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Continue the run in a terminal first, then ask again from the banner.").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                if live {
                    Button("Send to Agent") {
                        model.sendFix(request)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("Continue in Terminal") {
                        dismiss()
                        model.continueInTerminal(runID: request.runID, prKey: request.prKey)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding()
        .frame(width: 520)
    }
}

/// Confirms a batch: how many, which harness and agent, and what happens to the findings.
struct BatchSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: BatchRequest
    @State private var harnessID = ""
    @State private var agent: AgentKind?
    @State private var postMode: PostMode = .triage
    @State private var chosen: Set<String>

    init(request: BatchRequest) {
        self.request = request
        _chosen = State(initialValue: Set(request.isStack ? request.choices.filter(\.chosen).map(\.key) : request.prKeys))
    }

    private var harnesses: [Harness] { model.library.entries.compactMap(\.harness) }

    private var reviewed: [String] { request.prKeys.filter(chosen.contains) }

    private var summary: String {
        let count = reviewed.count
        let what = count == 1 ? "1 pull request" : "\(count) pull requests"
        return request.isStack
            ? "\(what) in this stack will be reviewed in the background, a few at a time. Each review is shown the pull requests stacked above it."
            : "\(what) will be reviewed in the background, a few at a time."
    }

    private func title(_ key: String) -> String {
        model.overviews.first { $0.id == key }.map { "\($0.pr.repo)#\($0.pr.number)  \($0.pr.title)" } ?? key
    }

    var body: some View {
        let defaultAgent = model.config.agents.defaultAgent
        Form {
            Section {
                Text(summary)
                Picker("Harness", selection: $harnessID) {
                    Text("Each repository's default").tag("")
                    ForEach(harnesses, id: \.id) { Text($0.name).tag($0.id) }
                }
                Picker("Tool", selection: Binding(get: { agent ?? defaultAgent }, set: { agent = $0 })) {
                    ForEach(model.toolChoices(selected: agent ?? defaultAgent), id: \.self) { Text(model.toolLabel($0)).tag($0) }
                }
                Picker("When they finish", selection: $postMode) {
                    Text("Hold findings for me to pick (triage)").tag(PostMode.triage)
                    Text("Create a pending review (pending)").tag(PostMode.pending)
                    Text("Post a review straight away (comment)").tag(PostMode.comment)
                }
            }
            if postMode == .comment {
                Text("Findings will be posted to GitHub without you reading them first.").foregroundStyle(.orange)
            }
            if request.isStack {
                Section {
                    ForEach(request.choices) { choice in
                        Toggle(isOn: Binding(
                            get: { chosen.contains(choice.key) },
                            set: { if $0 { chosen.insert(choice.key) } else { chosen.remove(choice.key) } }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title(choice.key)).lineLimit(1)
                                if let note = choice.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                } header: {
                    Text("Pull requests")
                } footer: {
                    Text("Approved pull requests aren't chosen to start with. Each one left out still reaches the others' reviews as part of the stack.")
                }
            } else {
                Section("Pull requests") {
                    ForEach(request.prKeys, id: \.self) { key in
                        Text(title(key)).lineLimit(1)
                    }
                }
            }
            if !request.skipped.isEmpty {
                Section {
                    ForEach(request.skipped) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title(item.key)).lineLimit(1)
                            Text(item.reason).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Not reviewed")
                } footer: {
                    Text("Each review still sees these as part of the stack.")
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 460)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(reviewed.count == 1 ? "Review" : "Review \(reviewed.count)") {
                    dismiss()
                    model.reviewBatch(BatchReview(
                        prKeys: reviewed, harnessID: harnessID.isEmpty ? nil : harnessID, agent: agent, postMode: postMode,
                        // Review Stack says each review is shown the stack, whatever the repository's own setting.
                        stackAware: request.isStack ? true : nil
                    ))
                }
                .disabled(reviewed.isEmpty)
            }
        }
    }
}

/// Chooses which pull requests of a stack one Fix Stack session fixes, and with which tool.
struct StackFixSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: StackFixRequest
    @State private var agent: AgentKind?
    @State private var chosen: Set<String>

    init(request: StackFixRequest) {
        self.request = request
        _chosen = State(initialValue: Set(request.plan.chosen))
    }

    private var fixed: [String] { request.plan.choices.map(\.key).filter(chosen.contains) }

    private func title(_ key: String) -> String {
        model.overviews.first { $0.id == key }.map { "\($0.pr.repo)#\($0.pr.number)  \($0.pr.title)" } ?? key
    }

    var body: some View {
        let defaultAgent = model.config.agents.defaultAgent
        Form {
            Section {
                Text("One session asks you about the open feedback on the chosen pull requests until nothing is unclear, "
                    + "checking what the pull requests above each already deal with. Then it fixes each on its own branch, "
                    + "from the bottom of the stack up, and pushes each once you agree. Afterwards GitHub rebases the pull "
                    + "requests stacked on any it pushed.")
                Picker("Tool", selection: Binding(get: { agent ?? defaultAgent }, set: { agent = $0 })) {
                    ForEach(model.toolChoices(selected: agent ?? defaultAgent), id: \.self) { Text(model.toolLabel($0)).tag($0) }
                }
            }
            Section {
                ForEach(request.plan.choices) { choice in
                    Toggle(isOn: Binding(
                        get: { chosen.contains(choice.key) },
                        set: { if $0 { chosen.insert(choice.key) } else { chosen.remove(choice.key) } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title(choice.key)).lineLimit(1)
                            if let note = choice.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            } header: {
                Text("Pull requests")
            } footer: {
                Text("Only the chosen ones are changed. Choose one without feedback when a fix belongs in it. The rest of "
                    + "the stack is there to read.")
            }
            if !request.plan.skipped.isEmpty {
                Section("Not fixed") {
                    ForEach(request.plan.skipped) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title(item.key)).lineLimit(1)
                            Text(item.reason).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 460)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(fixed.count == 1 ? "Fix" : "Fix \(fixed.count)") {
                    dismiss()
                    model.fixStack(fixed, overrides: SettingsOverride(agent: agent))
                }
                .disabled(fixed.isEmpty || fixed.contains { model.hasSession($0) })
                .help(fixed.contains { model.hasSession($0) } ? "A chosen pull request already has a session. End it first." : "")
            }
        }
    }
}

/// The headless runs waiting for a free place, in order.
struct QueuePanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.queuedRuns.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Waiting for a free place").font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(model.queuedRuns) { run in
                    HStack {
                        Text("\(run.position)").monospacedDigit().foregroundStyle(.secondary)
                        Text(title(run.prKey)).lineLimit(1)
                        Spacer()
                        Button("Cancel") { model.cancelQueued(run) }.buttonStyle(.link)
                    }
                    .font(.callout)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
        }
    }

    private func title(_ key: String) -> String {
        model.overviews.first { $0.id == key }.map { "\($0.pr.repo)#\($0.pr.number)  \($0.pr.title)" } ?? key
    }
}
