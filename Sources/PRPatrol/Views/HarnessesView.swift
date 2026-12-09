import PRPatrolCore
import SwiftUI
import UniformTypeIdentifiers

/// The harness list: the main window's middle column when Review Harnesses is chosen in the sidebar.
struct HarnessList: View {
    @Environment(AppModel.self) private var model
    @State private var importing = false
    @State private var sheet: HarnessSheet?
    @State private var deleting: String?

    var body: some View {
        @Bindable var library = model.library
        VStack(spacing: 0) {
            List(library.entries, selection: $library.selection) { entry in
                HarnessRow(entry: entry)
                    .tag(entry.id)
                    .contextMenu { actions(for: entry.id) }
            }
            Divider()
            Text("The starred harness is the one Review uses. A repository can choose its own in Settings → Repositories.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.top, 6)
            toolbar
        }
        .navigationTitle("Review Harnesses")
        .onAppear { library.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            library.reload()
        }
        .alert("Harness", isPresented: .init(get: { library.failure != nil }, set: { if !$0 { library.failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(library.failure ?? "")
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .add(let harness): HarnessIdentitySheet(purpose: .add(harness))
            case .paste: PasteHarnessSheet()
            case .rename(let id): HarnessIdentitySheet(purpose: .rename(id))
            }
        }
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: [UTType(filenameExtension: "md") ?? .plainText, .plainText]
        ) { result in
            if case .success(let url) = result { askToName(library.perform { try library.store.prototype(importing: url) }) }
        }
        .confirmationDialog(
            "Delete the harness \(deleting ?? "")?",
            isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { id in
            Button("Delete", role: .destructive) { library.delete(id) }
            Button("Cancel", role: .cancel) {}
        } message: { id in
            Text(deletionWarning(id))
        }
    }

    private func deletionWarning(_ id: String) -> String {
        var warnings: [String] = []
        if id == model.config.review.defaultHarness {
            warnings.append("It is the default harness, so Review won't work until you make another one the default.")
        }
        let repositories = model.config.repositories.filter { $0.defaultHarness == id }.map(\.name)
        if !repositories.isEmpty {
            warnings.append("It is the default harness of \(repositories.joined(separator: ", ")).")
        }
        return warnings.isEmpty ? "The file is removed." : warnings.joined(separator: " ")
    }

    /// Asks for the name and id of a harness about to be added.
    private func askToName(_ harness: Harness?) {
        if let harness { sheet = .add(harness) }
    }

    @ViewBuilder private func actions(for id: String) -> some View {
        let library = model.library
        let broken = library.entries.first { $0.id == id }?.harness == nil
        Button("Make Default") { model.makeDefaultHarness(id) }
            .disabled(id == model.config.review.defaultHarness || broken)
        Divider()
        Button("Duplicate…") { askToName(library.perform { try library.store.copy(of: id) }) }
            .disabled(broken)
        Button("Rename…") { sheet = .rename(id) }
            .disabled(broken)
        Button("Reveal in Finder") {
            if let url = try? library.store.url(for: id) { model.reveal(url) }
        }
        Divider()
        Button("Delete…") { deleting = id }
    }

    private var toolbar: some View {
        let library = model.library
        return HStack {
            Menu {
                Button("Blank…") { askToName(library.prototype(from: nil)) }
                Menu("From Template") {
                    ForEach(HarnessTemplate.allCases) { template in
                        Button("\(template.title)…") { askToName(library.prototype(from: template)) }
                    }
                }
                Button("Paste Text…") { sheet = .paste }
                Button("Import File…") { importing = true }
            } label: {
                Image(systemName: "plus")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("New harness")
            .help("New harness: blank, from a template, pasted, or imported from a file.")
            Button {
                deleting = library.selection
            } label: {
                Image(systemName: "minus")
            }
            .disabled(library.selection == nil)
            .accessibilityLabel("Delete harness")
            .help("Delete the selected harness.")
            Menu {
                if let id = library.selection { actions(for: id) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(library.selection == nil)
            .accessibilityLabel("More actions")
            .help("Make the selected harness the default, or duplicate, rename, reveal, or delete it.")
            Spacer()
        }
        .padding(6)
    }
}

private enum HarnessSheet: Identifiable {
    case add(Harness)
    case paste
    case rename(String)

    var id: String {
        switch self {
        case .add(let harness): "add \(harness.id)"
        case .paste: "paste"
        case .rename(let id): "rename \(id)"
        }
    }
}

private struct HarnessRow: View {
    @Environment(AppModel.self) private var model
    let entry: HarnessEntry

    var body: some View {
        let library = model.library
        let harness = library.drafts[entry.id] ?? entry.harness
        let repositories = model.config.repositories.filter { $0.defaultHarness == entry.id }.map(\.name)
        let details = [entry.id] + (library.drafts[entry.id] == nil ? [] : ["unsaved"])
            + (repositories.isEmpty ? [] : ["default for \(repositories.joined(separator: ", "))"])
        HStack {
            if let error = entry.error {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    .help("This harness can't be used: \(error)")
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(harness?.name ?? entry.name)
                if let harness { HarnessSettingsSummary(defaults: harness.defaults) }
                Text(details.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.tertiary)
            }
            Spacer()
            if entry.id == model.config.review.defaultHarness {
                Image(systemName: "star.fill").foregroundStyle(.yellow)
                    .help("The default harness. Review uses it in every repository that doesn't choose its own.")
                    .accessibilityLabel("Default harness")
            }
        }
    }
}

/// The tool, model, effort and context the orchestrator runs with, and the mode when the harness chooses one.
private struct HarnessSettingsSummary: View {
    @Environment(AppModel.self) private var model
    let defaults: HarnessDefaults

    var body: some View {
        let settings = SettingsResolver.resolve(config: model.config, harness: defaults.override)
        let kind = settings.agent.value
        var parts = [
            (kind.rawValue, settings.agent.source),
            ("\(settings.model.value ?? model.unpinnedModel(for: kind)) model", settings.model.source),
            ("\(settings.effort.value) effort", settings.effort.source),
            ("\(settings.context.value) context", settings.context.source),
        ]
        if let mode = defaults.mode { parts.append((mode.rawValue, .harness)) }
        let text = parts.enumerated().reduce(Text(verbatim: "")) { text, part in
            let separator = Text(verbatim: part.offset == 0 ? "" : " · ").foregroundStyle(.tertiary)
            let value = Text(verbatim: part.element.0).foregroundStyle(part.element.1 == .harness ? .primary : .secondary)
            return Text("\(text)\(separator)\(value)")
        }
        return text.font(.caption)
            .help("What the orchestrator runs with. Values in grey aren't set by this harness: they come from Settings → Tools, and a repository can change them.")
    }
}

/// The selected harness: the main window's detail column when Review Harnesses is chosen in the sidebar.
struct HarnessDetail: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let library = model.library
        if let entry = library.entries.first(where: { $0.id == library.selection }) {
            if let harness = library.drafts[entry.id] ?? entry.harness {
                HarnessEditor(saved: entry.harness, harness: harness).id(entry.id)
            } else {
                BrokenHarness(entry: entry).id(entry.id)
            }
        } else {
            ContentUnavailableView("No harness selected", systemImage: "doc.text")
        }
    }
}

private struct HarnessEditor: View {
    @Environment(AppModel.self) private var model
    let saved: Harness?
    let harness: Harness
    @State private var proxy = CodeEditorProxy()
    @State private var previewing = false

    private func binding<Value>(_ keyPath: WritableKeyPath<Harness, Value>) -> Binding<Value> {
        Binding(
            get: { (model.library.drafts[harness.id] ?? harness)[keyPath: keyPath] },
            set: { value in
                var draft = model.library.drafts[harness.id] ?? harness
                draft[keyPath: keyPath] = value
                model.library.drafts[harness.id] = draft == saved ? nil : draft
            }
        )
    }

    private func optional(_ keyPath: WritableKeyPath<Harness, String?>) -> Binding<String> {
        let source = binding(keyPath)
        return Binding(get: { source.wrappedValue ?? "" }, set: { source.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    var body: some View {
        let changed = model.library.drafts[harness.id] != nil
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if harness.id == model.config.review.defaultHarness {
                    Label("The default harness: Review uses it", systemImage: "star.fill")
                        .foregroundStyle(.secondary)
                        .help("Every repository that doesn't choose its own harness uses this one.")
                } else {
                    Button("Make Default") { model.makeDefaultHarness(harness.id) }
                        .disabled(saved == nil)
                        .help("Have Review use this harness in every repository that doesn't choose its own.")
                }
                Spacer()
            }
            Grid(alignment: .leading, verticalSpacing: 6) {
                GridRow {
                    Text("Name")
                    TextField("Name", text: binding(\.name)).labelsHidden().gridCellColumns(3)
                }
                GridRow {
                    Text("Description")
                    TextField("Description", text: binding(\.description)).labelsHidden().gridCellColumns(3)
                }
                GridRow {
                    Text("Tool")
                    Picker("Tool", selection: binding(\.defaults.agent)) {
                        Text("Inherit").tag(AgentKind?.none)
                        ForEach(model.toolChoices(selected: (model.library.drafts[harness.id] ?? harness).defaults.agent), id: \.self) {
                            Text(model.toolLabel($0)).tag(AgentKind?.some($0))
                        }
                    }
                    .labelsHidden()
                    Text("Mode")
                    Picker("Mode", selection: binding(\.defaults.mode)) {
                        Text("Inherit").tag(SessionMode?.none)
                        ForEach(SessionMode.allCases, id: \.self) { Text($0.rawValue).tag(SessionMode?.some($0)) }
                    }
                    .labelsHidden()
                    .help("For reviews PR Patrol starts on its own. Reviews you start always open a terminal.")
                }
                GridRow {
                    Text("Model")
                    SuggestionField("Inherit", text: optional(\.defaults.model), suggestions: model.knownModels(for: agent))
                    Text("Effort")
                    SuggestionField(
                        "Inherit", text: optional(\.defaults.effort),
                        suggestions: model.knownEfforts(for: agent, model: (model.library.drafts[harness.id] ?? harness).defaults.model)
                    )
                }
                GridRow {
                    Text("Context")
                    SuggestionField("Inherit", text: optional(\.defaults.context), suggestions: model.knownContexts(for: agent))
                    Text("Brief")
                    if harness.id == HarnessTemplate.recheckID {
                        Text("A re-check never writes one").foregroundStyle(.secondary)
                    } else {
                        // Off is written to the file; on is left out of it, as on is what a harness does unless it says otherwise.
                        let brief = binding(\.brief)
                        Toggle("Writes a Change Brief", isOn: Binding(get: { brief.wrappedValue ?? true }, set: { brief.wrappedValue = $0 ? nil : false }))
                    }
                }
            }
            let repeats = SuppliedText.repeats(in: (model.library.drafts[harness.id] ?? harness).body)
            if repeats.any { repeatsBanner(repeats) }
            supplied(PromptRenderer.header, sizedToText: true)
            CodeEditor(text: binding(\.body), proxy: proxy)
                .border(.separator)
            supplied(Self.closing(brief: (model.library.drafts[harness.id] ?? harness).writesBrief(chosen: nil)))
                .frame(minHeight: 100, maxHeight: 200)
            HStack {
                Button("Find") { proxy.find(replace: false) }.keyboardShortcut("f")
                Button("Replace") { proxy.find(replace: true) }.keyboardShortcut("f", modifiers: [.command, .option])
                Button("Preview…") { previewing = true }
                Spacer()
                Button("Revert") { model.library.drafts[harness.id] = nil }.disabled(!changed)
                Button("Save") { model.library.save(model.library.drafts[harness.id] ?? harness) }
                    .keyboardShortcut("s")
                    .disabled(!changed)
            }
        }
        .padding(10)
        .sheet(isPresented: $previewing) { PromptPreview(harness: model.library.drafts[harness.id] ?? harness) }
        .task { await model.detectTools() }
    }

    private var agent: AgentKind {
        (model.library.drafts[harness.id] ?? harness).defaults.agent ?? model.config.agents.defaultAgent
    }

    private static func closing(brief: Bool) -> String {
        var parameters = PromptRenderer.Parameters.sample
        parameters.brief = brief
        return PromptRenderer.closing(parameters)
    }

    private func supplied(_ text: String, sizedToText: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Supplied by PR Patrol · not editable").font(.caption).foregroundStyle(.secondary)
            CodeEditor(text: .constant(text), isEditable: false, sizedToText: sizedToText)
                .border(.separator)
        }
    }

    private func repeatsBanner(_ repeats: SuppliedText.Repeats) -> some View {
        let parts = [repeats.header ? "opening" : nil, repeats.footer ? "closing line" : nil].compactMap { $0 }
        return HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            VStack(alignment: .leading) {
                Text("This harness repeats text PR Patrol now supplies")
                Text("Its \(parts.joined(separator: " and ")) will be in the prompt twice until you remove \(parts.count == 1 ? "it" : "them").")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Remove") {
                let body = SuppliedText.removing(from: (model.library.drafts[harness.id] ?? harness).body)
                // Setting the binding alone would drop the editor's undo history, with no way back but Revert.
                if !proxy.replaceText(with: body) { binding(\.body).wrappedValue = body }
            }
            .help("Take the repeated text out of the body. Save to keep the change.")
        }
        .padding(8)
        .background(.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct SuggestionField: View {
    let prompt: String
    @Binding var text: String
    let suggestions: [String]

    init(_ prompt: String, text: Binding<String>, suggestions: [String]) {
        self.prompt = prompt
        _text = text
        self.suggestions = suggestions
    }

    var body: some View {
        HStack(spacing: 2) {
            TextField(prompt, text: $text, prompt: Text(prompt)).labelsHidden()
            Menu {
                Button(prompt) { text = "" }
                ForEach(suggestions, id: \.self) { value in Button(value) { text = value } }
            } label: {
                Image(systemName: "chevron.down")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Suggestions")
            .help("Choose a suggested value.")
        }
    }
}

private struct BrokenHarness: View {
    @Environment(AppModel.self) private var model
    let entry: HarnessEntry
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(entry.error ?? "").foregroundStyle(.red).textSelection(.enabled)
            CodeEditor(text: $text).border(.separator)
            HStack {
                Spacer()
                Button("Save") {
                    model.library.perform {
                        let harness = try Harness(parsing: text)
                        guard harness.id == entry.id else { throw HarnessError("The id has to stay \(entry.id).") }
                        try model.library.store.save(harness)
                    }
                }
                .keyboardShortcut("s")
            }
        }
        .padding(10)
        .onAppear { text = (try? model.library.store.text(of: entry.id)) ?? "" }
    }
}

private struct PromptPreview: View {
    @Environment(\.dismiss) private var dismiss
    let harness: Harness
    @State private var mode = SessionMode.interactive

    var body: some View {
        var parameters = PromptRenderer.Parameters.sample
        parameters.mode = mode
        parameters.brief = harness.writesBrief(chosen: nil)
        let prompt = PromptRenderer.render(harness, parameters)
        return VStack(spacing: 8) {
            Picker("Mode", selection: $mode) {
                ForEach(SessionMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            CodeEditor(text: .constant(prompt)).border(.separator)
            HStack {
                Text("Sample pull request. The opening, the closing line and the contract are added by PR Patrol.").foregroundStyle(.secondary)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(prompt, forType: .string)
                }
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding()
        .frame(width: 640, height: 520)
    }
}

/// Pasted markdown, then the name and id it is added under.
private struct PasteHarnessSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var prototype: Harness?

    var body: some View {
        if let prototype {
            HarnessIdentitySheet(purpose: .add(prototype), cancelTitle: "Back") { self.prototype = nil }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Paste a harness. Front matter is optional; you choose its name and id next.")
                    .foregroundStyle(.secondary)
                CodeEditor(text: $text).border(.separator)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Continue") {
                        let library = model.library
                        prototype = library.perform { try library.store.prototype(markdown: text, suggestedName: "Pasted harness") }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding()
            .frame(width: 560, height: 440)
            .alert("Harness", isPresented: .init(get: { model.library.failure != nil }, set: { if !$0 { model.library.failure = nil } })) {
                Button("OK") {}
            } message: {
                Text(model.library.failure ?? "")
            }
        }
    }
}

/// The name and id of a harness being added or renamed. The id is the file name, harnesses/<id>.md.
private struct HarnessIdentitySheet: View {
    enum Purpose {
        case add(Harness)
        case rename(String)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let purpose: Purpose
    var cancelTitle = "Cancel"
    /// Instead of closing the sheet, for a step before this one.
    var cancel: (() -> Void)?
    @State private var name = ""
    @State private var id = ""
    /// A new harness's id follows its name until the id is typed in.
    @State private var idTyped = false
    @State private var renameInFlight = false

    private var renaming: String? {
        if case .rename(let id) = purpose { id } else { nil }
    }

    private var savedName: String? {
        renaming.flatMap { id in model.library.entries.first { $0.id == id }?.name }
    }

    private var current: (name: String, id: String) {
        switch purpose {
        case .add(let harness):
            return (harness.name, harness.id)
        case .rename(let id):
            let library = model.library
            return (library.drafts[id]?.name ?? library.entries.first { $0.id == id }?.name ?? id, id)
        }
    }

    private var idLocked: Bool { renaming == HarnessTemplate.recheckID }

    private var problem: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "The harness needs a name." }
        guard ConfigValidator.isHarnessID(id), id.count <= 100 else {
            return "An id is letters, digits, dots, hyphens and underscores, starting with a letter or digit."
        }
        if id.lowercased() != renaming?.lowercased(), (try? model.library.store.exists(id)) == true {
            return "Another harness has the id \(id)."
        }
        return nil
    }

    private var note: String {
        if idLocked {
            return "Re-check finds this harness by its id, so the id stays \(id). Duplicate it to have a copy under another id."
        }
        let savesName = savedName.map { $0 != name.trimmingCharacters(in: .whitespaces) } == true
            ? " The name is saved to the file, even if the editor has other unsaved changes." : ""
        if let renaming, renaming != id {
            return "\(renaming).md becomes \(id).md. The default harness, repository settings and run history that name \(renaming) move to \(id)."
                + savesName
        }
        if !savesName.isEmpty { return String(savesName.dropFirst()) }
        return "The file name: harnesses/\(id.isEmpty ? "…" : id).md."
    }

    var body: some View {
        let unchanged = renaming != nil && name.trimmingCharacters(in: .whitespaces) == current.name && id == current.id
        VStack(alignment: .leading, spacing: 10) {
            Text(renaming == nil ? "New Harness" : "Rename Harness").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("Name").gridColumnAlignment(.trailing)
                    TextField("Name", text: Binding(get: { name }, set: typeName)).labelsHidden()
                }
                GridRow {
                    Text("ID")
                    TextField("ID", text: Binding(get: { id }, set: { model.library.failure = nil; id = $0; idTyped = true }))
                        .labelsHidden()
                        .disabled(idLocked)
                }
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let failure = model.library.failure ?? (unchanged ? nil : problem) {
                Text(failure).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(cancelTitle, role: .cancel) { cancel.map { $0() } ?? dismiss() }.keyboardShortcut(.cancelAction)
                Button(renaming == nil ? "Add" : "Rename") { commit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil || unchanged || renameInFlight)
            }
        }
        .padding()
        .frame(width: 420)
        .onAppear { (name, id) = current }
        .onDisappear { model.library.failure = nil }
    }

    private func typeName(_ value: String) {
        model.library.failure = nil
        name = value
        if renaming == nil, !idTyped { id = (try? model.library.store.unusedID(for: value)) ?? id }
    }

    private func commit() {
        let library = model.library
        library.failure = nil
        let name = name.trimmingCharacters(in: .whitespaces)
        switch purpose {
        case .add(var harness):
            harness.name = name
            harness.id = id
            library.create(harness)
            guard library.failure == nil else { return }
        case .rename(let old):
            let id = id
            renameInFlight = true
            Task {
                if await model.renameHarness(old, to: id, name: name) { dismiss() }
                renameInFlight = false
            }
            return
        }
        dismiss()
    }
}
