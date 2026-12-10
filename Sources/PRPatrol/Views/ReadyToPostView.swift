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
                    Tag(item.record.reason.label)
                }
                .font(.caption)
                if let mark = item.record.mark() {
                    Label(mark, systemImage: "arrow.clockwise").font(.caption).foregroundStyle(.secondary)
                } else if let detail = item.record.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(request.item.text).font(.headline)
            if case .moved(let why) = request.preview.headCheck {
                Label(why, systemImage: "arrow.triangle.branch").foregroundStyle(.orange)
            }
            ScrollView {
                Text(request.preview.text).font(.callout.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 200, maxHeight: 420)
            .padding(6)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            Text("This is the text exactly as it will be posted, as you.").font(.caption).foregroundStyle(.secondary)
            if let changed = request.preview.safeguards.summary {
                Text("Made safe to send: \(changed).").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                let moved = request.preview.headCheck != .current
                Button(moved ? "Post Anyway" : "Post") {
                    model.postHeld(request.item, allowMovedHead: moved)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .frame(width: 600)
    }
}
