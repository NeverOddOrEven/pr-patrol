import Foundation

/// Removes worktrees and refs for PRs that are gone (SPEC §6).
public struct Janitor: Sendable {
    private let store: StateStore
    private let worktrees: WorktreeManager
    /// PRs whose worktree is in use, which are left alone.
    private let inUse: @Sendable () async -> Set<String>
    private let report: @Sendable (String) async -> Void

    public struct Report: Equatable, Sendable {
        public var removed: [PRRef] = []
        public var errors: [String] = []
    }

    public init(
        store: StateStore, worktrees: WorktreeManager,
        inUse: @escaping @Sendable () async -> Set<String> = { [] },
        report: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        self.store = store
        self.worktrees = worktrees
        self.inUse = inUse
        self.report = report
    }

    /// Only repositories that have synced are swept: until then there's no knowing what is orphaned.
    public func sweep(config: Config) async -> Report {
        var result = Report()
        for repository in config.repositories {
            let repo = RepoRef(repository)
            do {
                guard try await store.repo(repo.key)?.lastPollAt != nil else { continue }
                let keep = Set(try await store.prs(inRepo: repo.key).filter { $0.state == .open }.map(\.number))
                result.removed += try await sweep(repo, keeping: keep)
                result.removed += await sweepFixes(repo, keeping: keep)
            } catch {
                result.errors.append("\(repo.fullName): \(error.localizedDescription)")
            }
        }
        return result
    }

    /// Removes every worktree that no session is using, open PRs' included: a review makes its own afresh.
    public func removeIdleWorktrees(config: Config) async -> Report {
        var result = Report()
        var repos = config.repositories.map { RepoRef($0) }
        // Repositories since removed from the config may have left theirs behind.
        for record in (try? await store.repos()) ?? [] where !repos.contains(where: { $0.key == record.key }) {
            let name = record.name.split(separator: "/", maxSplits: 1).map(String.init)
            if name.count == 2 { repos.append(RepoRef(host: record.host, owner: name[0], name: name[1])) }
        }
        for repo in repos {
            do {
                // An open PR keeps its refs: they hold the commit last reviewed, which a force-push would otherwise lose.
                let open = Set(try await store.prs(inRepo: repo.key).filter { $0.state == .open }.map(\.number))
                let checkedOut = try await worktrees.numbers(in: repo)
                    .filter { worktrees.hasWorktree(PRRef(repo: repo, number: $0)) }
                // Only worktrees are reported: a PR with nothing but refs had none to remove.
                result.removed += try await sweep(repo, keeping: [], keepingRefsOf: open)
                    .filter { checkedOut.contains($0.number) }
                result.removed += await sweepFixes(repo, keeping: [])
            } catch {
                result.errors.append("\(repo.fullName): \(error.localizedDescription)")
            }
        }
        return result
    }

    private func sweep(_ repo: RepoRef, keeping keep: Set<Int>, keepingRefsOf refsKept: Set<Int> = []) async throws -> [PRRef] {
        let inUse = inUse
        return try await worktrees.sweep(
            repo: repo, keeping: keep, keepingRefsOf: refsKept, unless: { await inUse().contains($0.key) }
        )
        .map { PRRef(repo: repo, number: $0) }
    }

    /// Fix worktrees hold the user's own work, so one goes only once nothing in it would be lost.
    private func sweepFixes(_ repo: RepoRef, keeping keep: Set<Int>) async -> [PRRef] {
        let inUse = inUse
        var removed: [PRRef] = []
        for number in worktrees.fixNumbers(in: repo).subtracting(keep).sorted() {
            let pr = PRRef(repo: repo, number: number)
            let record = (try? await store.pr(pr.key)) ?? nil
            let gone = try? await worktrees.removeFix(
                pr, headSha: record?.headSha, branch: record?.headRef, onlyIfSettled: true, unless: { await inUse().contains(pr.key) }
            )
            if gone == true { removed.append(pr) }
        }
        return removed
    }

    /// Deletes the history of runs on PRs closed longer ago than `storage.runRetentionDays`.
    /// - Returns: The runs deleted.
    @discardableResult
    public func expireRuns(config: Config, paths: AppPaths, now: Date = Date()) async -> [String] {
        let cutoff = now.addingTimeInterval(-Double(config.storage.runRetentionDays) * 86_400)
        var expired: [String] = []
        do {
            let busy = await inUse()
            for run in try await store.allRuns() {
                guard !busy.contains(run.prKey), let pr = try await store.pr(run.prKey), pr.state != .open,
                      (pr.closedAt ?? pr.updatedAt) <= cutoff
                else { continue }
                do {
                    try paths.removeRunDirectory(for: pr.ref, runID: run.id)
                    try await store.deleteRun(run.id)
                    expired.append(run.id)
                } catch {
                    await report("Couldn't expire run \(run.id): \(error.localizedDescription)")
                }
            }
        } catch {
            await report("Couldn't expire run history: \(error.localizedDescription)")
        }
        return expired
    }
}

extension Janitor: ClosedPRHandling {
    public func pullRequestClosed(_ pr: PRRef) async {
        // One still in use is swept once its session ends.
        let inUse = inUse
        do {
            try await worktrees.remove(pr, unless: { await inUse().contains(pr.key) })
            let record = try await store.pr(pr.key)
            try await worktrees.removeFix(
                pr, headSha: record?.headSha, branch: record?.headRef, onlyIfSettled: true, unless: { await inUse().contains(pr.key) }
            )
        } catch {
            await report("Couldn't clean up \(pr.label): \(error.localizedDescription)")
        }
    }
}
