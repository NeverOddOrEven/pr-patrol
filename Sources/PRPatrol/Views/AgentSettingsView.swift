import PRPatrolCore
import SwiftUI

struct AgentSettings: View {
    @Environment(AppModel.self) private var model
    @State private var detections: [AgentKind: Detection] = [:]
    @State private var generation = 0

    var body: some View {
        Section {
            Picker("Default tool", selection: model.binding(\.agents.defaultAgent)) {
                ForEach(model.toolChoices(selected: model.config.agents.defaultAgent), id: \.self) { Text(model.toolLabel($0)).tag($0) }
            }
        } footer: {
            Text("Only installed tools can be chosen.")
        }
        PermissionSettings()
        ForEach(AgentKind.allCases, id: \.self) { kind in
            AgentSection(kind: kind, detection: detections[kind])
        }
        Section {
            Button("Re-detect") {
                Task {
                    await model.services?.discovery.reset()
                    generation += 1
                }
            }
            Button("Open config.yaml") { model.openConfigFile() }
        } footer: {
            Text("Extra arguments, timeouts, Cursor model slugs, and the effort levels of models PR Patrol doesn't know (modelEfforts) are edited in config.yaml.")
        }
        .task(id: Key(generation: generation, binaries: AgentKind.allCases.map { model.config.agents[$0].binary })) {
            await detect()
        }
    }

    private struct Key: Equatable {
        var generation: Int
        var binaries: [String]
    }

    private func detect() async {
        guard let discovery = model.services?.discovery else { return }
        detections = [:]
        for kind in AgentKind.allCases {
            do {
                let location = try await discovery.locate(kind, config: model.config.agents[kind])
                detections[kind] = .found(location)
                model.detectedAgents[kind] = DetectedAgent(
                    location: location, capabilities: await discovery.capabilities(kind, location: location)
                )
            } catch {
                detections[kind] = .missing(error.localizedDescription)
                model.detectedAgents[kind] = nil
            }
        }
        model.toolsDetected = true
    }
}

enum Detection: Equatable {
    case found(AgentLocation)
    case missing(String)
}

private struct AgentSection: View {
    @Environment(AppModel.self) private var model
    let kind: AgentKind
    let detection: Detection?
    @State private var testing = false
    @State private var result: String?

    var body: some View {
        let config = model.config.agents[kind]
        Section(title) {
            switch detection {
            case .found(let location):
                LabeledContent("Path") { Text(location.path).textSelection(.enabled) }
                LabeledContent("Version", value: location.version)
            case .missing(let reason):
                Label(reason, systemImage: "exclamationmark.circle").foregroundStyle(.secondary).textSelection(.enabled)
            case nil:
                ProgressView().controlSize(.small)
            }
            CommitField("Binary (auto or a full path)", value: config.binary) { text in
                change { $0.binary = text.isEmpty ? "auto" : text }
            }
            LabeledContent("Orchestrator model") {
                CommitSuggestion(
                    model.unpinnedModel(for: kind), value: config.orchestrator.model ?? "", suggestions: model.knownModels(for: kind)
                ) { text in
                    change { $0.orchestrator.model = text.isEmpty ? nil : text }
                }
            }
            if let notice = model.modelNotice(for: kind, model: config.orchestrator.model) {
                SettingNoticeLabel(notice: notice)
            }
            LabeledContent("Effort") {
                CommitSuggestion(
                    "high", value: config.orchestrator.effort, suggestions: model.knownEfforts(for: kind, model: config.orchestrator.model)
                ) { text in
                    change { $0.orchestrator.effort = text.isEmpty ? "high" : text }
                }
            }
            if let notice = model.effortNotice(for: kind, model: config.orchestrator.model, effort: config.orchestrator.effort) {
                SettingNoticeLabel(notice: notice)
            }
            LabeledContent("Context") {
                CommitSuggestion("default", value: config.orchestrator.context, suggestions: model.knownContexts(for: kind)) { text in
                    change { $0.orchestrator.context = text.isEmpty ? "default" : text }
                }
            }
            HStack {
                Button("Test Session") { test() }.disabled(testing)
                if testing { ProgressView().controlSize(.small) }
                if let result { Text(result).foregroundStyle(.secondary).textSelection(.enabled) }
            }
        }
    }

    private var title: String {
        switch kind {
        case .claude: "Claude Code"
        case .cursor: "Cursor (not yet verified)"
        case .copilot: "GitHub Copilot (not yet verified)"
        case .grok: "Grok Build (not yet verified)"
        }
    }

    private func change(_ edit: @escaping @Sendable (inout AgentConfig) -> Void) {
        let kind = kind
        model.update { edit(&$0.agents[kind]) }
    }

