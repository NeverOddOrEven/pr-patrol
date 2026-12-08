import PRPatrolCore
import SwiftUI
import UniformTypeIdentifiers

/// The harness list: the main window's middle column when Review Harnesses is chosen in the sidebar.
struct HarnessList: View {
    @Environment(AppModel.self) private var model
    @State private var pasting = false
    @State private var importing = false
    @State private var renaming: String?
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
        .sheet(isPresented: $pasting) { PasteHarnessSheet() }
        .sheet(item: Binding(get: { renaming.map(Identified.init) }, set: { renaming = $0?.id })) {
            RenameHarnessSheet(id: $0.id)
        }
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: [UTType(filenameExtension: "md") ?? .plainText, .plainText]
        ) { result in
            if case .success(let url) = result { library.add { try library.store.importFile(url) } }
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

    @ViewBuilder private func actions(for id: String) -> some View {
        let library = model.library
        Button("Make Default") { model.makeDefaultHarness(id) }
            .disabled(id == model.config.review.defaultHarness || library.entries.first { $0.id == id }?.harness == nil)
        Divider()
        Button("Duplicate") { library.add { try library.store.duplicate(id) } }
        Button("Rename…") { renaming = id }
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

private struct HarnessRow: View {
    @Environment(AppModel.self) private var model
    let entry: HarnessEntry

    var body: some View {
        let library = model.library
        let repositories = model.config.repositories.filter { $0.defaultHarness == entry.id }.map(\.name)
        HStack {
            if let error = entry.error {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                    .help("This harness can't be used: \(error)")
            }
            VStack(alignment: .leading) {
                Text(library.drafts[entry.id]?.name ?? entry.name)
                Text(entry.id + (library.drafts[entry.id] == nil ? "" : " · unsaved"))
                    .font(.caption).foregroundStyle(.secondary)
                if !repositories.isEmpty {
                    Text("Default for \(repositories.joined(separator: ", "))")
                        .font(.caption).foregroundStyle(.secondary)
                }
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
            let repeats = SuppliedText.repeats(in: (model.library.drafts[harness.id] ?? harness).body)
            if repeats.any { repeatsBanner(repeats) }
            supplied(PromptRenderer.header, sizedToText: true)
            CodeEditor(text: binding(\.body), proxy: proxy)
                .border(.separator)
            supplied(Self.closing).frame(minHeight: 100, maxHeight: 200)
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

    private static let closing = PromptRenderer.closing(.sample)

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
        let config = model.config
        if config.review.defaultHarness == old
            || config.repositories.contains(where: { $0.defaultHarness == old || $0.harnesses.contains(old) }) {
            model.update { config in
                if config.review.defaultHarness == old { config.review.defaultHarness = target }
                for index in config.repositories.indices {
                    if config.repositories[index].defaultHarness == old { config.repositories[index].defaultHarness = target }
                    config.repositories[index].harnesses = config.repositories[index].harnesses.map { $0 == old ? target : $0 }
                }
            }
        }
        dismiss()
    }
}
