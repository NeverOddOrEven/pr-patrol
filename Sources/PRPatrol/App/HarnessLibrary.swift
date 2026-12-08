import PRPatrolCore
import SwiftUI

/// The harnesses of one PR Patrol home, with unsaved edits that outlive leaving the Review Harnesses list.
@Observable
final class HarnessLibrary {
    private(set) var entries: [HarnessEntry] = []
    var selection: String?
    var drafts: [String: Harness] = [:]
    var failure: String?

    @ObservationIgnored private(set) var store: HarnessStore

    init(paths: AppPaths) {
        store = HarnessStore(paths: paths)
    }

    func open(_ paths: AppPaths) {
        store = HarnessStore(paths: paths)
        drafts = [:]
        selection = nil
        perform { try store.seed() }
    }

    func reload() {
        perform {}
    }

    /// Runs a change to the harness files, then rereads them.
    @discardableResult
    func perform<Value>(_ change: () throws -> Value) -> Value? {
        var result: Value?
        do {
            result = try change()
        } catch {
            failure = error.localizedDescription
        }
        do {
            entries = try store.list()
        } catch {
            entries = []
            failure = error.localizedDescription
        }
        if selection == nil || !entries.contains(where: { $0.id == selection }) {
            selection = entries.first?.id
        }
        return result
    }

    func add(_ change: () throws -> Harness) {
        if let harness = perform(change) { selection = harness.id }
    }

    /// A new harness, blank or from a template, for the user to name before it is saved.
    func prototype(from template: HarnessTemplate?) -> Harness? {
        perform {
            let name = template?.title ?? "New harness"
            let id = try store.unusedID(for: name)
            return template?.harness(id: id, name: name) ?? Harness(id: id, name: name, body: "## How to review\n\n")
        }
    }

    func create(_ harness: Harness) {
        add {
            try store.create(harness)
            return harness
        }
    }

    func save(_ harness: Harness) {
        if perform({ try store.save(harness) }) != nil {
            drafts[harness.id] = nil
        }
    }

    func delete(_ id: String) {
        drafts[id] = nil
        perform { try store.delete(id) }
    }

    func rename(_ id: String, to newID: String, name: String) -> Bool {
        guard let renamed = perform({ try store.rename(id, to: newID, name: name) }) else { return false }
        if var draft = drafts.removeValue(forKey: id) {
            draft.id = newID
            draft.name = name
            drafts[newID] = draft == renamed ? nil : draft
        }
        selection = newID
        return true
    }
}
