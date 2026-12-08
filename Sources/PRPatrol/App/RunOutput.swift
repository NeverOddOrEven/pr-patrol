import Foundation
import Observation

/// What a background review has printed, held apart from the model so that a line only redraws the view showing
/// this run. Lines are shown in batches, not one by one.
@Observable
final class RunOutput {
    struct Line: Identifiable {
        let id: Int
        let text: String
    }

    static let limit = 500
    private(set) var lines: [Line] = []
    @ObservationIgnored private var pending: [String] = []
    @ObservationIgnored private var next = 0
    @ObservationIgnored private var flush: Task<Void, Never>?

    func append(_ text: String) {
        pending.append(text)
        guard flush == nil else { return }
        flush = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            self?.show()
        }
    }

    private func show() {
        flush = nil
        let added = pending.suffix(Self.limit).map { text in
            defer { next += 1 }
            return Line(id: next, text: text)
        }
        pending = []
        var lines = self.lines
        lines.append(contentsOf: added)
        if lines.count > Self.limit { lines.removeFirst(lines.count - Self.limit) }
        self.lines = lines
    }
}