    private func test() {
        guard let services = model.services else { return }
        testing = true
        result = nil
        let config = model.config
        Task {
            defer { testing = false }
            do {
                let trial = try await AgentVerification(discovery: services.discovery, shell: services.shell)
                    .trial(kind, config: config)
                if trial.succeeded {
                    result = "Passed\(trial.outcome.modelReported.map { " with \($0)" } ?? "")."
                } else {
                    let why = trial.outcome.errorMessage ?? (trial.errorOutput.isEmpty ? "No output." : trial.errorOutput)
                    result = "Failed (status \(trial.status)): \(why.prefix(300))"
                }
            } catch {
                result = error.localizedDescription
            }
        }
    }
}

extension PermissionMode {
    var title: String {
        switch self {
        case .restricted: "Restricted"
        case .auto: "Auto"
        case .standard: "Standard"
        case .allowAll: "Allow all"
        }
    }

    var explanation: String {
        switch self {
        case .restricted:
            "Only the allowed commands run without asking, besides writing PR Patrol's own files and mv. A terminal "
                + "session asks you about anything else, and a headless run refuses it. Not yet tried in real sessions."
        case .auto:
            "The tool's own safety check decides, and refuses what it judges unsafe instead of asking. It is a classifier, "
                + "not a security boundary. Where PR Patrol hasn't verified a tool's, the tool runs as Standard."
        case .standard:
            "Every command but the denied ones runs without asking. Copilot still asks before using folders and "
                + "websites not listed here."
        case .allowAll:
            "Every command but the denied ones, and every folder and website, without asking. Only Copilot changes: "
                + "the other tools already allow folders and websites. The agent reads code from whoever opened the "
                + "pull request, so this also lets text hidden there send data to any website."
        }
    }
}

/// Entries separated by commas.
nonisolated func commaList(_ text: String) -> [String] {
    text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}

/// What every tool may do without asking, whichever harness runs.
private struct PermissionSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let permissions = model.config.agents.permissions
        Section {
            Picker("Mode", selection: model.binding(\.agents.permissions.mode)) {
                ForEach(PermissionMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle("Sandbox commands", isOn: model.binding(\.agents.permissions.sandbox))
                .help("Run the agent's shell commands in the tool's own sandbox: writes only in the worktree and a scratch folder, and no network where the tool can block it.")
            ForEach(AgentKind.allCases, id: \.self) { kind in
                let support = AgentPermissionSupport.resolve(
                    kind, mode: permissions.mode, sandbox: permissions.sandbox, denied: permissions.deniedCommands,
                    allowed: permissions.allowedCommands
                )
                ForEach(support.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            }
            CommitField("Extra folders", value: permissions.directories.joined(separator: ", ")) { text in
                model.update { $0.agents.permissions.directories = commaList(text) }
            }
            .help("Folders outside the worktree the agent may use, such as ~/go/pkg/mod. Absolute or ~/ paths.")
            CommitField("Websites", value: permissions.urls.joined(separator: ", ")) { text in
                model.update { $0.agents.permissions.urls = commaList(text) }
            }
            .help("Sites Copilot may fetch without asking, such as docs.rs. The other tools don't ask about websites.")
            CommitField("Allowed commands", value: permissions.allowedCommands.joined(separator: ", ")) { text in
                model.update { $0.agents.permissions.allowedCommands = commaList(text) }
            }
            .disabled(permissions.mode != .restricted)
            .help("In restricted mode, the commands that run without asking.")
            CommitField("Denied commands", value: permissions.deniedCommands.joined(separator: ", ")) { text in
                model.update { $0.agents.permissions.deniedCommands = commaList(text) }
            }
        } header: {
            Text("Permissions")
        } footer: {
            Text(permissions.mode.explanation + " Denying commands adds friction, and isn't a security boundary. A repository can change any of these.")
        }
    }
}

/// A text field that saves on Return or when it loses focus, not on every keystroke.
struct CommitField: View {
    let title: String
    let value: String
    let commit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    init(_ title: String, value: String, commit: @escaping (String) -> Void) {
        self.title = title
        self.value = value
        self.commit = commit
    }

    var body: some View {
        TextField(title, text: $text)
            .focused($focused)
            .onSubmit(save)
            .onChange(of: focused) { if !focused { save() } }
            .onChange(of: value, initial: true) { text = value }
            .onDisappear(perform: save)
    }

    private func save() {
        if text != value { commit(text) }
    }
}

private struct CommitSuggestion: View {
    let prompt: String
    let value: String
    let suggestions: [String]
    let commit: (String) -> Void
    @State private var text = ""

    init(_ prompt: String, value: String, suggestions: [String], commit: @escaping (String) -> Void) {
        self.prompt = prompt
        self.value = value
        self.suggestions = suggestions
        self.commit = commit
    }

    var body: some View {
        SuggestionField(prompt, text: $text, suggestions: suggestions)
            .onChange(of: value, initial: true) { text = value }
            .onSubmit(save)
            .onChange(of: text) { if suggestions.contains(text) || text.isEmpty { save() } }
            .onDisappear(perform: save)
    }

    private func save() {
        if text != value { commit(text) }
    }
}
