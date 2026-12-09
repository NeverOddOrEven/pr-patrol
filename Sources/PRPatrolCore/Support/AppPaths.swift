import Foundation

/// The layout of the PR Patrol home directory (SPEC §3).
public struct AppPaths: Sendable, Equatable {
    public let root: URL

    public init(root: URL) {
        self.root = root.absoluteURL
    }

    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "PRPatrol", directoryHint: .isDirectory)
    }

    public var configFile: URL { root.appending(path: "config.yaml") }
    public var harnesses: URL { root.appending(path: "harnesses", directoryHint: .isDirectory) }
    public var mirrors: URL { root.appending(path: "mirrors", directoryHint: .isDirectory) }
    public var worktrees: URL { root.appending(path: "worktrees", directoryHint: .isDirectory) }
    public var runs: URL { root.appending(path: "runs", directoryHint: .isDirectory) }
    public var logs: URL { root.appending(path: "logs", directoryHint: .isDirectory) }
    /// The agents a running PR Patrol has started, so that a crash that leaves them running is put right afterwards.
    public var running: URL { root.appending(path: "running", directoryHint: .isDirectory) }
    public var stateDatabase: URL { root.appending(path: "state.sqlite") }

    public func createDirectories() throws {
        for directory in [root, harnesses, mirrors, worktrees, runs, logs] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    /// Whether `url` is strictly inside `directory` once symlinks are resolved.
    /// Anything that can't be resolved safely counts as outside.
    public static func isContained(_ url: URL, in directory: URL) -> Bool {
        guard let child = resolvedComponents(url), let parent = resolvedComponents(directory) else {
            return false
        }
        return child.count > parent.count && Array(child.prefix(parent.count)) == parent
    }

    static func resolvedComponents(_ url: URL) -> [String]? {
        var components = url.absoluteURL.pathComponents
        // Collapsing ".." lexically is wrong when the preceding component is a symlink.
        guard !components.contains("..") else { return nil }

        var missing: [String] = []
        var info = stat()
        while components.count > 1, lstat(NSString.path(withComponents: components), &info) != 0 {
            missing.insert(components.removeLast(), at: 0)
        }
        // realpath fails on a dangling symlink, which could point anywhere.
        guard let resolved = realpath(NSString.path(withComponents: components), nil) else { return nil }
        defer { free(resolved) }
        return (String(cString: resolved) as NSString).pathComponents + missing
    }
}
