import PRPatrolCore
import SwiftUI

struct RunOptionsRequest: Identifiable {
    var prKey: String
    /// A run to fill the sheet in from, as for "Retry with…".
    var seed: RunRequest?
    /// Who started the run being retried. A retry is the user's own whoever started that one.
    var retrying: RunTrigger?
    /// A review, or a session on the branch, which has no harness or post mode.
    var kind: SessionKind = .review
    var id: String { prKey }
}

/// Settings for one run, each prefilled and labelled with where it came from (SPEC §4, §11).
struct RunOptionsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: RunOptionsRequest

    @State private var harnessID: String?
    @State private var agent: AgentKind?
    @State private var postMode: PostMode?
    @State private var modelName: String?
    @State private var effort: String?
    @State private var context: String?
    @State private var briefing: ReviewBriefing?
    @State private var excluded: Set<String> = []
    /// Nil follows the repository.
    @State private var stackAware: Bool?
    /// Nil follows the harness.
    @State private var brief: Bool?

    private var repository: RepositoryConfig? {
        let key = model.overviews.first { $0.id == request.prKey }?.pr.repoKey
        return model.config.repositories.first { RepoRef($0).key == key }
    }

    private var harnesses: [Harness] {
        model.library.entries.compactMap(\.harness).filter {
            repository?.harnesses.isEmpty != false || repository?.harnesses.contains($0.id) == true
        }
    }

    private var chosenHarness: String { harnessID ?? repository.map(model.config.defaultHarness(for:)) ?? "" }

    private var onBranch: Bool { request.kind.isOnBranch }

    private var stack: PRStack? { model.stacks[request.prKey] }

    private var overrides: SettingsOverride {
        func value(_ text: String?) -> String? {
            let trimmed = text?.trimmingCharacters(in: .whitespaces) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        let orchestrator = OrchestratorOverride(model: value(modelName), effort: value(effort), context: value(context))
        // Whatever runs from here, the user started it and is there for it.
        return SettingsOverride(agent: agent, orchestrator: orchestrator, mode: .interactive, postMode: postMode)
    }

    private var resolved: ResolvedSettings {
        if onBranch {
            // As the coordinator resolves it for the session.
            return SettingsResolver.resolve(
                config: model.config, harness: SettingsOverride(), repository: repository?.agentOverrides,
                run: RunCoordinator.branchOverrides(overrides)
            )
        }
        return SettingsResolver.resolve(
            config: model.config, harness: harnesses.first { $0.id == chosenHarness }?.defaults.override,
            repository: repository?.agentOverrides, run: overrides
        )
    }

    private var problem: String? {
        if !onBranch, !harnesses.contains(where: { $0.id == chosenHarness }) {
            return "There is no usable harness called \(chosenHarness)."
        }
        if [modelName, effort, context].contains(where: { $0?.trimmingCharacters(in: .whitespaces).hasPrefix("-") == true }) {
            return "A model, effort, or context can't start with a hyphen."
        }
        let settings = resolved
        if let problem = model.effortProblem(for: settings.agent.value, model: settings.model.value, effort: settings.effort.value) {
            return problem
        }
        return nil
    }

    var body: some View {
        let settings = resolved
        let kind = settings.agent.value
        Form {
            Section {
                if !onBranch {
                    Picker(selection: Binding(get: { chosenHarness }, set: { harnessID = $0 })) {
                        ForEach(harnesses, id: \.id) { Text($0.name).tag($0.id) }
                    } label: {
                        label("Harness", harnessID != nil ? "chosen here" : repository?.defaultHarness == nil ? "default" : "repository default")
                    }
                }
                Picker(selection: Binding(get: { kind }, set: choose)) {
                    ForEach(model.toolChoices(selected: kind), id: \.self) { Text(model.toolLabel($0)).tag($0) }
                } label: {
                    label("Tool", source(settings.agent.source))
                }
                let permissions = model.config.permissions(for: repository)
                // As the coordinator starts a session on the branch: never in the sandbox, and Open Session with
                // nothing turned off.
                let unrestricted = request.kind == .blank
                let mode = unrestricted ? PermissionMode.allowAll : permissions.mode
                let sandbox = !onBranch && permissions.sandbox
                let support = AgentPermissionSupport.resolve(
                    kind, mode: mode, sandbox: sandbox,
                    denied: unrestricted ? [] : permissions.deniedCommands.filter { !onBranch || !RunCoordinator.isPushRule($0) },
                    allowed: permissions.allowedCommands, pushes: onBranch
                )
                LabeledContent {
                    Text(mode.title)
                } label: {
                    label(
                        "Permissions",
                        unrestricted ? "Open Session turns nothing off"
                            : repository?.permissions.mode != nil ? "repository override" : "global default"
                    )
                }
                LabeledContent {
                    Text(sandbox ? "On" : "Off")
                } label: {
                    label(
                        "Sandbox commands",
                        onBranch ? "a session on the branch runs without it"
                            : repository?.permissions.sandbox != nil ? "repository override" : "global default"
                    )
                }
                ForEach(support.notes, id: \.self) { note in
                    SettingNoticeLabel(notice: SettingNotice(text: note, isProblem: false))
                }
                if request.retrying?.isAutomatic == true {
                    SettingNoticeLabel(notice: SettingNotice(
                        text: "The run you're retrying was automatic. "
                            + model.config.automaticPermissions(for: repository).lines.joined(separator: " ")
                            + " A retry is a review you start, so it runs in \(mode.phrase) mode, as above.",
                        isProblem: false
                    ))
                }
                if !onBranch {
                    Picker(selection: Binding(get: { settings.postMode.value }, set: { postMode = $0 })) {
                        ForEach(PostMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    } label: {
                        label("Post mode", source(settings.postMode.source))
                    }
                    if stack != nil {
                        Toggle(isOn: Binding(get: { stackAware ?? repository?.stackAware ?? true }, set: { stackAware = $0 })) {
                            label("Stack-aware", stackAware != nil ? "chosen here" : repository?.stackAware == false ? "repository override" : "default")
                        }
                        .help("Show the review the pull requests stacked on this one, and post what they fix as fixed later in the stack.")
                    }
                    if let harness = harnesses.first(where: { $0.id == chosenHarness }) {
                        if harness.id == HarnessTemplate.recheckID {
                            LabeledContent { Text("Off") } label: { label("Change Brief", "a re-check never writes one") }
                        } else {
                            Toggle(isOn: Binding(get: { harness.writesBrief(chosen: brief) }, set: { brief = $0 })) {
                                label("Change Brief", brief != nil ? "chosen here" : "from the harness")
                            }
                            .help("Have the review first write a brief: the description's claims checked against the code, a reading map, "
                                + "what to verify yourself, questions for the author and, when worth it, a proposed split.")
                        }
                    }
                }
            } footer: {
                if onBranch {
                    Text("A session on the branch is always interactive, takes no harness, and posts nothing.")
                }
            }
            Section {
                field("Model", text: $modelName, resolved: settings.model.value, unset: model.unpinnedModel(for: kind),
                      source: settings.model.source,
                      suggestions: model.knownModels(for: kind))
                if let note = model.detectedAgents[kind]?.capabilities.modelsNote {
                    SettingNoticeLabel(notice: SettingNotice(text: note, isProblem: false))
                }
                if let notice = model.modelNotice(for: kind, model: settings.model.value) {
                    SettingNoticeLabel(notice: notice)
                }
                field("Effort", text: $effort, resolved: settings.effort.value, source: settings.effort.source,
                      suggestions: model.knownEfforts(for: kind, model: settings.model.value))
                if let notice = model.effortNotice(for: kind, model: settings.model.value, effort: settings.effort.value) {
                    SettingNoticeLabel(notice: notice)
                }
                field("Context", text: $context, resolved: settings.context.value, source: settings.context.source,
                      suggestions: model.knownContexts(for: kind))
            } header: {
                Text("Orchestrator")
            } footer: {
                if let found = model.detectedAgents[kind]?.location {
                    Text("\(kind.rawValue) runs \(found.version) at \(found.path), and the suggestions come from it. "
                        + "You can type a model or effort that isn't suggested.")
                } else if model.toolsDetected {
                    Text("No CLI was found for \(kind.rawValue), so this can't start. Settings → Tools says why.")
                }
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
        .task { await model.detectTools() }
        .task(id: BriefingKey(harness: chosenHarness, settings: settings, excluded: excluded, stackAware: stackAware, brief: brief)) {
            guard !onBranch, let harness = harnesses.first(where: { $0.id == chosenHarness }) else { briefing = nil; return }
            briefing = await model.briefing(
                prKey: request.prKey, harness: harness, settings: settings, excluded: excluded, stackAware: stackAware, brief: brief
            )
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(startLabel) {
                    dismiss()
                    if onBranch {
                        model.startOnBranch(request.prKey, kind: request.kind, overrides: overrides)
                    } else {
                        model.review(
                            request.prKey, harness: harnessID, overrides: overrides, excluding: excluded, stackAware: stackAware, brief: brief
                        )
                    }
                }
                .disabled(problem != nil)
            }
        }
    }

    private var startLabel: String {
        switch request.kind {
        case .fix: "Fix Feedback"
        case .fixStack: "Fix Stack"
        case .split: "Split into Stack"
        case .blank: "Open Session"
        case .rebase: "Rebase"
        case .review: request.seed == nil ? "Review" : "Retry"
        }
    }

    private func applySeed() {
        guard let seed = request.seed, harnessID == nil, agent == nil else { return }
        harnessID = seed.harnessID
        agent = seed.overrides.agent
        postMode = seed.overrides.postMode
        modelName = seed.overrides.orchestrator?.model
        effort = seed.overrides.orchestrator?.effort
        context = seed.overrides.orchestrator?.context
        excluded = Set(seed.excludedInstructions)
        stackAware = seed.stackAware
        brief = seed.brief
    }

    private struct BriefingKey: Equatable {
        var harness: String
        var agent: AgentKind
        var mode: SessionMode
        var model: String?
        var effort: String
        var context: String
        var excluded: Set<String>
        var stackAware: Bool?
        var brief: Bool?

        init(harness: String, settings: ResolvedSettings, excluded: Set<String>, stackAware: Bool?, brief: Bool?) {
            self.excluded = excluded
            self.stackAware = stackAware
            self.brief = brief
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
        _ title: String, text: Binding<String?>, resolved: String?, unset: String = "", source: SettingSource,
        suggestions: [String]
    ) -> some View {
        LabeledContent {
            SuggestionField(
                resolved ?? unset, text: Binding(get: { text.wrappedValue ?? resolved ?? "" }, set: { value in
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

/// Something to know about a model or effort that the run won't check until it starts.
struct SettingNoticeLabel: View {
    let notice: SettingNotice

    var body: some View {
        Label(notice.text, systemImage: notice.isProblem ? "exclamationmark.triangle" : "info.circle")
            .font(.callout)
            .foregroundStyle(notice.isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}
