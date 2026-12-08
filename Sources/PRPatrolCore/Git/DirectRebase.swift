import Foundation

/// Who the user commits as, from their own global git configuration, which nothing else here reads.
public struct GitCommitter: Equatable, Sendable {
    public var name: String
    public var email: String

    public init(name: String, email: String) {
        self.name = name
        self.email = email
    }
}

public struct GitIdentity: Equatable, Sendable {
    /// Nil when git has no name or no email for the user.
    public var committer: GitCommitter?
    /// The user signs their commits, which takes their own git and keys.
    public var signsCommits: Bool

    public init(committer: GitCommitter?, signsCommits: Bool = false) {
        self.committer = committer
        self.signsCommits = signsCommits
    }

    /// From `git config --null --get-regexp` output. A later setting of a name replaces an earlier one, as in git.
    static func parse(_ output: String) -> GitIdentity {
        var values: [String: String] = [:]
        for entry in output.split(separator: "\0") {
            // A setting with an empty value ends in the newline; only one with no value at all means true.
            let parts = entry.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            values[parts[0].lowercased()] = parts.count > 1 ? parts[1] : "true"
        }
        let name = values["user.name"]?.trimmingCharacters(in: .whitespaces) ?? ""
        let email = values["user.email"]?.trimmingCharacters(in: .whitespaces) ?? ""
        return GitIdentity(
            committer: name.isEmpty || email.isEmpty ? nil : GitCommitter(name: name, email: email),
            signsCommits: ["true", "yes", "on", "1"].contains(values["commit.gpgsign"]?.lowercased() ?? "")
        )
    }
}

extension GitRunner {
    /// Read with the user's own configuration, unlike every other command here, and for these three settings only.
    public func identity() async -> GitIdentity {
        let output = try? await runUnconfined(
            ["config", "--global", "--includes", "--null", "--get-regexp", "^(user\\.name|user\\.email|commit\\.gpgsign)$"]
        )
        return GitIdentity.parse(output ?? "")
    }
}

/// How rebasing a pull request's branch without an agent came out.
public enum DirectRebase: Equatable, Sendable {
    /// The branch on GitHub went from one commit to the other, with this many commits on top of the base.
    case pushed(from: String, to: String, commits: Int)
    /// It takes someone's judgement, so nothing was changed. Why, as the end of a sentence.
    case needsSession(String)
    /// Stacked on a pull request that was just rebased, it already builds on that one's new head.
    case upToDate
}

/// For a pull request stacked on one that was just rebased: that one's head after the rebase, and before it.
public struct RebaseOnto: Equatable, Sendable {
    public var new: String
    public var old: String

    public init(new: String, old: String) {
        self.new = new
        self.old = old
    }
}

