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
            let parts = entry.split(separator: "\n", maxSplits: 1).map(String.init)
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
}

extension WorktreeManager {
    /// Rebases the pull request's branch onto its base branch as fetched now, and pushes the result with a lease on the
    /// head as fetched now. The rebase is git's own, run in a checkout made for it and removed after, with the user's
    /// name and email. Nothing is pushed unless the whole rebase went through.
    /// - Parameter identity: Where the user's name and email come from. Nil reads their global git configuration.
    public func rebaseAndPush(
        _ pr: PRRef, host: GitHubHost, baseRef: String, branch: String, pushURL: String,
        identity: (@Sendable () async -> GitIdentity)? = nil
    ) async throws -> DirectRebase {
        try await mirrors.exclusively(pr.repo) { [self] in
            let fetched = try await mirrors.fetch(pr, host: host, baseRef: baseRef)
            let mirror = paths.mirror(for: pr.repo)
            let status = try await BranchStatus.compute(git: git, mirror: mirror, base: fetched.baseSha, head: fetched.headSha)
            guard status.needsRebase else {
                throw GitFailure(message: "There's nothing to rebase: the branch already has everything on \(baseRef).")
            }
            // A rebased branch would leave that work on commits GitHub no longer has.
            let fix = paths.fixWorktree(for: pr)
            if isCheckedOut(fix), try await inspectFix(pr, headSha: fetched.headSha)?.isSettled != true {
                return .needsSession("its branch worktree holds changes or commits that aren't on GitHub")
            }
            if status.hasConflicts {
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
            let rebased: String
            do {
                _ = try await git.run([
                    "-c", "user.name=\(committer.name)", "-c", "user.email=\(committer.email)", "-c", "commit.gpgsign=false",
                    "rebase", "--quiet", fetched.baseSha,
                ], in: scratch)
                rebased = try await git.text(["rev-parse", "HEAD"], in: scratch)
            } catch {
                try? await removeWorktree(at: scratch, mirror: mirror)
                return .needsSession("the rebase stopped partway, most likely on a conflict")
            }
            try await removeWorktree(at: scratch, mirror: mirror)

            let count = try await git.text(["--git-dir", mirror.path, "rev-list", "--count", "\(fetched.baseSha)..\(rebased)"])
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
