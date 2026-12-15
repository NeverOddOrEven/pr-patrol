import Foundation

/// For a pull request stacked on one whose branch moved: that one's head now, and the head this one was built on.
public struct RebaseOnto: Equatable, Sendable {
    public var new: String
    public var old: String

    public init(new: String, old: String) {
        self.new = new
        self.old = old
    }
}

/// Where a pull request stands before GitHub is asked to rebase it.
public enum RebaseCheck: Equatable, Sendable {
    /// GitHub may be asked, about the pull request as just fetched.
    case ready(FetchedPR)
    /// Stacked on a pull request whose branch moved, it already builds on that one's new head.
    case upToDate
    /// It takes a session, and GitHub isn't asked. Why, as the end of a sentence.
    case needsSession(String)
}

/// How asking GitHub to rebase a pull request's branch came out.
public enum GitHubRebase: Equatable, Sendable {
    /// GitHub took the rebase. `to` is the new head, or nil when the branch hadn't moved by the time PR Patrol stopped
    /// looking. `changed` says how the pull request's change or commit count differs from before, when it does.
    case rebased(from: String, to: String?, changed: String?)
    /// Stacked on a pull request whose branch moved, it already builds on that one's new head.
    case upToDate
    /// Nothing was changed, and a session is the way to do it. Why, as the end of a sentence.
    case needsSession(String)

    /// Whether GitHub answered and refused the rebase itself, as it does when the rebase would conflict, rather than
    /// the request failing for want of access, a connection or rate-limit budget. Only a refusal is for a session.
    public static func isRefusal(_ error: any Error) -> Bool {
        switch error as? GitHubError {
        case .graphQL?, .validationFailed?: true
        default: false
        }
    }

    /// What GitHub said, as the end of a sentence.
    static func refusal(_ error: any Error) -> String {
        let said = (error as? GitHubError).flatMap { error -> String? in
            switch error {
            case .graphQL(let messages): messages.joined(separator: "; ")
            case .validationFailed(let message): message
            default: nil
            }
        } ?? error.localizedDescription
        var text = said.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        while text.hasSuffix(".") { text.removeLast() }
        return text.isEmpty ? "GitHub refused to rebase it" : "GitHub refused to rebase it (\(text))"
    }
}

extension WorktreeManager {
    /// Fetches the pull request and says whether GitHub can be asked to rebase it.
    /// - Parameters:
    ///   - onto: For a pull request stacked on one whose branch moved. Without it, a branch that already has
    ///     everything on its base is refused.
    ///   - head: The head GitHub reports for the branch. GitHub moves the pull request's own ref, which the fetch
    ///     reads, a moment after the branch, so a branch pushed just now is fetched again until the two agree.
    public func checkRebase(
        _ pr: PRRef, host: GitHubHost, baseRef: String, branch: String?, onto: RebaseOnto? = nil, head: String? = nil,
        patience: [Duration] = [.seconds(1), .seconds(2), .seconds(3)]
    ) async throws -> RebaseCheck {
        for sha in [onto?.new, onto?.old].compactMap({ $0 }) where sha.wholeMatch(of: /[0-9a-f]{40,64}/) == nil {
            throw GitFailure(message: "\(sha) isn't a commit id.")
        }
        for pause in [Duration.zero] + patience {
            if pause > .zero { try? await Task.sleep(for: pause) }
            if let check = try await checkFetchedRebase(pr, host: host, baseRef: baseRef, branch: branch, onto: onto, head: head) {
                return check
            }
        }
        throw GitFailure(message: "GitHub hasn't caught up with the branch's latest push yet. Try again in a moment.")
    }

    /// Nil when the fetched head isn't `head`.
    private func checkFetchedRebase(
        _ pr: PRRef, host: GitHubHost, baseRef: String, branch: String?, onto: RebaseOnto?, head: String?
    ) async throws -> RebaseCheck? {
        try await mirrors.exclusively(pr.repo) { [self] () async throws -> RebaseCheck? in
            let fetched = try await mirrors.fetch(pr, host: host, baseRef: baseRef)
            if let head, fetched.headSha != head { return nil }
            let mirror = paths.mirror(for: pr.repo)
            if let onto {
                if await isAncestor(onto.new, of: fetched.headSha, mirror: mirror) { return .upToDate }
            } else {
                let status = try await BranchStatus.compute(git: git, mirror: mirror, base: fetched.baseSha, head: fetched.headSha)
                guard status.needsRebase else {
                    throw GitFailure(message: "There's nothing to rebase: the branch already has everything on \(baseRef).")
                }
            }
            // The branch on GitHub would move out from under that work.
            if isCheckedOut(paths.fixWorktree(for: pr)), try await inspectFix(pr, headSha: fetched.headSha, branch: branch)?.isSettled != true {
                return .needsSession("its branch worktree holds changes or commits that aren't on GitHub")
            }
            return .ready(fetched)
        }
    }

    /// After GitHub rebased the branch: removes a branch worktree that holds nothing, which would otherwise seem to
    /// hold the commits the rebase replaced, and compares the pull request with how it was.
    /// - Returns: How its change or commit count differs from before, as the end of a sentence. Nil when neither
    ///   does, or they can't be compared.
    public func settleRebase(
        _ pr: PRRef, host: GitHubHost, baseRef: String, branch: String?, before: FetchedPR, head: String?, onto: RebaseOnto? = nil
    ) async -> String? {
        _ = try? await removeFix(pr, headSha: before.headSha, branch: branch, onlyIfSettled: true)
        guard let head else { return nil }
        // GitHub moves the pull request's own ref a moment after the branch.
        for attempt in 0..<3 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(2)) }
            let compared = try? await mirrors.exclusively(pr.repo) { [self] () async throws -> (caughtUp: Bool, difference: String?) in
                let fetched = try await mirrors.fetch(pr, host: host, baseRef: baseRef)
                guard fetched.headSha == head else { return (false, nil) }
                return (true, try await compareRebase(before: before, after: fetched, onto: onto, mirror: paths.mirror(for: pr.repo)))
            }
            if let compared, compared.caughtUp { return compared.difference }
        }
        return nil
    }

    /// The caller holds the repository's lock.
    private func compareRebase(before: FetchedPR, after: FetchedPR, onto: RebaseOnto?, mirror: URL) async throws -> String? {
        // A stacked pull request's own part starts at the head below it; GitHub's rebase may have carried along the
        // commits that one's rebase replaced, which this shows.
        var (oldBase, newBase) = (before.mergeBase, after.mergeBase)
        if let onto {
            if await isAncestor(onto.old, of: before.headSha, mirror: mirror) { oldBase = onto.old }
            if await isAncestor(onto.new, of: after.headSha, mirror: mirror) { newBase = onto.new }
        }
        func commits(_ base: String, _ head: String) async throws -> Int {
            Int(try await git.text(["--git-dir", mirror.path, "rev-list", "--count", "\(base)..\(head)", "--"])) ?? 0
        }
        let (was, now) = (try await commits(oldBase, before.headSha), try await commits(newBase, after.headSha))
        let sameChange = try await DiffFingerprint.compute(git: git, gitDirectory: mirror, from: oldBase, to: before.headSha)
            == DiffFingerprint.compute(git: git, gitDirectory: mirror, from: newBase, to: after.headSha)
        func count(_ n: Int) -> String { n == 1 ? "1 commit" : "\(n) commits" }
        var differences: [String] = []
        if !sameChange { differences.append("its change differs from before") }
        if was != now { differences.append("it has \(count(now)) of its own where it had \(count(was))") }
        return differences.isEmpty ? nil : differences.joined(separator: ", and ")
    }
}
