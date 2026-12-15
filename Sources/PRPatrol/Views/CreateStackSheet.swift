import PRPatrolCore
import SwiftUI

/// Shows the pull requests a Split into Stack session's branches make, and creates them on Create (SPEC §7.4).
struct CreateStackSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var result: SplitResult
    /// With warnings, the first click on Create only arms the second.
    @State private var armed = false
    @State private var working = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create Stack from #\(String(result.number))").font(.title2).bold()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let blocked = result.blocked {
                        Label { Text(blocked).textSelection(.enabled) } icon: { Image(systemName: "xmark.octagon") }
                            .foregroundStyle(.red)
                    }
                    ForEach(result.warnings, id: \.self) { warning in
                        Label { Text(warning).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.triangle") }
                            .foregroundStyle(.orange)
                    }
                    if let changed = result.safeguards.summary {
                        Text("In the agent's titles and descriptions: \(changed). What you type here is sent as typed.")
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    ForEach($result.parts) { $part in
                        PartEditor(part: $part, result: result)
                    }
                    if let failure {
                        Label { Text(failure).textSelection(.enabled) } icon: { Image(systemName: "xmark.octagon") }
                            .foregroundStyle(.red)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Each new pull request ends with \"Part k of \(result.parts.count), split from #\(String(result.number))\", and "
                + "#\(String(result.number))'s description ends with the list of the new ones. Nothing is closed or deleted, "
                + "and no labels are added.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Close") { dismiss() }
                if result.blocked != nil {
                    Button("Check Again") { checkAgain() }.disabled(working)
                }
                Button(createLabel) { create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || result.blocked != nil || result.isDone)
            }
        }
        .padding()
        .frame(minWidth: 640, idealWidth: 720, minHeight: 540, idealHeight: 680)
    }

    private var createLabel: String {
        if failure != nil { return "Retry" }
        if !result.warnings.isEmpty { return armed ? "Create Anyway" : "Create…" }
        return "Create"
    }

    private func create() {
        if !result.warnings.isEmpty, !armed, failure == nil {
            armed = true
            return
        }
        working = true
        Task {
            let (updated, problem) = await model.createStack(result)
            result = updated
            failure = problem
            working = false
            if problem == nil { dismiss() }
        }
    }

    private func checkAgain() {
        working = true
        Task {
            if let checked = await model.checkSplit(result.prKey) {
                result = checked
                armed = false
            }
            working = false
        }
    }
}

private struct PartEditor: View {
    @Binding var part: SplitResult.Part
    let result: SplitResult

    var body: some View {
        let isOriginal = part.index == 1
        let created = result.created[part.branch]
        let done = isOriginal ? result.originalUpdated : created != nil
        let base = isOriginal ? result.baseRef : result.parts[part.index - 2].branch
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Part \(part.index)").bold()
                Text(isOriginal
                    ? "#\(String(result.number)), \(done ? "updated" : "to be updated")"
                    : created.map { "#\(String($0)), created" } ?? "New pull request")
                    .foregroundStyle(.secondary)
                if !isOriginal, result.isDraft { Tag("draft") }
                Spacer()
                Text("`\(part.branch)` → `\(base)` · \(shortSHA(part.head))").font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            if isOriginal {
                TextField("Title", text: $part.title).disabled(done)
            } else {
                Text(part.title).textSelection(.enabled)
            }
            TextEditor(text: $part.description)
                .font(.callout)
                .frame(minHeight: 90, maxHeight: 180)
                .border(Color.secondary.opacity(0.3))
                .disabled(done)
        }
    }
}