extension WorktreeManager {
    /// Rebases the pull request's branch onto its base branch as fetched now, and pushes the result with a lease on the
    /// head as fetched now. The rebase is git's own, run in a checkout made for it and removed after, with the user's
    /// name and email. Nothing is pushed unless the whole rebase went through.
    /// - Parameters:
    ///   - identity: Where the user's name and email come from. Nil reads their global git configuration.
    ///   - onto: For a pull request stacked on one just rebased: its commits since that one's old head go onto the new
    ///     one, so the commits the rebase replaced don't come along.
    public func rebaseAndPush(
        _ pr: PRRef, host: GitHubHost, baseRef: String, branch: String, pushURL: String,
        identity: (@Sendable () async -> GitIdentity)? = nil, onto: RebaseOnto? = nil
    ) async throws -> DirectRebase {
        for sha in [onto?.new, onto?.old].compactMap({ $0 }) where sha.wholeMatch(of: /[0-9a-f]{40,64}/) == nil {
            throw GitFailure(message: "\(sha) isn't a commit id.")
        }
        return try await mirrors.exclusively(pr.repo) { [self] in
            let fetched = try await mirrors.fetch(pr, host: host, baseRef: baseRef)
            let mirror = paths.mirror(for: pr.repo)
            func isAncestor(_ commit: String, of head: String) async -> Bool {
                (try? await git.run(["--git-dir", mirror.path, "merge-base", "--is-ancestor", commit, head])) != nil
            }
            var status: BranchStatus?
            if let onto {
                if await isAncestor(onto.new, of: fetched.headSha) { return .upToDate }
            } else {
                let computed = try await BranchStatus.compute(git: git, mirror: mirror, base: fetched.baseSha, head: fetched.headSha)
                guard computed.needsRebase else {
                    throw GitFailure(message: "There's nothing to rebase: the branch already has everything on \(baseRef).")
                }
                status = computed
            }
            // A rebased branch would leave that work on commits GitHub no longer has.
            let fix = paths.fixWorktree(for: pr)
            if isCheckedOut(fix), try await inspectFix(pr, headSha: fetched.headSha)?.isSettled != true {
                return .needsSession("its branch worktree holds changes or commits that aren't on GitHub")
            }
            if let status, status.hasConflicts {
                return .needsSession("the rebase would conflict (\(status.summary(base: baseRef)))")
            }
            let who: GitIdentity
            if let identity {
                who = await identity()
            } else {
                who = await git.identity()
            }
            if who.signsCommits {
                return .needsSession("you sign your commits, which takes your own git and keys")
            }
            guard let committer = who.committer else {
                return .needsSession("git has no name and email for you in its global configuration")
            }

            let scratch = fix.deletingLastPathComponent().appending(path: "rebase-\(pr.number)", directoryHint: .isDirectory)
            guard AppPaths.isContained(scratch, in: paths.worktrees) else {
                throw GitFailure(message: "Refusing to check out into \(scratch.path): it isn't inside \(paths.worktrees.path).")
            }
            try await removeWorktree(at: scratch, mirror: mirror)
            try FileManager.default.createDirectory(at: scratch.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = try await git.run(["--git-dir", mirror.path, "worktree", "add", "--quiet", "--detach", scratch.path, fetched.headSha])
            let target = onto?.new ?? fetched.baseSha
            // Without the old head in its history the branch was already moved some other way, and git's own
            // skipping of commits already applied is the best guide.
            let upstream: [String]
            if let onto, await isAncestor(onto.old, of: fetched.headSha) {
                upstream = ["--onto", onto.new, onto.old]
            } else {
                upstream = [target]
            }
            let rebased: String
            do {
                _ = try await git.run([
                    "-c", "user.name=\(committer.name)", "-c", "user.email=\(committer.email)", "-c", "commit.gpgsign=false",
                    "rebase", "--quiet",
                ] + upstream, in: scratch)
                rebased = try await git.text(["rev-parse", "HEAD"], in: scratch)
            } catch {
                try? await removeWorktree(at: scratch, mirror: mirror)
                return .needsSession("the rebase stopped partway, most likely on a conflict")
            }
            try await removeWorktree(at: scratch, mirror: mirror)

            let count = try await git.text(["--git-dir", mirror.path, "rev-list", "--count", "\(target)..\(rebased)"])
            guard let commits = Int(count), commits > 0 else {
                return .needsSession("every commit of the pull request is already on \(baseRef), so a rebase would leave it empty")
            }
            try await mirrors.push([
                "--quiet", "--force-with-lease=refs/heads/\(branch):\(fetched.headSha)", "--", pushURL, "\(rebased):refs/heads/\(branch)",
            ], from: pr.repo, host: host)

            // Kept reachable until the next fetch finds it on GitHub.
            _ = try? await git.run(["--git-dir", mirror.path, "update-ref", "refs/prpatrol/pr/\(pr.number)", rebased])
            // It held nothing, and would now look as if it held the commits the rebase replaced.
            if isCheckedOut(fix) { try? await removeWorktree(at: fix, mirror: mirror) }
            return .pushed(from: fetched.headSha, to: rebased, commits: commits)
        }
    }
}
