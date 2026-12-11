import Foundation

/// One action waiting to run after a delay. Scheduling another replaces it.
@MainActor
public final class DelayedAction {
    private var waiting: Task<Void, Never>?

    public init() {}

    public func schedule(after delay: Duration, _ action: @escaping @MainActor () async -> Void) {
        waiting?.cancel()
        waiting = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            // In a task of its own: what the action does may schedule again, which cancels the wait, and the action
            // must not run cancelled.
            Task { await action() }
        }
    }

    public func cancel() {
        waiting?.cancel()
        waiting = nil
    }
}
