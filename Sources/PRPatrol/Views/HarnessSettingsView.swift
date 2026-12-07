import PRPatrolCore
import SwiftUI
import UniformTypeIdentifiers

struct HarnessSettings: View {
    @Environment(AppModel.self) private var model
    @State private var pasting = false
    @State private var importing = false
    @State private var renaming: String?
    @State private var deleting: String?

    var body: some View {
        @Bindable var library = model.library
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(library.entries, selection: $library.selection) { entry in
                    HStack {
                        if let error = entry.error {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                                .help("This harness can't be used: \(error)")
                        }
                        VStack(alignment: .leading) {
                            Text(library.drafts[entry.id]?.name ?? entry.name)
                            Text(entry.id + (library.drafts[entry.id] == nil ? "" : " · unsaved"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tag(entry.id)
                }
                Divider()
                toolbar
            }
            .frame(width: 210)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { library.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            library.reload()
        }
        .alert("Harness", isPresented: .init(get: { library.failure != nil }, set: { if !$0 { library.failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(library.failure ?? "")
        }
        .sheet(isPresented: $pasting) { PasteHarnessSheet() }
        .sheet(item: Binding(get: { renaming.map(Identified.init) }, set: { renaming = $0?.id })) {
            RenameHarnessSheet(id: $0.id)
        }
    }

    private var toolbar: some View {
        let library = model.library
        return HStack {
            Menu {
                Button("Blank") { library.create(from: nil) }
                Menu("From Template") {
                    ForEach(HarnessTemplate.allCases) { template in
                        Button(template.title) { library.create(from: template) }
                    }
                }
                Button("Paste Text…") { pasting = true }
                Button("Import File…") { importing = true }
            } label: {
                Image(systemName: "plus")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("New harness")
            .help("New harness: blank, from a template, pasted, or imported from a file.")
            .fileImporter(
                isPresented: $importing,
                allowedContentTypes: [UTType(filenameExtension: "md") ?? .plainText, .plainText]
            ) { result in
                if case .success(let url) = result { library.add { try library.store.importFile(url) } }
            }
            Button {
                deleting = library.selection
            } label: {
                Image(systemName: "minus")
            }
            .disabled(library.selection == nil)
            .accessibilityLabel("Delete harness")
            .help("Delete the selected harness.")
            .confirmationDialog(
                "Delete the harness \(deleting ?? "")?",
                isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                presenting: deleting
            ) { id in
                Button("Delete", role: .destructive) { library.delete(id) }
                Button("Cancel", role: .cancel) {}
            } message: { id in
                let users = model.config.repositories.filter { $0.defaultHarness == id }.map(\.name)
                Text(users.isEmpty ? "The file is removed." : "It is the default harness of \(users.joined(separator: ", ")).")
            }
            Menu {
                Button("Duplicate") {
                    if let id = library.selection { library.add { try library.store.duplicate(id) } }
                }
                Button("Rename…") { renaming = library.selection }
                Button("Reveal in Finder") {
                    if let id = library.selection, let url = try? library.store.url(for: id) { model.reveal(url) }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(library.selection == nil)
            .accessibilityLabel("More actions")
            .help("Duplicate, rename, or reveal the selected harness.")
            Spacer()
        }
        .padding(6)
    }

    @ViewBuilder private var detail: some View {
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

private struct Identified: Identifiable {
    let id: String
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
                }
            }
            CodeEditor(text: binding(\.body), proxy: proxy)
                .border(.separator)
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
        let prompt = PromptRenderer.render(harness, parameters)
        return VStack(spacing: 8) {
            Picker("Mode", selection: $mode) {
                ForEach(SessionMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            CodeEditor(text: .constant(prompt)).border(.separator)
            HStack {
                Text("Sample pull request. The contract at the end is added by PR Patrol.").foregroundStyle(.secondary)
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

private struct PasteHarnessSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name (used if the text has no front matter)", text: $name)
            CodeEditor(text: $text).border(.separator)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    let library = model.library
                    library.add { try library.store.add(markdown: text, suggestedName: name.isEmpty ? "Pasted harness" : name) }
                    if library.failure == nil { dismiss() }
                }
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

private struct RenameHarnessSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var newID = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("The id is the file name. Repositories that use it are updated.")
            TextField("New id", text: $newID)
            if let failure = model.library.failure {
                Text(failure).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename") { rename() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(newID.isEmpty || newID == id)
            }
        }
        .padding()
        .frame(width: 360)
        .onAppear { newID = id }
        .onDisappear { model.library.failure = nil }
    }

    private func rename() {
        model.library.failure = nil
        let target = newID
        guard model.library.rename(id, to: target) else { return }
        let old = id
        if model.config.repositories.contains(where: { $0.defaultHarness == old || $0.harnesses.contains(old) }) {
            model.update { config in
                for index in config.repositories.indices {
                    if config.repositories[index].defaultHarness == old { config.repositories[index].defaultHarness = target }
                    config.repositories[index].harnesses = config.repositories[index].harnesses.map { $0 == old ? target : $0 }
                }
            }
        }
        dismiss()
    }
}
