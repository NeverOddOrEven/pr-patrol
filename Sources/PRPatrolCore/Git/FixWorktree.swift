import Foundation

/// A fix session's checkout, as it stands.
public struct FixWorktreeState: Equatable, Sendable {
    public var url: URL
    public var branch: String
    public var tip: String
    /// Paths with changes not yet committed. PR Patrol's own files and the sanitizer's swaps don't count.
    public var uncommitted: [String]
    /// Commits that the pull request's head doesn't have, whether checked out or on the pull request's own branch
    /// here. Nil when that can't be told.
    public var unpushed: Int?

    /// Nothing would be lost by removing it.
    public var isSettled: Bool { uncommitted.isEmpty && unpushed == 0 }
}

/// Where a fix worktree's HEAD is.
public enum FixHead: Equatable, Sendable {
    case onBranch
    case detached
    case other(branch: String)
}

public struct PreparedFix: Equatable, Sendable {
    public var url: URL
    public var fetched: FetchedPR
    public var branch: String
    /// Where the worktree's HEAD is, which an earlier session may have moved off the branch.
    public var head: FixHead
    /// The commit checked out.
    public var tip: String
    /// The worktree carries work from an earlier session.
    public var reused: Bool
    /// The branch has the pull request's current head in it.
    public var containsHead: Bool
    /// How the branch stands against the base branch as fetched, if git could tell.
    public var status: BranchStatus?
}

/// Fix sessions work in a checkout of their own, on a local branch named as the pull request's is, kept apart from the
/// review worktree so that a review, deleting a run, or a sweep of review worktrees never takes uncommitted or unpushed
/// work with it.
extension WorktreeManager {
    /// What a fix session is given about the pull request, besides its branch.
    public struct FixInputs: Sendable {
        public var context: PRContext
        public var feedback: FeedbackContext
        /// The GitHub login of each commit's author, by commit id, as far as GitHub can name them.
        public var logins: [String: String]
        public var viewer: String?

        public init(context: PRContext, feedback: FeedbackContext, logins: [String: String] = [:], viewer: String? = nil) {
            self.context = context
            self.feedback = feedback
            self.logins = logins
            self.viewer = viewer
        }
    }

