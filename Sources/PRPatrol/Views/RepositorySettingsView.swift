import PRPatrolCore
import SwiftUI

struct RepositorySettings: View {
    @Environment(AppModel.self) private var model
    @State private var editing: RepositoryDraft?
    @State private var removing: RepositoryConfig?
    @State private var checks: [String: String] = [:]

    var body: some View {
        Section("Repositories") {
            if model.config.repositories.isEmpty {
                Text("None yet.").foregroundStyle(.secondary)
            }
            ForEach(model.config.repositories, id: \.key) { repository in
                let record = model.repoRecords.first { $0.key == repository.key }
                LabeledContent {
                    Button("Check Access") {
                        checks[repository.key] = "Checking…"
                        Task { checks[repository.key] = await model.checkAccess(repository) }
                    }
                    Button("Edit…") { editing = RepositoryDraft(repository) }
                    Button("Remove", role: .destructive) { removing = repository }
                } label: {
                    Text(repository.name + (repository.enabled ? "" : " (disabled)"))
                    Text(status(repository, record))
                        .font(.caption)
                        .foregroundStyle(record?.lastError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                    if let check = checks[repository.key] {
                        Text(check).font(.caption).textSelection(.enabled)
                    }
                }
            }
            Button("Add Repository…") { editing = RepositoryDraft(host: model.config.github.hosts.first?.host ?? "github.com") }
        }
        .sheet(item: $editing) { RepositoryEditor(draft: $0) }
        .confirmationDialog(
            "Remove \(removing?.name ?? "")?",
            isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { repository in
            Button("Remove", role: .destructive) {
                let key = repository.key
                model.update { $0.repositories.removeAll { $0.key == key } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It stops being polled. Local history is kept.")
        }
    }

    private func status(_ repository: RepositoryConfig, _ record: RepoRecord?) -> String {
        if let error = record?.lastError { return error }
        guard let record, record.lastPollAt != nil else { return "\(repository.host) · not polled yet" }
        let permission = record.viewerPermission?.lowercased() ?? "unknown"
        return "\(repository.host) · signed in as \(record.viewerLogin ?? "?") · \(permission) access"
    }
}

extension RepositoryConfig {
    nonisolated var key: String { RepoRef(self).key }
}

struct RepositoryDraft: Identifiable {
    let id = UUID()
    /// Nil for a repository being added.
    var originalKey: String?
    var repository: RepositoryConfig

    init(_ repository: RepositoryConfig) {
        originalKey = repository.key
        self.repository = repository
    }

    init(host: String) {
        repository = RepositoryConfig(name: "", host: host)
    }
}

struct RepositoryEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: RepositoryDraft
    @State private var required = ""
    @State private var excluded = ""
    @State private var authors = ""
    @State private var excludedPaths = ""
    @State private var directories = ""
    @State private var urls = ""
    @State private var allowedCommands = ""
    @State private var deniedCommands = ""
    /// How many pull requests turning autopilot on would review now, while that is being asked.
    @State private var backlog: Int?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Repository", text: $draft.repository.name, prompt: Text("owner/repo"))
                Picker("Host", selection: $draft.repository.host) {
                    ForEach(model.config.github.hosts, id: \.host) { Text($0.host).tag($0.host) }
                }
                Toggle("Enabled", isOn: $draft.repository.enabled)
                Toggle("Muted", isOn: $draft.repository.muted)
                    .help("Stays listed, with no badge and no notification.")
                Toggle("Stack-aware reviews", isOn: $draft.repository.stackAware)
                    .help("Show a review of a stacked pull request the ones stacked above it, and post what they fix as fixed later in the stack.")
                Section("Eligibility for other people's PRs") {
                    TextField("Required labels", text: $required)
                    Picker("Needs", selection: $draft.repository.labelMatch) {
                        Text("all of them").tag(LabelMatch.all)
                        Text("any of them").tag(LabelMatch.any)
                    }
                    TextField("Excluded labels", text: $excluded)
                    Toggle("Skip drafts", isOn: $draft.repository.skipDrafts)
                    TextField("Skip authors", text: $authors)
                }
                if !leftOut.isEmpty {
                    Section("Left out right now") {
                        ForEach(leftOut) { overview in
                            LabeledContent("#\(String(overview.pr.number)) \(String(overview.pr.title.prefix(40)))") {
                                Text(overview.pr.exclusion ?? "not eligible").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("Review") {
                    Picker("Harness for Review", selection: $draft.repository.defaultHarness) {
                        Text("The default (\(model.config.review.defaultHarness))").tag(String?.none)
                        let ids = model.library.entries.map(\.id)
                        if let chosen = draft.repository.defaultHarness, !ids.contains(chosen) {
                            Text("\(chosen) (not found)").tag(String?.some(chosen))
                        }
                        ForEach(model.library.entries, id: \.id) { entry in
                            Text(entry.harness?.name ?? entry.id).tag(String?.some(entry.id))
                        }
                    }
                    TextField("Excluded paths", text: $excludedPaths)
                }
                roundsSection
                autopilotSection
                permissionsSection
                Text("Separate list entries with commas. Per-repository tool and model overrides (agentOverrides) are edited in config.yaml.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(draft.repository.name.isEmpty)
            }
            .padding()
        }
        .confirmationDialog(
            "Autopilot will review \(backlog ?? 0) pull request\(backlog == 1 ? "" : "s") now",
            isPresented: .init(get: { backlog != nil }, set: { if !$0 { backlog = nil } }), titleVisibility: .visible
        ) {
            Button("Turn On Autopilot") { commit() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every pull request of \(draft.repository.name) that nobody has reviewed and whose content has settled becomes a "
                + "review at once, a few at a time. Findings are posted as you unless the gate holds them.")
        }
        .frame(width: 480, height: 640)
        .onAppear {
            required = draft.repository.requiredLabels.joined(separator: ", ")
            excluded = draft.repository.excludedLabels.joined(separator: ", ")
            authors = draft.repository.skipAuthors.joined(separator: ", ")
            excludedPaths = draft.repository.pathExcludes.joined(separator: ", ")
            let permissions = draft.repository.permissions
            directories = permissions.directories?.joined(separator: ", ") ?? ""
            urls = permissions.urls?.joined(separator: ", ") ?? ""
            allowedCommands = permissions.allowedCommands?.joined(separator: ", ") ?? ""
            deniedCommands = permissions.deniedCommands?.joined(separator: ", ") ?? ""
        }
    }

    /// How many rounds on one of PR Patrol's threads here before it says "Talk to the author".
    private var roundsSection: some View {
        let global = model.config.review.talkToAuthorAfter
        return Section {
            Toggle("Own limit on rounds", isOn: Binding(
                get: { draft.repository.talkToAuthorAfter != nil },
                set: { draft.repository.talkToAuthorAfter = $0 ? global : nil }
            ))
            if let rounds = draft.repository.talkToAuthorAfter {
                Stepper("Answer for \(rounds) rounds", value: Binding(
                    get: { rounds }, set: { draft.repository.talkToAuthorAfter = $0 }
                ), in: 1...20)
            }
        } header: {
            Text("Answers")
        } footer: {
            Text("After this many rounds on one of PR Patrol's threads, no more answers are drafted until you reply by hand. The default is \(global).")
        }
    }

    private var autopilotSection: some View {
        let global = model.config.autopilot
        return Section {
            Toggle("Review pull requests automatically", isOn: $draft.repository.autopilot.enabled)
                .help("Reviews other people's pull requests once their content has settled, and posts what they find.")
            if draft.repository.autopilot.enabled {
                Toggle("Own settle time", isOn: Binding(
                    get: { draft.repository.autopilot.settleHours != nil },
                    set: { draft.repository.autopilot.settleHours = $0 ? global.settleHours : nil }
                ))
                if let hours = draft.repository.autopilot.settleHours {
                    Stepper("Unchanged for \(hours.formatted()) hours", value: Binding(
                        get: { hours }, set: { draft.repository.autopilot.settleHours = $0 }
                    ), in: 0...168, step: 0.5)
                }
                Toggle("Own reply settle time", isOn: Binding(
                    get: { draft.repository.autopilot.replySettleMinutes != nil },
                    set: { draft.repository.autopilot.replySettleMinutes = $0 ? global.replySettleMinutes : nil }
                ))
                if let minutes = draft.repository.autopilot.replySettleMinutes {
                    Stepper("Replies quiet for \(minutes.formatted()) minutes", value: Binding(
                        get: { minutes }, set: { draft.repository.autopilot.replySettleMinutes = $0 }
                    ), in: 0...1_440, step: 5)
                }
                Picker("Gate", selection: $draft.repository.autopilot.gate) {
                    Text("The default (\(global.gate ? "on" : "off"))").tag(Bool?.none)
                    Text("On: hold findings in Ready to Post").tag(Bool?.some(true))
                    Text("Off: post them").tag(Bool?.some(false))
                }
                Picker("Harness", selection: $draft.repository.autopilot.harness) {
                    Text("This repository's harness for Review").tag(String?.none)
                    let ids = model.library.entries.map(\.id)
                    if let chosen = draft.repository.autopilot.harness, !ids.contains(chosen) {
                        Text("\(chosen) (not found)").tag(String?.some(chosen))
                    }
                    ForEach(model.library.entries, id: \.id) { entry in
                        Text(entry.harness?.name ?? entry.id).tag(String?.some(entry.id))
                    }
                }
                Picker("Tool", selection: $draft.repository.autopilot.agent) {
                    Text("This repository's tool").tag(AgentKind?.none)
                    ForEach(AgentKind.allCases, id: \.self) { Text(model.toolLabel($0)).tag(AgentKind?.some($0)) }
                }
                Picker("Permissions", selection: $draft.repository.autopilot.permissions.mode) {
                    Text("The default (\(global.permissions.mode.title))").tag(PermissionMode?.none)
                    ForEach(PermissionMode.allCases, id: \.self) { Text($0.title).tag(PermissionMode?.some($0)) }
                }
                Picker("Sandbox commands", selection: $draft.repository.autopilot.permissions.sandbox) {
                    Text("The default (\(global.permissions.sandbox ? "on" : "off"))").tag(Bool?.none)
                    Text("On").tag(Bool?.some(true))
                    Text("Off").tag(Bool?.some(false))
                }
                AutomaticPermissionsNotes(automatic: model.config.automaticPermissions(for: draft.repository), agents: [automaticTool])
            }
        } header: {
            Text("Autopilot")
        } footer: {
            Text("An automatic review never has looser permissions than a review you start here: of this and the permissions below, the tighter applies.")
        }
    }

    /// The tool its automatic reviews run, which the harness they review with can decide.
    private var automaticTool: AgentKind {
        let harness = draft.repository.autopilot.harness ?? model.config.defaultHarness(for: draft.repository)
        return model.config.automaticAgent(
            for: draft.repository, harness: model.library.entries.compactMap(\.harness).first { $0.id == harness }?.defaults.override
        )
    }

    private var permissionsSection: some View {
        let global = model.config.agents.permissions
        let own = draft.repository.permissions
        func followed(_ values: [String], _ own: [String]?) -> Text {
            if own?.isEmpty == true { return Text("none for this repository, as config.yaml says") }
            return Text(values.isEmpty ? "none, as in Settings" : values.joined(separator: ", "))
        }
        return Section {
            Picker("Mode", selection: $draft.repository.permissions.mode) {
                Text("The default (\(global.mode.title))").tag(PermissionMode?.none)
                ForEach(PermissionMode.allCases, id: \.self) { Text($0.title).tag(PermissionMode?.some($0)) }
            }
            Picker("Sandbox commands", selection: $draft.repository.permissions.sandbox) {
                Text("The default (\(global.sandbox ? "on" : "off"))").tag(Bool?.none)
                Text("On").tag(Bool?.some(true))
                Text("Off").tag(Bool?.some(false))
            }
            TextField("Extra folders", text: $directories, prompt: followed(global.directories, own.directories))
            TextField("Websites", text: $urls, prompt: followed(global.urls, own.urls))
            TextField("Allowed commands", text: $allowedCommands, prompt: followed(global.allowedCommands, own.allowedCommands))
            TextField("Denied commands", text: $deniedCommands, prompt: followed(global.deniedCommands, own.deniedCommands))
        } header: {
            Text("Permissions")
        } footer: {
            Text("An empty field, like Mode's default, follows Settings → Tools. \((draft.repository.permissions.mode ?? global.mode).explanation)")
        }
    }

    /// Empty follows the global setting, unless the repository's own list was already empty: config.yaml can give
    /// a repository none where Settings has some, and an empty field is all that can show here.
    private func override(_ text: String, replacing current: [String]?) -> [String]? {
        let values = commaList(text)
        return values.isEmpty && current?.isEmpty != true ? nil : values
    }

    /// Open pull requests this repository's rules keep out of the review queue, and why.
    private var leftOut: [PROverview] {
        guard draft.originalKey != nil else { return [] }
        let key = draft.repository.key
        return model.overviews.filter { $0.pr.repoKey == key && $0.pr.state == .open && !$0.pr.eligible && !$0.pr.isMine }
    }

    private func list(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Asks first when this turns autopilot on for a repository that has pull requests it would review at once.
    private func save() {
        let wasOn = draft.originalKey.flatMap { key in model.config.repositories.first { $0.key == key } }?.autopilot.enabled ?? false
        guard draft.repository.autopilot.enabled, !wasOn, let key = draft.originalKey else { return commit() }
        Task {
            let count = await model.autopilotBacklog(forRepositoryKey: key)
            if count > 0 { backlog = count } else { commit() }
        }
    }

    private func commit() {
        var repository = draft.repository
        repository.name = repository.name.trimmingCharacters(in: .whitespaces)
        repository.requiredLabels = list(required)
        repository.excludedLabels = list(excluded)
        repository.skipAuthors = list(authors)
        repository.pathExcludes = list(excludedPaths)
        let permissions = repository.permissions
        repository.permissions.directories = override(directories, replacing: permissions.directories)
        repository.permissions.urls = override(urls, replacing: permissions.urls)
        repository.permissions.allowedCommands = override(allowedCommands, replacing: permissions.allowedCommands)
        repository.permissions.deniedCommands = override(deniedCommands, replacing: permissions.deniedCommands)
        let saved = repository
        let original = draft.originalKey
        model.update { config in
            if let original, let index = config.repositories.firstIndex(where: { RepoRef($0).key == original }) {
                config.repositories[index] = saved
            } else {
                config.repositories.append(saved)
            }
        }
        dismiss()
    }
}
