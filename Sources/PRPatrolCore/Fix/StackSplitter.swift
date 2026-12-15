import Foundation

/// Split into Stack around its session (SPEC §7.4): whether it can start, and what the session left.
public actor StackSplitter {
    private let paths: AppPaths
    private let state: StateStore
    private let config: ConfigStore
    private let clients: any GitHubClientProviding
    private let mirrors: MirrorManager
    /// Pull requests whose stack is being created. A second Create meanwhile would open the same parts twice.
    private var creating: Set<String> = []

    public init(paths: AppPaths, state: StateStore, config: ConfigStore, clients: any GitHubClientProviding, mirrors: MirrorManager) {
        self.paths = paths
        self.state = state
        self.config = config
        self.clients = clients
        self.mirrors = mirrors
    }

    private func target(_ prKey: String) async throws -> (pr: PRRecord, host: GitHubHost) {
        guard let pr = try await state.pr(prKey) else { throw RunError("That pull request is no longer known.") }
        let hosts = await config.current.config.github.hosts
        guard let host = hosts.first(where: { $0.host.caseInsensitiveCompare(pr.host) == .orderedSame }) else {
            throw RunError("\(pr.repo) is no longer configured.")
        }
        return (pr, host)
    }

    /// Why Split into Stack can't start on the pull request, or nil. Asks GitHub whether the names of the branches the
    /// split would make are free; if GitHub can't be asked, the start asks again.
    public func unavailable(prKey: String, hasSession: Bool) async -> String? {
        guard let (pr, host) = try? await target(prKey) else { return "That pull request is no longer known or configured." }
        let proposal = (try? await SplitSession.currentBrief(pr, state: state, paths: paths))?.split
        let prs = (try? await state.prs(inRepo: pr.repoKey)) ?? []
        if let reason = SplitSession.unavailable(pr: pr, proposal: proposal, prs: prs, hasSession: hasSession) { return reason }
        guard let existing = try? await mirrors.splitBranches(pr.ref, host: host, original: pr.headRef) else { return nil }
        return SplitSession.unavailable(pr: pr, proposal: proposal, prs: prs, hasSession: hasSession, existing: Array(existing.keys))
    }

    /// What a Split into Stack session left, checked against GitHub.
    /// - Parameter startHead: Where the session started, if known. Otherwise where PR Patrol noted it then.
    public func ended(prKey: String, startHead: String? = nil) async throws -> SplitEnding {
        let (pr, host) = try await target(prKey)
        let data: Data?
        do {
            data = try SafeDirectory(paths.fixWorktree(for: pr.ref)).read(SplitSession.resultPath, limit: SplitFile.sizeLimit)
        } catch {
            return .invalid(error.localizedDescription)
        }
        guard let data else { return .nothing(pushed: try await mirrors.splitBranches(pr.ref, host: host, original: pr.headRef)) }
        let file: SplitFile
        do {
            file = try SplitFile.parse(data, original: pr.headRef)
        } catch {
            return .invalid(error.localizedDescription)
        }
        let start: String
        if let startHead { start = startHead } else { start = try await mirrors.splitStart(pr.ref) }
        let check = try await mirrors.checkSplit(pr.ref, host: host, branches: file.parts.map(\.branch), start: start)
        let policy = await config.current.config.review.safeguards
        var result = SplitResult.make(file: file, check: check, pr: pr, startHead: start, policy: policy)
        let progress = self.progress(pr)
        result.created = progress.created.filter { created in result.parts.contains { $0.branch == created.key } }
        result.originalUpdated = progress.originalUpdated
        return .ready(result)
    }

    private func progress(_ pr: PRRecord) -> SplitProgress {
        let data = (try? SafeDirectory(paths.fixWorktree(for: pr.ref)).read(SplitSession.createdPath, limit: 100_000)) ?? nil
        return data.flatMap { try? JSONDecoder().decode(SplitProgress.self, from: $0) } ?? SplitProgress()
    }

    /// Whether a split's session left pull requests still to create, so the sheet can be opened again.
    public func pending(prKey: String) async -> Bool {
        guard let pr = try? await state.pr(prKey), pr.isMine, pr.state == .open,
              let data = (try? SafeDirectory(paths.fixWorktree(for: pr.ref)).read(SplitSession.resultPath, limit: SplitFile.sizeLimit)) ?? nil,
              let file = try? SplitFile.parse(data, original: pr.headRef)
        else { return false }
        let progress = progress(pr)
        return !(progress.originalUpdated && file.parts.dropFirst().allSatisfy { progress.created[$0.branch] != nil })
    }

    /// Creates the stack from the bottom up: each new pull request on the one below, then the original's new title and
    /// description. Stops at the first failure, with GitHub's words; what was created stays, and a later call with the
    /// returned result carries on. Nothing is closed or deleted.
    public func create(_ split: SplitResult) async -> (result: SplitResult, failure: String?) {
        var split = split
        guard creating.insert(split.prKey).inserted else { return (split, "The stack is already being created.") }
        defer { creating.remove(split.prKey) }
        do {
            if let blocked = split.blocked { throw RunError(blocked) }
            if split.parts.first?.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                throw RunError("#\(split.number) needs a title.")
            }
            let (pr, host) = try await target(split.prKey)
            guard pr.isMine, pr.state == .open else { throw RunError("#\(pr.number) is no longer your open pull request.") }
            let client = await clients.client(for: host)
            let worktree = SafeDirectory(paths.fixWorktree(for: pr.ref))
            func save() {
                let progress = SplitProgress(created: split.created, originalUpdated: split.originalUpdated)
                if let data = try? JSONEncoder().encode(progress) { try? worktree.write(data, to: SplitSession.createdPath) }
            }
            let count = split.parts.count
            for part in split.parts.dropFirst() where split.created[part.branch] == nil {
                let body = try SplitResult.body(part.description, trailer: "Part \(part.index) of \(count), split from #\(split.number).", part: part.index)
                let created = try await client.createPullRequest(
                    head: part.branch, base: split.parts[part.index - 2].branch, title: part.title, body: body, draft: pr.isDraft,
                    in: pr.ref.repo
                )
                split.created[part.branch] = created.number
                save()
            }
            if !split.originalUpdated {
                let original = split.parts[0]
                let body = try SplitResult.body(original.description, trailer: "Part 1 of \(count).\(split.restOfStack)", part: 1)
                try await client.updatePullRequest(pr.ref, title: original.title, body: body)
                split.originalUpdated = true
                save()
            }
            return (split, nil)
        } catch {
            return (split, error.localizedDescription)
        }
    }
}
