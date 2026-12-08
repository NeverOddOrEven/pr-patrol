import Foundation

/// Where a fix session pushes: the pull request's own branch, in whichever repository holds it.
public struct PushTarget: Equatable, Sendable {
    public var url: String
    public var branch: String

    /// The command the agent is told to run. The branch and repository names come from the pull request, so they are
    /// checked by `make` before they can appear in anything the agent types into a shell.
    public var command: String { "git push '\(url)' 'HEAD:refs/heads/\(branch)'" }

    /// For history that was rewritten: replaces the branch only while it is still at `expected`. `git push --help` calls
    /// only this explicit form stable, and it needs no remote-tracking branch, which pushing to a URL doesn't have.
    public func forceCommand(expecting expected: String) -> String {
        "git push --force-with-lease='refs/heads/\(branch):\(expected)' '\(url)' 'HEAD:refs/heads/\(branch)'"
    }

    /// Pushes the local branch `branch` to the branch of that name in this repository, only while that is at
    /// `expected`, or with an empty `expected` only while it doesn't exist (`git push --help`).
    public func leaseCommand(for branch: String, expecting expected: String) -> String {
        "git push --force-with-lease='refs/heads/\(branch):\(expected)' '\(url)' 'refs/heads/\(branch):refs/heads/\(branch)'"
    }

    /// Nil, with the reason, when the agent mustn't be given a push command for this pull request.
    public static func make(for pr: PRRecord) -> (target: PushTarget?, problem: String?) {
        guard let repository = pr.headRepository else {
            return (nil, "The repository the pull request's branch came from no longer exists, so there is nowhere to push.")
        }
        guard isSafeRepository(repository) else {
            return (nil, "The name of the repository the branch is in, \(repository), has characters PR Patrol won't put in a command.")
        }
        guard isSafeBranch(pr.headRef) else {
            return (nil, "The branch name has characters PR Patrol won't put in a command.")
        }
        let parts = repository.split(separator: "/").map(String.init)
        let url = GitHubEndpoints(host: pr.host).cloneURL(for: RepoRef(host: pr.host, owner: parts[0], name: parts[1]))
        return (PushTarget(url: url, branch: pr.headRef), nil)
    }

    /// Stricter than git's own rules, so the name means the same thing inside single quotes as out.
    static func isSafeBranch(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._\/+=@,-]*/) != nil
            && !name.contains("..") && !name.contains("//") && !name.contains("@{")
            && !name.hasSuffix("/") && !name.hasSuffix(".") && !name.hasSuffix(".lock")
    }

    static func isSafeRepository(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*\/[A-Za-z0-9._-]+/) != nil && !name.contains("..")
    }
}
