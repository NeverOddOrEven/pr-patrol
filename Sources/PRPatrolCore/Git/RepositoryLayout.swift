import Foundation

extension AppPaths {
    /// `<owner>` under github.com. Other hosts get their own folder, which no GitHub owner name can collide with.
    private func owner(of repo: RepoRef, under base: URL) -> URL {
        var url = base
        if repo.host.lowercased() != "github.com" {
            url.append(path: "_\(repo.host.lowercased().replacingOccurrences(of: ":", with: "_"))", directoryHint: .isDirectory)
        }
        return url.appending(path: repo.owner, directoryHint: .isDirectory)
    }

    public func mirror(for repo: RepoRef) -> URL {
        owner(of: repo, under: mirrors).appending(path: "\(repo.name).git", directoryHint: .isDirectory)
    }

    public func worktree(for pr: PRRef) -> URL {
        owner(of: pr.repo, under: worktrees)
            .appending(path: pr.repo.name, directoryHint: .isDirectory)
            .appending(path: "pr-\(pr.number)", directoryHint: .isDirectory)
    }

    /// Where a fix session works. Not named `pr-<n>`, so nothing that sweeps review worktrees takes it for one.
    public func fixWorktree(for pr: PRRef) -> URL {
        owner(of: pr.repo, under: worktrees)
            .appending(path: pr.repo.name, directoryHint: .isDirectory)
            .appending(path: "fix-\(pr.number)", directoryHint: .isDirectory)
    }

    public func runDirectory(for pr: PRRef, runID: String) -> URL {
        owner(of: pr.repo, under: runs)
            .appending(path: pr.repo.name, directoryHint: .isDirectory)
            .appending(path: "pr-\(pr.number)", directoryHint: .isDirectory)
            .appending(path: runID, directoryHint: .isDirectory)
    }

    /// Deletes a run's folder, and the pull request's folder once no other run is in it.
    public func removeRunDirectory(for pr: PRRef, runID: String) throws {
        let directory = runDirectory(for: pr, runID: runID)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        guard AppPaths.isContained(directory, in: runs) else {
            throw RunError("Refusing to delete \(directory.path): it isn't inside \(runs.path).")
        }
        try FileManager.default.removeItem(at: directory)
        // Succeeds only once the PR's folder is empty.
        rmdir(directory.deletingLastPathComponent().path)
    }
}
