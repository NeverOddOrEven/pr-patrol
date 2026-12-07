import PRPatrolCore
import SwiftUI

struct RunOptionsRequest: Identifiable {
    var prKey: String
    /// A run to fill the sheet in from, as for "Retry with…".
    var seed: RunRequest?
    var id: String { prKey }
}

/// Settings for one run, each prefilled and labelled with where it came from (SPEC §4, §11).
struct RunOptionsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: RunOptionsRequest

    @State private var harnessID: String?
    @State private var agent: AgentKind?
    @State private var mode: SessionMode?
    @State private var postMode: PostMode?
    @State private var modelName: String?
    @State private var effort: String?
    @State private var context: String?
    @State private var briefing: ReviewBriefing?
    @State private var excluded: Set<String> = []

    private var repository: RepositoryConfig? {
        let key = model.overviews.first { $0.id == request.prKey }?.pr.repoKey
        return model.config.repositories.first { RepoRef($0).key == key }
    }

    private var harnesses: [Harness] {
        model.library.entries.compactMap(\.harness).filter {
            repository?.harnesses.isEmpty != false || repository?.harnesses.contains($0.id) == true
        }
    }

    private var chosenHarness: String { harnessID ?? repository?.defaultHarness ?? "" }

    private var overrides: SettingsOverride {
        func value(_ text: String?) -> String? {
            let trimmed = text?.trimmingCharacters(in: .whitespaces) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        let orchestrator = OrchestratorOverride(model: value(modelName), effort: value(effort), context: value(context))
        return SettingsOverride(agent: agent, orchestrator: orchestrator, mode: mode, postMode: postMode)
    }

    private var resolved: ResolvedSettings {
        SettingsResolver.resolve(
            config: model.config, harness: harnesses.first { $0.id == chosenHarness }?.defaults.override,
            repository: repository?.agentOverrides, run: overrides
        )
    }

    private var problem: String? {
        if !harnesses.contains(where: { $0.id == chosenHarness }) {
            return "There is no usable harness called \(chosenHarness)."
        }
        if [modelName, effort, context].contains(where: { $0?.trimmingCharacters(in: .whitespaces).hasPrefix("-") == true }) {
            return "A model, effort, or context can't start with a hyphen."
        }
        return nil
    }

    var body: some View {
        let settings = resolved
        let kind = settings.agent.value
        Form {
            Section {
                Picker(selection: Binding(get: { chosenHarness }, set: { harnessID = $0 })) {
                    ForEach(harnesses, id: \.id) { Text($0.name).tag($0.id) }
                } label: {
                    label("Harness", harnessID == nil ? "repository default" : "chosen here")
                }
                Picker(selection: Binding(get: { kind }, set: choose)) {
                    ForEach(AgentKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                } label: {
                    label("Agent", source(settings.agent.source))
                }
                Picker(selection: Binding(get: { settings.mode.value }, set: { mode = $0 })) {
                    ForEach(SessionMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                } label: {
                    label("Mode", source(settings.mode.source))
                }
                Picker(selection: Binding(get: { settings.postMode.value }, set: { postMode = $0 })) {
                    ForEach(PostMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                } label: {
                    label("Post mode", source(settings.postMode.source))
                }
            }
            Section("Orchestrator") {
                field("Model", text: $modelName, resolved: settings.model.value, source: settings.model.source,
                      suggestions: model.knownModels(for: kind))
                field("Effort", text: $effort, resolved: settings.effort.value, source: settings.effort.source,
                      suggestions: model.knownEfforts(for: kind))
                field("Context", text: $context, resolved: settings.context.value, source: settings.context.source,
                      suggestions: model.knownContexts(for: kind))
            }
            if let briefing {
                Section { BriefingView(briefing: briefing, excluded: $excluded) }
            }
            if let problem {
                Text(problem).foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 620)
        .onAppear(perform: applySeed)
        .task(id: kind) { await model.loadModels(for: kind) }
        .task(id: BriefingKey(harness: chosenHarness, settings: settings, excluded: excluded)) {
            guard let harness = harnesses.first(where: { $0.id == chosenHarness }) else { briefing = nil; return }
            briefing = await model.briefing(prKey: request.prKey, harness: harness, settings: settings, excluded: excluded)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(request.seed == nil ? "Review" : "Retry") {
                    dismiss()
                    model.review(request.prKey, harness: harnessID, overrides: overrides, excluding: excluded)
                }
                .disabled(problem != nil)
            }
        }
    }

    private func applySeed() {
        guard let seed = request.seed, harnessID == nil, agent == nil else { return }
        harnessID = seed.harnessID
        agent = seed.overrides.agent
        mode = seed.overrides.mode
        postMode = seed.overrides.postMode
        modelName = seed.overrides.orchestrator?.model
        effort = seed.overrides.orchestrator?.effort
        context = seed.overrides.orchestrator?.context
        excluded = Set(seed.excludedInstructions)
    }

    private struct BriefingKey: Equatable {
        var harness: String
        var agent: AgentKind
        var mode: SessionMode
        var model: String?
        var effort: String
        var context: String
        var excluded: Set<String>

        init(harness: String, settings: ResolvedSettings, excluded: Set<String>) {
            self.excluded = excluded
            self.harness = harness
            agent = settings.agent.value
            mode = settings.mode.value
            model = settings.model.value
            effort = settings.effort.value
            context = settings.context.value
        }
    }

    // Model settings belong to an agent, so choosing another starts them over.
    private func choose(_ value: AgentKind) {
        agent = value
        modelName = nil
        effort = nil
        context = nil
    }

    private func source(_ source: SettingSource) -> String {
        switch source {
        case .global: "global default"
        case .harness: "from the harness"
        case .repository: "repository override"
        case .run: "chosen here"
        }
    }

    private func label(_ title: String, _ origin: String) -> some View {
        VStack(alignment: .leading) {
            Text(title)
            Text(origin).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func field(
        _ title: String, text: Binding<String?>, resolved: String?, source: SettingSource, suggestions: [String]
    ) -> some View {
        LabeledContent {
            SuggestionField(
                resolved ?? "CLI default", text: Binding(get: { text.wrappedValue ?? resolved ?? "" }, set: { value in
                    // The field reporting the value it was given isn't a choice.
                    if value != text.wrappedValue ?? resolved ?? "" { text.wrappedValue = value }
                }),
                suggestions: suggestions
            )
        } label: {
            label(title, text.wrappedValue?.isEmpty == true ? "empty keeps the default" : self.source(source))
        }
    }
}
