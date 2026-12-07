import Foundation

/// Whether a pull request's branch has everything on its base branch, and whether bringing it up to date would
/// conflict. Worked out in the mirror, without a checkout.
public struct BranchStatus: Codable, Equatable, Sendable {
    public var headSha: String
    public var baseSha: String
    /// Commits on the base branch that the pull request's branch doesn't have.
    public var behind: Int
    /// Files that would be left conflicted by bringing the base branch in, at most `listLimit` of them.
    public var conflicts: [String]
    /// How many files would be, listed or not. Nil when git couldn't tell, as for branches with no history in common.
    public var conflictCount: Int?

    public static let listLimit = 20

    public init(headSha: String, baseSha: String, behind: Int, conflicts: [String] = [], conflictCount: Int? = 0) {
        self.headSha = headSha
        self.baseSha = baseSha
        self.behind = behind
        self.conflicts = conflicts
        self.conflictCount = conflictCount
    }

    public var needsRebase: Bool { behind > 0 }
    public var hasConflicts: Bool { (conflictCount ?? 0) > 0 }

    /// "4 commits behind main, with conflicts in a.swift and b.swift", for showing.
    public func summary(base: String) -> String {
        guard needsRebase else { return "Up to date with \(base)" }
        let behindLine = "\(behind == 1 ? "1 commit" : "\(behind) commits") behind \(base)"
        switch conflictCount {
        case nil: return behindLine + ". Whether it conflicts couldn't be told."
        case 0?: return behindLine + ", without conflicts"
        case let count?:
            var files = conflicts
            if count > conflicts.count { files.append("\(count - conflicts.count) more") }
            let list = files.count > 1 ? files.dropLast().joined(separator: ", ") + " and " + files.last! : files.joined()
            return behindLine + ", with conflicts in \(list)"
        }
    }

    /// Whether it was worked out for the pull request's head and base as they are now.
    public func describes(_ pr: PRRecord) -> Bool { headSha == pr.headSha && baseSha == pr.baseSha }

    /// The caller holds the repository's lock, and both commits are in the mirror.
    static func compute(git: GitRunner, mirror: URL, base: String, head: String) async throws -> BranchStatus {
        let count = try await git.text(["--git-dir", mirror.path, "rev-list", "--count", "\(head)..\(base)", "--"])
        let behind = Int(count) ?? 0
        guard behind > 0 else { return BranchStatus(headSha: head, baseSha: base, behind: 0) }
        // Exits 1 for a merge with conflicts. Any other failure, such as histories with nothing in common, is no answer.
        guard let merge = try? await git.answer(
            ["--git-dir", mirror.path, "merge-tree", "--write-tree", "-z", "--name-only", "--no-messages", base, head],
            answers: [0, 1]
        ) else {
            return BranchStatus(headSha: head, baseSha: base, behind: behind, conflictCount: nil)
        }
        let files = merge.status == 0 ? [] : conflictedFiles(merge.output)
        return BranchStatus(
            headSha: head, baseSha: base, behind: behind, conflicts: Array(files.prefix(listLimit)), conflictCount: files.count
        )
    }

    /// The paths after the tree id in `merge-tree --write-tree -z --name-only --no-messages` output.
    static func conflictedFiles(_ output: Data) -> [String] {
        String(decoding: output, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: true).dropFirst().map(String.init)
    }
}

/// Works out a pull request's `BranchStatus`.
public protocol BranchChecking: Sendable {
    func branchStatus(for pr: PRRef, host: GitHubHost, baseRef: String, baseSha: String, headSha: String) async throws -> BranchStatus
}

extension MirrorManager: BranchChecking {
    /// Fetches only when the mirror lacks either commit: after the first pull request in a repository has brought in a
    /// new base commit, the rest are answered locally.
    public func branchStatus(
        for pr: PRRef, host: GitHubHost, baseRef: String, baseSha: String, headSha: String
    ) async throws -> BranchStatus {
        try await exclusively(pr.repo) { [self] in
            let mirror = paths.mirror(for: pr.repo)
            var (base, head) = (baseSha, headSha)
            if await hasCommit(base, in: pr.repo), await hasCommit(head, in: pr.repo) {
                // The agent can write the mirror's configuration, and git reads it.
                try await restoreConfiguration(of: pr.repo)
            } else {
                let fetched = try await fetch(pr, host: host, baseRef: baseRef)
                (base, head) = (fetched.baseSha, fetched.headSha)
            }
            return try await BranchStatus.compute(git: git, mirror: mirror, base: base, head: head)
        }
    }

    private func hasCommit(_ sha: String, in repo: RepoRef) async -> Bool {
        let mirror = paths.mirror(for: repo)
        guard sha.wholeMatch(of: /[0-9a-f]{40,64}/) != nil, FileManager.default.fileExists(atPath: mirror.path) else { return false }
        return (try? await git.run(["--git-dir", mirror.path, "cat-file", "-e", "\(sha)^{commit}"])) != nil
    }
}
