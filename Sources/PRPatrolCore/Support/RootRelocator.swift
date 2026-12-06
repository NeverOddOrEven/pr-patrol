import Foundation

/// Moves PR Patrol's data from one home directory to another.
public enum RootRelocator {
    public enum Failure: LocalizedError, Equatable {
        case sameDirectory
        case nested
        case destinationOccupied([String])

        public var errorDescription: String? {
            switch self {
            case .sameDirectory: "That is already the PR Patrol home."
            case .nested: "The new home can't be inside the current one, or contain it."
            case .destinationOccupied(let names):
                "The destination already contains \(names.joined(separator: ", "))."
            }
        }
    }

    static let entries = [
        "config.yaml", "harnesses", "mirrors", "worktrees", "runs",
        "state.sqlite", "state.sqlite-wal", "state.sqlite-shm", "logs",
    ]

    /// Moves only PR Patrol's own entries, never other files in either directory.
    public static func move(from source: URL, to destination: URL) throws {
        let files = FileManager.default
        guard let from = AppPaths.resolvedComponents(source),
              let to = AppPaths.resolvedComponents(destination)
        else { throw Failure.nested }

        // Compared without case because the default APFS volume ignores it.
        let lowerFrom = from.map { $0.lowercased() }
        let lowerTo = to.map { $0.lowercased() }
        if lowerFrom == lowerTo { throw Failure.sameDirectory }
        if lowerTo.starts(with: lowerFrom) || lowerFrom.starts(with: lowerTo) { throw Failure.nested }

        let present = entries.filter { files.fileExists(atPath: source.appending(path: $0).path) }
        let occupied = present.filter { files.fileExists(atPath: destination.appending(path: $0).path) }
        guard occupied.isEmpty else { throw Failure.destinationOccupied(occupied) }

        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        var moved: [String] = []
        do {
            for name in present {
                try files.moveItem(at: source.appending(path: name), to: destination.appending(path: name))
                moved.append(name)
            }
        } catch {
            for name in moved.reversed() {
                try? files.moveItem(at: destination.appending(path: name), to: source.appending(path: name))
            }
            throw error
        }
    }
}
