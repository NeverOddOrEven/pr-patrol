import Foundation

public struct PreparedWorktree: Equatable, Sendable {
    public var url: URL
    public var fetched: FetchedPR
    /// What was done about agent configuration, and what the PR does to it.
    public var analysis: InstructionAnalysis

    public var sanitizer: AgentConfigSanitizer.Report { analysis.files }
}

/// Checks PRs out for review and cleans up after them.
public struct WorktreeManager: Sendable {
    public static let scratch = ".prpatrol"

    let paths: AppPaths
    let git: GitRunner
    let mirrors: MirrorManager

    public init(paths: AppPaths, git: GitRunner, mirrors: MirrorManager) {
        self.paths = paths
        self.git = git
        self.mirrors = mirrors
    }

    /// Fetches the PR and gives it a fresh detached worktree with `.prpatrol/context/` filled in.
    /// - Parameter revision: An earlier head to return to; by default the current one.
    public func prepare(
        _ pr: PRRef, host: GitHubHost, context: PRContext, threads: [ThreadContext], dismissed: [DismissedContext] = [],
        revision: String? = nil, excluding exclusions: AgentConfigSanitizer.Exclusions = .none
    ) async throws -> PreparedWorktree {
        try await mirrors.exclusively(pr.repo) { [self] in
            var fetched = try await mirrors.fetch(pr, host: host, baseRef: context.baseRef)
            let mirror = paths.mirror(for: pr.repo)
            if let revision, revision != fetched.headSha {
                guard revision.wholeMatch(of: /[0-9a-f]{40,64}/) != nil else {
                    throw GitFailure(message: "\(revision) isn't a commit id.")
                }
                fetched.headSha = try await git.text(["--git-dir", mirror.path, "rev-parse", "--verify", "\(revision)^{commit}"])
                fetched.mergeBase = try await git.text(["--git-dir", mirror.path, "merge-base", fetched.baseSha, fetched.headSha])
            }
            let worktree = paths.worktree(for: pr)
            guard AppPaths.isContained(worktree, in: paths.worktrees) else {
                throw GitFailure(message: "Refusing to check out into \(worktree.path): it isn't inside \(paths.worktrees.path).")
            }
            try await removeWorktree(at: worktree, mirror: mirror)
            try FileManager.default.createDirectory(at: worktree.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = try await git.run(
                ["--git-dir", mirror.path, "worktree", "add", "--quiet", "--detach", "--force", worktree.path, fetched.headSha]
            )
            let report = try await AgentConfigSanitizer.apply(
                git: git, gitDirectory: mirror, worktree: worktree, headSha: fetched.headSha, baseSha: fetched.baseSha,
                excluding: exclusions
            )
            // A record of it must never stop a review from starting.
            let analysis = (try? await InstructionAnalysis.analyze(
                git: git, gitDirectory: mirror, headSha: fetched.headSha, baseSha: fetched.baseSha,
                mergeBase: fetched.mergeBase, report: report
            )) ?? InstructionAnalysis(
                headSha: fetched.headSha, baseSha: fetched.baseSha, mergeBase: fetched.mergeBase, files: report,
                changes: [], imports: [], truncated: true
            )
            var context = context
            context.headSha = fetched.headSha
            context.baseSha = fetched.baseSha
            context.mergeBase = fetched.mergeBase
            try await writeContext(context, threads: threads, dismissed: dismissed, into: worktree, mirror: mirror)
            return PreparedWorktree(url: worktree, fetched: fetched, analysis: analysis)
        }
    }

    private func writeContext(
        _ context: PRContext, threads: [ThreadContext], dismissed: [DismissedContext], into worktree: URL, mirror: URL
    ) async throws {
        let directory = SafeDirectory(worktree)
        // The PR may track something under this name, even a link.
        try directory.remove(Self.scratch)
        func diff(_ extra: [String]) async throws -> Data {
            try await git.run(
                ["--git-dir", mirror.path, "diff"] + DiffFingerprint.options + extra + [context.mergeBase, context.headSha, "--"]
            )
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try directory.write(try encoder.encode(context), to: "\(Self.scratch)/context/pr.json")
        try directory.write(try encoder.encode(threads), to: "\(Self.scratch)/context/threads.json")
        try directory.write(try encoder.encode(dismissed), to: "\(Self.scratch)/context/dismissed.json")
        try directory.write(try await diff([]), to: "\(Self.scratch)/context/diff.patch")
        try directory.write(try await diff(["--name-status"]), to: "\(Self.scratch)/context/files.txt")

        // A tracked `.prpatrol` would otherwise show as deleted.
        let tracked = try await git.run(["ls-files", "-z", "--", Self.scratch], in: worktree)
        if !tracked.isEmpty {
            _ = try await git.run(["update-index", "--skip-worktree", "-z", "--stdin"], in: worktree, input: tracked)
        }
    }

    func assertInsideWorktrees(_ url: URL) throws {
        guard AppPaths.isContained(url, in: paths.worktrees) else {
            throw GitFailure(message: "Refusing to delete \(url.path): it isn't inside \(paths.worktrees.path).")
        }
    }

    func removeWorktree(at worktree: URL, mirror: URL) async throws {
        if FileManager.default.fileExists(atPath: worktree.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: worktree.path)) != nil {
            try assertInsideWorktrees(worktree)
            _ = try? await git.run(["--git-dir", mirror.path, "worktree", "remove", "--force", "--force", worktree.path])
            if FileManager.default.fileExists(atPath: worktree.path) {
                try assertInsideWorktrees(worktree)
                try FileManager.default.removeItem(at: worktree)
            }
        }
        if FileManager.default.fileExists(atPath: mirror.path) {
            _ = try await git.run(["--git-dir", mirror.path, "worktree", "prune", "--expire=now"])
        }
    }

    /// Removes a PR's worktree and refs. Run history is kept.
    /// - Parameters:
    ///   - keepingRefs: For a PR that is still open, whose refs hold its head and the commit last reviewed.
    ///   - busy: Asked once the mirror is held, so a session starting meanwhile keeps its worktree.
    @discardableResult
    public func remove(
        _ pr: PRRef, keepingRefs: Bool = false, unless busy: @escaping @Sendable () async -> Bool = { false }
    ) async throws -> Bool {
        try await mirrors.exclusively(pr.repo) { [self] in
            if await busy() { return false }
            let mirror = paths.mirror(for: pr.repo)
            let hasMirror = FileManager.default.fileExists(atPath: mirror.path)
            if hasMirror { try await mirrors.restoreConfiguration(of: pr.repo) }
            try await removeWorktree(at: paths.worktree(for: pr), mirror: mirror)
            if hasMirror, !keepingRefs { try await mirrors.deleteRefs(for: pr) }
            return true
        }
    }

    public func hasWorktree(_ pr: PRRef) -> Bool {
        FileManager.default.fileExists(atPath: paths.worktree(for: pr).path)
    }

    private func folder(for repo: RepoRef) -> URL {
        paths.worktree(for: PRRef(repo: repo, number: 0)).deletingLastPathComponent()
    }

    private func checkedOut(in repo: RepoRef) -> Set<Int> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder(for: repo).path)) ?? []
        return Set(names.filter { $0.hasPrefix("pr-") }.compactMap { Int($0.dropFirst(3)) })
    }

    /// PRs that have a worktree or refs.
    public func numbers(in repo: RepoRef) async throws -> Set<Int> {
        try await mirrors.referencedPRs(in: repo).union(checkedOut(in: repo))
    }

    /// Reconnects worktrees to their mirror after the PR Patrol home has moved.
    public func repair(repo: RepoRef) async throws {
        try await mirrors.exclusively(repo) { [self] in
            let mirror = paths.mirror(for: repo)
            let worktrees = checkedOut(in: repo).sorted().map { paths.worktree(for: PRRef(repo: repo, number: $0)).path }
                + fixNumbers(in: repo).sorted().map { paths.fixWorktree(for: PRRef(repo: repo, number: $0)).path }
            guard FileManager.default.fileExists(atPath: mirror.path), !worktrees.isEmpty else { return }
            try await mirrors.restoreConfiguration(of: repo)
            _ = try await git.run(["--git-dir", mirror.path, "worktree", "repair"] + worktrees)
        }
    }

    /// Removes worktrees and refs left behind by PRs that are no longer open.
    /// - Parameters:
    ///   - keep: PRs that are still open, or in use.
    ///   - keepingRefsOf: PRs that lose only their worktree.
    @discardableResult
    public func sweep(
        repo: RepoRef, keeping keep: Set<Int>, keepingRefsOf refsKept: Set<Int> = [],
        unless busy: @escaping @Sendable (PRRef) async -> Bool = { _ in false }
    ) async throws -> [Int] {
        var removed: [Int] = []
        for number in try await numbers(in: repo).subtracting(keep).sorted() {
            let pr = PRRef(repo: repo, number: number)
            if try await remove(pr, keepingRefs: refsKept.contains(number), unless: { await busy(pr) }) { removed.append(number) }
        }
        return removed
    }
}
