import Foundation

/// Split into Stack around its session (SPEC §7.5): whether it can start, and what the session left.
public actor StackSplitter {
    private let paths: AppPaths
    private let state: StateStore
    private let config: ConfigStore
    private let clients: any GitHubClientProviding
    private let mirrors: MirrorManager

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
        return .ready(SplitResult.make(file: file, check: check, pr: pr, startHead: start))
    }
}
