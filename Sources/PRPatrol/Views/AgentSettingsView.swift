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
            CommitField(
                "Denied commands", value: model.config.agents.deniedCommands.joined(separator: ", ")
            ) { text in
                let commands = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                model.update { $0.agents.deniedCommands = commands }
            }
        } footer: {
            Text("Only installed tools can be chosen. Agents have full shell access: denying commands adds friction, and isn't a security boundary.")
        }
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

/// A text field that saves on Return or when it loses focus, not on every keystroke.
private struct CommitField: View {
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