    /// Fetches the PR and gives it a fix worktree on `branch`, the pull request's own branch name. One that still holds
    /// work is reused as it is; one that holds none is made afresh at the current head, resetting a local branch of that
    /// name. Either way its agent configuration is replaced as a review worktree's is.
    /// - Parameter stack: The stack it is in, for `context/stack.json` and the patches of the pull requests above it,
    ///   as a review that knows about the stack gets them.
    public func prepareFix(
        _ pr: PRRef, host: GitHubHost, branch: String, inputs: FixInputs,
        excluding exclusions: AgentConfigSanitizer.Exclusions = .none, stack: StackRequest? = nil
    ) async throws -> PreparedFix {
        try await mirrors.exclusively(pr.repo) { [self] in
            let fetched = try await mirrors.fetch(pr, host: host, baseRef: inputs.context.baseRef)
            let mirror = paths.mirror(for: pr.repo)
            let worktree = paths.fixWorktree(for: pr)
            guard AppPaths.isContained(worktree, in: paths.worktrees) else {
                throw GitFailure(message: "Refusing to check out into \(worktree.path): it isn't inside \(paths.worktrees.path).")
            }
            var reused = false
            var keep = false
            if isCheckedOut(worktree) {
                let state = try await inspectFix(pr, headSha: fetched.headSha, branch: branch)
                keep = state.map { !$0.isSettled || ($0.tip == fetched.headSha && $0.branch == branch) } ?? false
                reused = state.map { !$0.isSettled } ?? false
                if keep, let state, state.branch != branch, state.uncommitted.isEmpty {
                    try await returnToBranch(branch, from: state.tip, head: fetched.headSha, worktree: worktree, mirror: mirror)
                }
            }
            if !keep {
                try await removeWorktree(at: worktree, mirror: mirror)
                // Pull requests from two forks can share a branch name; two checkouts of one branch would move each other.
                if let other = try await worktreeHolding(branch: branch, mirror: mirror) {
                    throw GitFailure(
                        message: "The branch \(branch) is checked out for another pull request's fix, in \(other). Discard that fix first."
                    )
                }
                // `-B` moves the branch, and the mirror keeps no reflog.
                try await keepAside([branchTip(branch, mirror: mirror)], of: pr, unlessIn: fetched.headSha, mirror: mirror)
                try FileManager.default.createDirectory(at: worktree.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Checked out by the sanitizer, so that the PR's configuration is never written here.
                _ = try await git.run([
                    "--git-dir", mirror.path, "worktree", "add", "--quiet", "--no-checkout", "-B", branch, worktree.path, fetched.headSha,
                ])
            }
            let tip = try await git.text(["rev-parse", "HEAD"], in: worktree)
            // Again on every launch, against what is checked out now: commits made since may have brought configuration in.
            _ = try await AgentConfigSanitizer.apply(
                git: git, gitDirectory: mirror, worktree: worktree, headSha: tip, baseSha: fetched.baseSha, excluding: exclusions,
                containment: .sparse(patternFile: try await sparsePatternFile(of: worktree, mirror: mirror), populate: !keep)
            )
            var inputs = inputs
            inputs.context.headSha = fetched.headSha
            inputs.context.baseSha = fetched.baseSha
            inputs.context.mergeBase = fetched.mergeBase
            try await writeFixContext(inputs, into: worktree, mirror: mirror)
            if let stack {
                _ = try await writeStack(stack, headSha: fetched.headSha, host: host, into: worktree, mirror: mirror)
            }
            let current = try await currentBranch(worktree)
            return PreparedFix(
                url: worktree, fetched: fetched, branch: branch,
                head: current == branch ? .onBranch : current.map { .other(branch: $0) } ?? .detached, tip: tip, reused: reused,
                containsHead: await isAncestor(fetched.headSha, of: tip, mirror: mirror),
                status: try? await BranchStatus.compute(git: git, mirror: mirror, base: fetched.baseSha, head: tip)
            )
        }
    }

    /// Where git reads the worktree's sparse-checkout patterns, relative to the mirror. The worktree's `.git` file says
    /// where its administrative folder is, and the agent can rewrite it, so the answer must be one of the mirror's.
    private func sparsePatternFile(of worktree: URL, mirror: URL) async throws -> String {
        let path = try await git.text(["rev-parse", "--path-format=absolute", "--git-path", "info/sparse-checkout"], in: worktree)
        let file = URL(filePath: path)
        guard AppPaths.isContained(file, in: mirror.appending(path: "worktrees")),
              let components = AppPaths.resolvedComponents(file), let root = AppPaths.resolvedComponents(mirror)
        else { throw GitFailure(message: "\(worktree.path) isn't one of the mirror's worktrees any more.") }
        return components.dropFirst(root.count).joined(separator: "/")
    }

    /// Where the local branch is, if there is one.
    private func branchTip(_ branch: String, mirror: URL) async -> String? {
        let sha = try? await git.text(["--git-dir", mirror.path, "rev-parse", "--verify", "--quiet", "refs/heads/\(branch)^{commit}"])
        return sha.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Gives each commit that `head` doesn't have a ref of its own, so that it outlasts the branch or worktree that
    /// held it. The name ends in the commit, which `referencedPRs` doesn't read as a pull request's number.
    private func keepAside(_ commits: [String?], of pr: PRRef, unlessIn head: String?, mirror: URL) async throws {
        for commit in Set(commits.compactMap { $0 }) {
            // The agent can rewrite the worktree's `.git`, so its HEAD needn't be a commit of this repository.
            guard commit.wholeMatch(of: /[0-9a-f]{40,64}/) != nil,
                  (try? await git.run(["--git-dir", mirror.path, "cat-file", "-e", "\(commit)^{commit}"])) != nil
            else { continue }
            if let head, await isAncestor(commit, of: head, mirror: mirror) { continue }
            _ = try await git.run(["--git-dir", mirror.path, "update-ref", Self.keptRef(pr.number, commit), commit])
        }
    }

    static func keptRef(_ number: Int, _ commit: String) -> String { "refs/prpatrol/kept/\(number)/\(commit)" }

    /// Checks the pull request's branch out again in a clean worktree whose HEAD an earlier session left elsewhere,
    /// unless HEAD holds commits of its own. The sparse checkout keeps the pull request's configuration out.
    private func returnToBranch(_ branch: String, from tip: String, head: String, worktree: URL, mirror: URL) async throws {
        guard let branchTip = await branchTip(branch, mirror: mirror) else { return }
        let own = try? await git.text(["--git-dir", mirror.path, "rev-list", "--count", tip, "^\(branchTip)", "^\(head)"])
        guard own == "0" else { return }
        _ = try? await git.run(["checkout", "--quiet", branch, "--"], in: worktree)
    }

    /// The other worktree that has `branch` checked out, if one does. The caller holds the repository's lock.
    private func worktreeHolding(branch: String, mirror: URL) async throws -> String? {
        let listing = try await git.text(["--git-dir", mirror.path, "worktree", "list", "--porcelain"])
        var path: String?
        for line in listing.split(separator: "\n").map(String.init) {
            if line.hasPrefix("worktree ") { path = String(line.dropFirst(9)) }
            if line == "branch refs/heads/\(branch)" { return path ?? "another worktree" }
        }
        return nil
    }

    private func currentBranch(_ worktree: URL) async throws -> String? {
        let name = try? await git.text(["symbolic-ref", "--quiet", "--short", "HEAD"], in: worktree)
        return name.flatMap { $0.isEmpty ? nil : $0 }
    }

    private func writeFixContext(_ inputs: FixInputs, into worktree: URL, mirror: URL) async throws {
        let context = inputs.context
        let directory = SafeDirectory(worktree)
        try directory.remove("\(Self.scratch)/context")
        func diff(_ extra: [String]) async throws -> Data {
            try await git.run(
                ["--git-dir", mirror.path, "diff"] + DiffFingerprint.options + extra + [context.mergeBase, context.headSha, "--"]
            )
        }
        let log = try await git.run([
            "--git-dir", mirror.path, "log", "--reverse", "-z", "--max-count=500", "--format=\(CommitContext.logFormat)",
            "\(context.mergeBase)..\(context.headSha)", "--",
        ])
        let commits = CommitContext.list(log: log, logins: inputs.logins, viewer: inputs.viewer)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try directory.write(try encoder.encode(context), to: "\(Self.scratch)/context/pr.json")
        try directory.write(try encoder.encode(inputs.feedback), to: "\(Self.scratch)/context/feedback.json")
        try directory.write(try encoder.encode(commits), to: "\(Self.scratch)/context/commits.json")
        try directory.write(try await diff([]), to: "\(Self.scratch)/context/diff.patch")
        try directory.write(try await diff(["--name-status"]), to: "\(Self.scratch)/context/files.txt")

        // A tracked `.prpatrol` would otherwise show as deleted, and be committed as deleted.
        let tracked = try await git.run(["ls-files", "-z", "--", Self.scratch], in: worktree)
        if !tracked.isEmpty {
            _ = try await git.run(["update-index", "--skip-worktree", "-z", "--stdin"], in: worktree, input: tracked)
        }
    }

    /// The fix worktree's state, if it has one. Nothing would be lost by removing it once it is settled.
    /// - Parameter branch: The pull request's own branch, whose commits count as unpushed wherever HEAD is.
    public func fixState(_ pr: PRRef, headSha: String?, branch: String?) async throws -> FixWorktreeState? {
        guard isCheckedOut(paths.fixWorktree(for: pr)) else { return nil }
        return try await mirrors.exclusively(pr.repo) { [self] in
            try await inspectFix(pr, headSha: headSha, branch: branch)
        }
    }

    /// The caller holds the repository's lock.
    func inspectFix(_ pr: PRRef, headSha: String?, branch: String?) async throws -> FixWorktreeState? {
        let worktree = paths.fixWorktree(for: pr)
        let mirror = paths.mirror(for: pr.repo)
        guard isCheckedOut(worktree), FileManager.default.fileExists(atPath: mirror.path) else { return nil }
        // The agent can write the mirror's configuration, and git reads it here.
        try await mirrors.restoreConfiguration(of: pr.repo)
        let tip = try await git.text(["rev-parse", "HEAD"], in: worktree)
        // A session may be at work here: without this, status takes the index lock to save what it refreshed, and
        // a commit or rebase of the agent's that meets the lock fails.
        let status = try await git.run(
            ["--no-optional-locks", "status", "--porcelain=v1", "-z", "--untracked-files=all"], in: worktree
        )
        var unpushed: Int?
        if let headSha, headSha.wholeMatch(of: /[0-9a-f]{40,64}/) != nil {
            // An earlier session may have left HEAD elsewhere, with its commits still on the branch.
            var tips = [tip]
            if let branch, let branchTip = await branchTip(branch, mirror: mirror) { tips.append(branchTip) }
            unpushed = Int((try? await git.text(["--git-dir", mirror.path, "rev-list", "--count"] + tips + ["^\(headSha)"])) ?? "")
        }
        return FixWorktreeState(
            url: worktree, branch: try await currentBranch(worktree) ?? "(detached)", tip: tip,
            uncommitted: Self.statusPaths(status), unpushed: unpushed
        )
    }

    /// The paths in `git status --porcelain=v1 -z` output. A rename's second entry, its old path, isn't one.
    static func statusPaths(_ output: Data) -> [String] {
        var paths: [String] = []
        var skipNext = false
        for entry in String(decoding: output, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: true) {
            if skipNext {
                skipNext = false
                continue
            }
            guard entry.count > 3 else { continue }
            let codes = entry.prefix(2)
            skipNext = codes.contains("R") || codes.contains("C")
            paths.append(String(entry.dropFirst(3)))
        }
        return paths
    }

    /// Removes the fix worktree.
    /// - Parameters:
    ///   - onlyIfSettled: Leaves it alone when it has uncommitted or unpushed work, or when that can't be told.
    ///   - busy: Asked once the mirror is held, so a session starting meanwhile keeps its worktree.
    /// - Returns: Whether it was removed.
    @discardableResult
    public func removeFix(
        _ pr: PRRef, headSha: String?, branch: String?, onlyIfSettled: Bool, unless busy: @escaping @Sendable () async -> Bool = { false }
    ) async throws -> Bool {
        let worktree = paths.fixWorktree(for: pr)
        guard FileManager.default.fileExists(atPath: worktree.path) || isCheckedOut(worktree) else { return false }
        return try await mirrors.exclusively(pr.repo) { [self] in
            if await busy() { return false }
            if onlyIfSettled {
                guard let state = try? await inspectFix(pr, headSha: headSha, branch: branch), state.isSettled else { return false }
            }
            let mirror = paths.mirror(for: pr.repo)
            if FileManager.default.fileExists(atPath: mirror.path) {
                try await mirrors.restoreConfiguration(of: pr.repo)
                // The branch stays, as it may be the mirror's own HEAD, but the next fix resets it, and a detached
                // HEAD's commits go with the worktree.
                var tips: [String?] = []
                if isCheckedOut(worktree) { tips.append(try? await git.text(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], in: worktree)) }
                if let branch { tips.append(await branchTip(branch, mirror: mirror)) }
                try await keepAside(tips, of: pr, unlessIn: headSha, mirror: mirror)
            }
            try await removeWorktree(at: worktree, mirror: mirror)
            return true
        }
    }

    /// PRs in the repository with a fix worktree.
    public func fixNumbers(in repo: RepoRef) -> Set<Int> {
        let folder = paths.fixWorktree(for: PRRef(repo: repo, number: 0)).deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Set(names.filter { $0.hasPrefix("fix-") }.compactMap { Int($0.dropFirst(4)) })
    }

    public func hasFixWorktree(_ pr: PRRef) -> Bool {
        isCheckedOut(paths.fixWorktree(for: pr))
    }

    func isCheckedOut(_ worktree: URL) -> Bool {
        FileManager.default.fileExists(atPath: worktree.appending(path: ".git").path)
    }

    func isAncestor(_ ancestor: String, of descendant: String, mirror: URL) async -> Bool {
        if ancestor == descendant { return true }
        return (try? await git.run(["--git-dir", mirror.path, "merge-base", "--is-ancestor", ancestor, descendant])) != nil
    }
}
