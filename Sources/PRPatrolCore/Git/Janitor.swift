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
                var keep = Set(try await store.prs(inRepo: repo.key).filter { $0.state == .open }.map(\.number))
                let busy = await inUse()
                keep.formUnion(try await worktrees.numbers(in: repo).filter { busy.contains(PRRef(repo: repo, number: $0).key) })
                result.removed += try await worktrees.sweep(repo: repo, keeping: keep).map { PRRef(repo: repo, number: $0) }
            } catch {
                result.errors.append("\(repo.fullName): \(error.localizedDescription)")
            }
        }
        return result
    }
}

extension Janitor: ClosedPRHandling {
    public func pullRequestClosed(_ pr: PRRef) async {
        // One still in use is swept once its session ends.
        guard !(await inUse()).contains(pr.key) else { return }
        do {
            try await worktrees.remove(pr)
        } catch {
            await report("Couldn't clean up \(pr.label): \(error.localizedDescription)")
        }
    }
}
