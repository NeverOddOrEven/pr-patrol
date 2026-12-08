import Foundation
import PRPatrolCore

/// A held item's preview, open in a sheet with its Post button.
struct HeldPreviewRequest: Identifiable {
    var item: HeldPosts.Item
    var preview: HeldPostPreview
    var id: Int64 { item.id }
}

extension AppModel {
    func loadHeldPosts() async {
        guard let services else { return }
        let items = (try? await services.heldPosts.waiting()) ?? []
        if items != heldItems { heldItems = items }
    }

    /// Opens the item's preview, from which it is posted.
    func previewHeld(_ item: HeldPosts.Item) {
        Task {
            do {
                guard let services else { return }
                heldPreview = HeldPreviewRequest(item: item, preview: try await services.heldPosts.preview(id: item.id))
            } catch {
                await fail("Couldn't preview it: \(error.localizedDescription)")
                await loadHeldPosts()
            }
        }
    }

    func postHeld(_ item: HeldPosts.Item, allowMovedHead: Bool) {
        Task {
            do {
                try await services?.heldPosts.post(id: item.id, allowMovedHead: allowMovedHead)
                heldNotice = "Posted: \(item.text)."
                syncAfterChange([item.record.prKey])
            } catch {
                await fail("Couldn't post it: \(error.localizedDescription)")
            }
            await loadHeldPosts()
            await reload()
        }
    }

    /// Posts every item whose pull request hasn't moved, and says what was left.
    func postAllHeld() {
        Task {
            guard let services else { return }
            postingAllHeld = true
            defer { postingAllHeld = false }
            let prKeys = heldItems.map(\.record.prKey)
            heldNotice = await services.heldPosts.postAll().summary
            syncAfterChange(prKeys)
            await loadHeldPosts()
            await reload()
        }
    }
}
