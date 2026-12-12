import PRPatrolCore
import SwiftUI

/// Everything waiting for the user's click before it goes to GitHub (SPEC §11, Ready to Post).
struct ReadyToPostList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if let notice = model.heldNotice {
                Banner(symbol: "info.circle", tint: .blue) {
                    Text(notice).textSelection(.enabled)
                } actions: {
                    Button("Dismiss") { model.heldNotice = nil }
                }
            }
            if model.heldItems.isEmpty {
                ContentUnavailableView(
                    "Nothing waiting", systemImage: "tray",
                    description: Text("Anything held for your click before it goes to GitHub is listed here.")
                )
            } else {
                List(selection: Binding(get: { model.selectedHeldPost }, set: select)) {
                    ForEach(model.heldItems) { item in
                        row(item).tag(item.id)
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button("Post All", systemImage: "paperplane") { model.postAllHeld() }
                    .disabled(model.heldItems.isEmpty || model.postingAllHeld)
                    .help("Post every item whose pull request hasn't changed since it was made. The others are left for you.")
            }
        }
        .task { await model.loadHeldPosts() }
    }

    private func select(_ id: Int64?) {
        model.selectedHeldPost = id
        if let item = model.heldItems.first(where: { $0.id == id }) { model.selectedPR = item.record.prKey }
    }

    private func row(_ item: HeldPosts.Item) -> some View {
        let pr = model.overviews.first { $0.id == item.record.prKey }?.pr
        return HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(pr.map { "\($0.repo)#\(String($0.number))" } ?? item.record.prKey).font(.caption).foregroundStyle(.secondary)
                if let pr { Text(pr.title).lineLimit(2) }
                HStack(spacing: 6) {
                    Text(item.text)
                    Tag(item.record.label)
                }
                .font(.caption)
                if let mark = item.record.mark() {
                    Label(mark, systemImage: "arrow.clockwise").font(.caption).foregroundStyle(.secondary)
                } else if item.record.reason != .renderCheck, let detail = item.record.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            Button("Close") { model.closeHeld(item) }
                .help("Don't post it. It is kept as closed, and nothing is sent.")
            Button("Post…") { model.previewHeld(item) }
                .help("See exactly what will be posted, then post it.")
        }
        .padding(.vertical, 3)
    }
}

/// What a held item would post, exactly, with Post.
struct HeldPreviewSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: HeldPreviewRequest
    /// The user's words while they type; kept when they press Save.
    @State private var text: String?
    @State private var editing = false

    private var preview: HeldPostPreview { request.preview }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(request.item.text).font(.headline)
            if case .moved(let why) = preview.headCheck {
                Label(why, systemImage: "arrow.triangle.branch").foregroundStyle(.orange)
            }
            if let warning = preview.safeguards.warning {
                Label("This \(warning).", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
            if let context = preview.context {
                // What people wrote is shown as plain text and nothing more.
                Text("The thread").font(.caption.bold())
                ScrollView { Text(context).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 130)
                    .padding(6)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            }
            if editing {
                Text("Your words").font(.caption.bold())
                TextEditor(text: Binding(get: { text ?? "" }, set: { text = $0 })).font(.body).frame(minHeight: 90, maxHeight: 160)
                    .padding(4)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                HStack {
                    if preview.isEdited { Text("The agent's draft: \(preview.drafted ?? "")").font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    Spacer()
                    Button("Cancel Edit") { editing = false; text = nil }
                    if preview.isEdited { Button("Use the Draft") { model.editHeld(request, body: nil); editing = false; text = nil } }
                    Button("Save") { model.editHeld(request, body: text); editing = false }
                        .disabled((text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.map { $0.count > request.item.editLimit } == true)
                }
            }
            ScrollView {
                Text(request.preview.text).font(.callout.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 200, maxHeight: 420)
            .padding(6)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            Text("This is the text exactly as it will be posted, as you.").font(.caption).foregroundStyle(.secondary)
            if let changed = preview.safeguards.changes {
                Text("Made safe to send: \(changed).").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                if request.item.isEditable, !editing {
                    Button("Edit…") { text = request.item.record.answerText ?? preview.drafted ?? ""; editing = true }
                        .help("Say it in your own words. The agent's draft is kept beside it.")
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                let moved = preview.headCheck != .current
                if !moved || preview.canPostAnyway {
                    Button(moved ? "Post Anyway" : "Post") {
                        model.postHeld(request.item, allowMovedHead: moved)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(editing)
                }
            }
        }
        .padding()
        .frame(width: 600)
        .onAppear {
            guard request.startsEditing, request.item.isEditable, !editing else { return }
            text = request.item.record.answerText ?? preview.drafted ?? ""
            editing = true
        }
    }
}
