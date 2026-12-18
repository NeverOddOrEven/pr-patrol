import CryptoKit
import Foundation

/// Prepares review runs, runs the headless ones, follows their findings, and keeps their records.
public actor RunCoordinator {
    public struct Dependencies: Sendable {
        public var paths: AppPaths
        public var state: StateStore
        public var config: ConfigStore
        public var clients: any GitHubClientProviding
        public var tokens: any TokenProviding
        public var shell: LoginShell
        public var mirrors: MirrorManager
        public var worktrees: WorktreeManager
        public var discovery: AgentDiscovery
        public var now: @Sendable () -> Date

        public init(
            paths: AppPaths, state: StateStore, config: ConfigStore, clients: any GitHubClientProviding,
            tokens: any TokenProviding, shell: LoginShell, mirrors: MirrorManager, worktrees: WorktreeManager,
            discovery: AgentDiscovery, now: @escaping @Sendable () -> Date = { Date() }
        ) {
            self.paths = paths
            self.state = state
            self.config = config
            self.clients = clients
            self.tokens = tokens
            self.shell = shell
            self.mirrors = mirrors
            self.worktrees = worktrees
            self.discovery = discovery
            self.now = now
        }
    }

    private struct Session {
        var runID: String
        var prKey: String
        var mode: SessionMode
        var kind: SessionKind = .review
        /// Who started it, which sets its place when it waits for a free place.
        var trigger = RunTrigger.manual
        var cancelled = false
        var timedOut = false
        var started = false
        var process: SpawnedProcess?
        var monitor: FindingsMonitor?
        /// Watches `brief.json`, for a review that writes one.
        var briefMonitor: FindingsMonitor?
        var worktree: URL?
        var fingerprint: String?
        var redactor = Redactor()
        var findings: FindingsSnapshot?
        var brief: BriefSnapshot?
        /// How a resumed run stood, which it returns to if nothing new comes of it.
        var restoredStatus: RunStatus?
        /// For a session on the branch: the head of each pull request it may push to, on GitHub, when it started.
        var startHeads: [String: String] = [:]
        /// For a pull request held by a Fix Stack session started on another: that one's key.
        var heldBy: String?
        /// For a review: nil until its harness is chosen.
        var harnessID: String?
        /// For a member of a Review Stack session: the run id of the member whose worktree the agent runs in, that
        /// member's own included.
        var group: String?
    }

    /// Everything a headless run needs once it has a slot.
    private struct Launch: Sendable {
        var spec: ProcessSpec
        var adapter: any AgentAdapter
        var timeout: Duration
        var artifacts: RunArtifacts
        var sessionID: String?
    }

    private let dependencies: Dependencies
    /// Keyed by PR: there is one active session per PR (SPEC §7.4).
    private var sessions: [String: Session] = [:]
    private var slotsInUse = 0
    private var slotLimit = 1
    /// Next first: the user's runs, then a sweep's, then autopilot's, each in the order they arrived.
    private var waiting: [(runID: String, priority: Int, resume: CheckedContinuation<Bool, Never>)] = []
    private var subscribers: [UUID: AsyncStream<RunUpdate>.Continuation] = [:]
    private var findingsHandler: (@Sendable (FindingsSnapshot) async -> Void)?

    public init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    private var state: StateStore { dependencies.state }

    public func updates() -> AsyncStream<RunUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: RunUpdate.self)
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        return stream
    }

    private func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
    }

    private func emit(_ update: RunUpdate) {
        for continuation in subscribers.values { continuation.yield(update) }
    }

    /// Called with each valid set of findings that is due for posting.
    public func onFindings(_ handler: @escaping @Sendable (FindingsSnapshot) async -> Void) {
        findingsHandler = handler
    }

    public func openSessions() -> [SessionInfo] {
        sessions.values.map {
            SessionInfo(runID: $0.runID, prKey: $0.prKey, mode: $0.mode, kind: $0.kind, startHeads: $0.startHeads, heldBy: $0.heldBy)
        }
            .sorted { $0.runID < $1.runID }
    }

    /// How many places the headless runs hold now, of whoever's: the user's own take one as an automatic review does.
    public func placesInUse() -> Int { slotsInUse }

    /// The headless runs waiting for a place, next first.
    public func queue() -> [QueuedRun] {
        waiting.enumerated().compactMap { index, waiter in
            sessions.values.first { $0.runID == waiter.runID }
                .map { QueuedRun(runID: waiter.runID, prKey: $0.prKey, position: index + 1, trigger: $0.trigger) }
        }
    }

    public func busyPRs() -> Set<String> {
        Set(sessions.keys)
    }

    /// Whether a review that is preparing, queued or running may use the harness. Such a run saves its whole record
    /// again later, so renaming the harness under it would bring back the old id.
    public func harnessInUse(_ id: String) -> Bool {
        sessions.values.contains { $0.kind == .review && ($0.harnessID == nil || $0.harnessID == id) }
    }

    /// The findings of a run, live or from its saved copy.
    public func findings(runID: String) async -> FindingsSnapshot? {
        if let live = sessions.values.first(where: { $0.runID == runID })?.findings { return live }
        guard let run = try? await state.run(runID), let ref = try? await state.pr(run.prKey)?.ref,
              let data = RunArtifacts(dependencies.paths.runDirectory(for: ref, runID: runID)).findingsData
        else { return nil }
        return Self.snapshot(.success(data), runID: runID, prKey: run.prKey)
    }

    /// The Change Brief of a run, live or from its saved copy. Nil when none has arrived.
    public func brief(runID: String) async -> BriefSnapshot? {
        if let live = sessions.values.first(where: { $0.runID == runID })?.brief { return live }
        guard let run = try? await state.run(runID), let ref = try? await state.pr(run.prKey)?.ref,
              let data = RunArtifacts(dependencies.paths.runDirectory(for: ref, runID: runID)).briefData
        else { return nil }
        return BriefSnapshot.read(.success(data), runID: runID, prKey: run.prKey)
    }

    private static func snapshot(_ result: Result<Data, any Error>, runID: String, prKey: String) -> FindingsSnapshot {
        do {
            return FindingsSnapshot(runID: runID, prKey: prKey, document: try FindingsParser.parse(try result.get()))
        } catch {
            return FindingsSnapshot(runID: runID, prKey: prKey, problem: error.localizedDescription)
        }
    }

    // MARK: Starting

    private static func makeID(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(formatter.string(from: date))-\(UUID().uuidString.prefix(6).lowercased())"
    }

    /// With Sandbox commands on for a tool whose sandbox takes `TMPDIR` from PR Patrol, the run's folder for temporary
    /// files and the variable that points commands at it. Nothing otherwise.
    private func sandboxTemp(_ permissions: LaunchPermissions, agent: AgentKind, artifacts: RunArtifacts) -> [String: String] {
        let effective = AgentPermissionSupport.resolve(agent, mode: permissions.mode, sandbox: permissions.sandbox)
        guard effective.sandbox, effective.ownTemp, let path = try? artifacts.makeSandboxTemp() else { return [:] }
        return ["TMPDIR": path]
    }

    private func reserve(_ prKey: String, runID: String, mode: SessionMode) throws {
        if let existing = sessions[prKey] {
            throw RunError("This pull request already has a session.", activeRunID: existing.runID)
        }
        sessions[prKey] = Session(runID: runID, prKey: prKey, mode: mode)
    }

    private func checkNotCancelled(_ prKey: String) throws {
        if sessions[prKey]?.cancelled == true { throw CancellationError() }
    }

    private struct Target {
        var config: Config
        var pr: PRRecord
        var repository: RepositoryConfig
        var host: GitHubHost
    }

    private func target(_ prKey: String) async throws -> Target {
        let config = await dependencies.config.current.config
        guard let pr = try await state.pr(prKey) else { throw RunError("That pull request is no longer known.") }
        guard pr.state == .open else { throw RunError("That pull request is no longer open.") }
        guard let repository = config.repositories.first(where: { RepoRef($0).key == pr.repoKey }) else {
            throw RunError("\(pr.repo) is no longer configured.")
        }
        guard let host = config.github.hosts.first(where: { $0.host.caseInsensitiveCompare(pr.host) == .orderedSame }) else {
            throw RunError("\(pr.host) isn't in github.hosts.")
        }
        return Target(config: config, pr: pr, repository: repository, host: host)
    }

    private func secrets(_ config: Config) async -> Set<String> {
        await dependencies.tokens.available(for: config.github.hosts)
    }

    public func start(_ request: RunRequest) async throws -> RunStart {
        let runID = Self.makeID(dependencies.now())
        // Reserved before the first suspension, so two starts can't both get through.
        try reserve(request.prKey, runID: runID, mode: .interactive)
        sessions[request.prKey]?.trigger = request.trigger
        var record: RunRecord?
        do {
            return try await prepare(request, runID: runID, record: &record)
        } catch {
            await sessions[request.prKey]?.monitor?.stop()
            await sessions[request.prKey]?.briefMonitor?.stop()
            sessions[request.prKey] = nil
            if var failed = record {
                failed.status = error is CancellationError ? .cancelled : .failed
                failed.error = error is CancellationError ? nil : error.localizedDescription
                failed.endedAt = dependencies.now()
                try? await state.save(failed)
            }
            emit(.changed)
            throw error
        }
    }

    /// A review prepared up to its launch: its record saved, its worktree ready with the prompt and the agent's files, and
    /// what it was given kept.
    private struct StagedReview {
        var target: Target
        var run: RunRecord
        var settings: ResolvedSettings
        var agentConfig: AgentConfig
        var location: AgentLocation
        var adapter: any AgentAdapter
        var model: String?
        var prepared: PreparedWorktree
        var artifacts: RunArtifacts
        var redactor: Redactor
        var secrets: Set<String>
        var permissions: PermissionsConfig
    }

    private func prepare(_ request: RunRequest, runID: String, record: inout RunRecord?) async throws -> RunStart {
        var staged = try await stage(request, runID: runID, record: &record)
        let mode = staged.run.mode
        let sessionID = staged.adapter.preassignsSessionID ? UUID().uuidString.lowercased() : nil
        let permissions = LaunchPermissions(staged.permissions)
        let temp = sandboxTemp(permissions, agent: staged.run.agent, artifacts: staged.artifacts)
        let launch = LaunchRequest(
            mode: mode, worktree: staged.prepared.url.path, model: staged.model, effort: staged.run.effort,
            context: staged.run.context, deniedCommands: staged.permissions.deniedCommands,
            permissions: permissions, extraArgs: staged.agentConfig.extraArgs, sessionID: sessionID,
            grok: staged.target.repository.grok
        )
        let arguments = try staged.adapter.arguments(launch)
        let environment = AgentEnvironment.make(
            base: await dependencies.shell.environment(), secrets: staged.secrets, terminal: mode == .interactive
        ).merging(temp) { _, new in new }
        try await commit(&staged, arguments: arguments, sessionID: sessionID, group: nil, record: &record)
        let pr = staged.target.pr

        if mode == .interactive {
            return .terminal(TerminalLaunch(
                runID: runID, prKey: pr.key, executable: staged.location.path, arguments: arguments,
                environment: environment, directory: staged.prepared.url, transcript: staged.artifacts.transcript,
                redactor: staged.redactor
            ))
        }
        slotLimit = staged.target.config.review.maxConcurrent
        // A raised limit has room for runs that queued under the old one.
        admitWaiting()
        let headless = Launch(
            spec: ProcessSpec(
                executable: staged.location.path, arguments: arguments, environment: environment, currentDirectory: staged.prepared.url
            ),
            adapter: staged.adapter, timeout: .seconds(staged.agentConfig.timeoutMinutes * 60), artifacts: staged.artifacts,
            sessionID: sessionID
        )
        Task { await self.runHeadless(headless, prKey: pr.key, runID: runID) }
        return .background(runID: runID)
    }

    /// Everything a review needs before its agent can be started: the record, the worktree with its context, prompt and
    /// agent files, and the copy of what it was given.
    private func stage(_ request: RunRequest, runID: String, record: inout RunRecord?) async throws -> StagedReview {
        let target = try await target(request.prKey)
        let (config, pr, repository) = (target.config, target.pr, target.repository)
        let harnesses = HarnessStore(paths: dependencies.paths)
        let harnessID = request.harnessID ?? config.defaultHarness(for: repository)
        sessions[pr.key]?.harnessID = harnessID
        guard repository.harnesses.isEmpty || repository.harnesses.contains(harnessID) else {
            if request.harnessID == nil, repository.defaultHarness == nil {
                throw RunError(
                    "The default harness, \(harnessID), isn't one \(repository.name) allows. "
                        + "Choose one with Run Options, or give the repository a default harness of its own."
                )
            }
            throw RunError("The harness \(harnessID) isn't allowed for \(repository.name).")
        }
        let harness = try harnesses.load(harnessID)
        let harnessSha = try harnesses.sha256(of: harnessID)
        let settings = SettingsResolver.resolve(
            config: config, harness: harness.defaults.override,
            repository: repository.agentOverrides, run: request.overrides
        )
        // Overrides chosen for one run don't pass through the config validator.
        let chosen = [settings.model.value, settings.effort.value, settings.context.value]
        if let flag = chosen.compactMap({ $0 }).first(where: { $0.hasPrefix("-") }) {
            throw RunError("\(flag) can't be a model, effort, or context: it would be read as an option.")
        }
        let kind = settings.agent.value
        let agentConfig = config.agents[kind]
        let mode = request.attended ? SessionMode.interactive : settings.mode.value
        sessions[pr.key]?.mode = mode

        var run = RunRecord(
            id: runID, prKey: pr.key, harnessId: harnessID, harnessSha: harnessSha, agent: kind, mode: mode,
            effort: settings.effort.value, context: settings.context.value, postMode: settings.postMode.value,
            startedAt: dependencies.now(), headSha: pr.headSha
        )
        run.overrides = request.overrides
        run.trigger = request.trigger
        run.excludedInstructions = request.excludedInstructions.isEmpty ? nil : request.excludedInstructions.sorted()
        run.stackAware = request.stackAware ?? repository.stackAware
        run.brief = harness.writesBrief(chosen: request.brief)
        if run.brief == true { run.briefState = BriefState.none }
        record = run
        try await state.save(run)
        emit(.changed)

        let location = try await dependencies.discovery.preflight(kind, config: agentConfig)
        let adapter = AgentAdapters.adapter(for: kind)
        let requestedModel = settings.model.value
        let available = requestedModel == nil || !adapter.requiresListedModel
            ? [] : await dependencies.discovery.models(kind, location: location)
        let model = try adapter.composeModel(
            requestedModel, effort: run.effort, context: run.context, config: agentConfig, available: available
        )
        try checkNotCancelled(pr.key)

        let client = await dependencies.clients.client(for: target.host)
        let viewer = try await client.viewerLogin()
        let detail = try await client.pullRequestDetails([pr.number], in: pr.ref.repo).first
        // Only on someone else's pull request are replies answered, and only those no run was asked about before.
        let answering = pr.isMine ? nil : ThreadContext.Answering(
            answeredUpTo: ThreadRounds.answeredUpTo(runs: try await state.runs(prKey: pr.key), threads: detail?.threads ?? []),
            limit: config.talkToAuthorAfter(for: repository)
        )
        let threads = ThreadContext.list(detail: detail, tracked: try await state.threads(prKey: pr.key), viewer: viewer, answering: answering)
        let waiting = threads.filter(\.awaitingAnswer)
        if !waiting.isEmpty {
            // Kept before the agent reads them, so that a crash after this still counts as having asked.
            run.repliesAsked = Dictionary(waiting.compactMap { thread in thread.replyCommentId.map { (thread.threadId, $0) } }, uniquingKeysWith: { first, _ in first })
            try await state.save(run)
            record = run
        }
        let context = PRContext(
            repository: pr.repo, number: pr.number, title: pr.title, author: pr.author, url: pr.url,
            isDraft: pr.isDraft, labels: pr.labels, description: detail?.body ?? "", baseRef: pr.baseRef,
            baseSha: pr.baseSha, mergeBase: "", headSha: pr.headSha
        )
        try checkNotCancelled(pr.key)
        let dismissed = try await state.activeDismissals(prKey: pr.key).map(DismissedContext.init)
        let stack = run.stackAware == true ? StackRequest.make(for: pr, among: try await state.prs(inRepo: pr.repoKey)) : nil
        let prepared = try await dependencies.worktrees.prepare(
            pr.ref, host: target.host, context: context, threads: threads, dismissed: dismissed,
            excluding: .init(paths: Set(request.excludedInstructions), globs: repository.instructionExcludes), stack: stack,
            reviewed: pr.lastReviewedSha
        )
        try checkNotCancelled(pr.key)

        let worktree = SafeDirectory(prepared.url)
        let resolved = config.permissions(for: repository, trigger: request.trigger)
        let applied = AgentPermissionSupport.resolve(kind, mode: resolved.mode, sandbox: resolved.sandbox)
        let prompt = PromptRenderer.render(harness, .init(
            repository: pr.repo, number: pr.number, worktree: prepared.url.path,
            baseSha: prepared.fetched.baseSha, mergeBase: prepared.fetched.mergeBase,
            headSha: prepared.fetched.headSha, mode: mode, stack: prepared.stack, brief: run.brief == true,
            refusals: applied.mode == .auto,
            sandbox: applied.sandbox ? .init(networkBlocked: applied.networkBlocked, ownTemp: applied.ownTemp) : nil,
            sinceReview: prepared.sinceReview?.patch == true, answers: !waiting.isEmpty
        ))
        try worktree.write(Data(prompt.utf8), to: RunArtifacts.promptPath)
        for (path, data) in try adapter.worktreeFiles(deniedCommands: resolved.deniedCommands, permissions: LaunchPermissions(resolved)) {
            try worktree.write(data, to: path)
        }

        let artifacts = RunArtifacts(dependencies.paths.runDirectory(for: pr.ref, runID: runID))
        try FileManager.default.createDirectory(
            at: artifacts.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let secrets = await secrets(config)
        var redactor = Redactor()
        secrets.forEach { redactor.register(secret: $0) }
        try artifacts.capture(worktree: prepared.url, redactor: redactor, beforeLaunch: true)
        return StagedReview(
            target: target, run: run, settings: settings, agentConfig: agentConfig, location: location, adapter: adapter,
            model: model, prepared: prepared, artifacts: artifacts, redactor: redactor, secrets: secrets, permissions: resolved
        )
    }

    /// Keeps how the agent starts with the run, marks the run started and begins watching its findings.
    /// - Parameter group: For a member of a Review Stack session, the run id of the one whose worktree the agent runs in.
    private func commit(
        _ staged: inout StagedReview, arguments: [String], sessionID: String?, group: String?, record: inout RunRecord?
    ) async throws {
        let (pr, runID, prepared, artifacts, redactor) = (staged.target.pr, staged.run.id, staged.prepared, staged.artifacts, staged.redactor)
        // What the agent was given and how it starts, kept before it can change anything.
        var launchRecord = BriefingBuilder.launchRecord(
            adapter: staged.adapter, settings: staged.settings, config: staged.target.config, worktree: prepared.url,
            sessionID: sessionID, executable: staged.location.path, composedModel: staged.model, repository: staged.target.repository
        )
        launchRecord.arguments = arguments
        try artifacts.write(launchRecord, to: "launch.json", redactor: redactor)
        try artifacts.write(InstructionsRecord(
            analysis: prepared.analysis,
            expected: ExpectedInstructionFiles.scan(
                agent: staged.adapter.kind, worktree: prepared.url, home: FileManager.default.homeDirectoryForCurrentUser
            )
        ), to: "instructions.json", redactor: redactor)

        var run = staged.run
        run.headSha = prepared.fetched.headSha
        run.modelRequested = staged.model
        run.sessionId = sessionID
        run.sessionGroup = group
        run.status = run.mode == .interactive ? .running : .queued
        record = run
        staged.run = run
        try await state.save(run)
        try artifacts.write(RunMeta(
            runId: runID, repository: pr.repo, number: pr.number, agent: run.agent, binaryPath: staged.location.path,
            binaryVersion: staged.location.version, mode: run.mode, modelRequested: staged.model, modelReported: nil,
            effort: run.effort, context: run.context, postMode: run.postMode, harnessId: run.harnessId,
            harnessSha256: run.harnessSha, contractVersion: PromptRenderer.contractVersion,
            headSha: run.headSha, baseSha: prepared.fetched.baseSha, mergeBase: prepared.fetched.mergeBase,
            sessionId: sessionID, startedAt: run.startedAt, endedAt: nil, exitCode: nil
        ), to: "meta.json")

        let fingerprint = try? await dependencies.mirrors.fingerprint(
            of: pr.ref.repo, from: prepared.fetched.mergeBase, to: prepared.fetched.headSha
        )
        try checkNotCancelled(pr.key)
        sessions[pr.key]?.worktree = prepared.url
        sessions[pr.key]?.fingerprint = fingerprint
        if let fingerprint { _ = try? await state.modifyRun(runID) { $0.fingerprint = fingerprint } }
        sessions[pr.key]?.redactor = redactor
        sessions[pr.key]?.started = true
        await watch(prKey: pr.key, runID: runID, worktree: prepared.url, brief: run.brief == true)
        emit(.changed)
    }

    /// Takes over a running headless review: stops the agent and continues the same conversation in a terminal, the way
    /// Continue in Terminal does for a finished one. The run counts as attended from then on, so what it finds posts as
    /// a review the user started does (SPEC §7.4).
    public func takeOver(runID: String) async throws -> TerminalLaunch {
        guard let run = try await state.run(runID), run.status == .running, run.mode == .headless, !run.isResumed else {
            throw RunError("Only a review that is running in the background can be taken over.")
        }
        guard run.sessionId != nil else {
            throw RunError("\(AgentAdapters.adapter(for: run.agent).displayName) hasn't given this review a session to continue yet. Try again in a moment.")
        }
        guard let stopping = cancel(runID: runID) else { throw RunError("That review isn't running any more.") }
        await stopping.value
        // The run is ended by the task that was watching it, which also frees the pull request for the terminal.
        for _ in 0..<200 where sessions[run.prKey] != nil { try await Task.sleep(for: .milliseconds(50)) }
        guard sessions[run.prKey] == nil else { throw RunError("The review didn't stop.") }
        return try await resume(runID: runID)
    }

    /// Reopens a finished run's agent session in a terminal, with the worktree as it was. A run of a Review Stack session
    /// continues the whole session.
    public func resume(runID: String) async throws -> TerminalLaunch {
        guard let run = try await state.run(runID) else { throw RunError("That run is no longer known.") }
        if let group = run.sessionGroup { return try await resumeGroup(group) }
        try reserve(run.prKey, runID: runID, mode: .interactive)
        sessions[run.prKey]?.harnessID = run.harnessId
        do {
            let reopened = try await reopen(run)
            let permissions = LaunchPermissions(reopened.permissions)
            let temp = sandboxTemp(permissions, agent: run.agent, artifacts: reopened.artifacts)
            let arguments = try reopened.adapter.resumeArguments(sessionID: reopened.sessionID, LaunchRequest(
                mode: .interactive, worktree: reopened.url.path, model: run.modelRequested, effort: run.effort,
                context: run.context, deniedCommands: reopened.permissions.deniedCommands,
                permissions: permissions, extraArgs: reopened.agentConfig.extraArgs,
                grok: reopened.target.repository.grok
            ))
            let environment = AgentEnvironment.make(
                base: await dependencies.shell.environment(), secrets: reopened.secrets, terminal: true
            ).merging(temp) { _, new in new }
            try checkNotCancelled(run.prKey)
            try await markResumed(reopened)
            emit(.changed)
            return TerminalLaunch(
                runID: runID, prKey: run.prKey, executable: reopened.location.path, arguments: arguments,
                environment: environment, directory: reopened.url, transcript: reopened.artifacts.transcript,
                redactor: reopened.redactor
            )
        } catch {
            sessions[run.prKey] = nil
            emit(.changed)
            throw error
        }
    }

    /// A finished run made ready to continue: its worktree back at the head it reviewed, with what the run had written.
    private struct ReopenedRun {
        var run: RunRecord
        var target: Target
        var url: URL
        var fetched: FetchedPR
        var sessionID: String
        var adapter: any AgentAdapter
        var location: AgentLocation
        var agentConfig: AgentConfig
        var permissions: PermissionsConfig
        var secrets: Set<String>
        var redactor: Redactor
        var artifacts: RunArtifacts
    }

    /// Everything continuing a run needs that can fail, with nothing about the run changed yet.
    private func reopen(_ run: RunRecord) async throws -> ReopenedRun {
        guard let sessionID = run.sessionId else { throw RunError("That run has no session to continue.") }
        let target = try await target(run.prKey)
        let pr = target.pr
        let artifacts = RunArtifacts(dependencies.paths.runDirectory(for: pr.ref, runID: run.id))
        guard let context = try artifacts.read(PRContext.self, from: "context/pr.json") else {
            throw RunError("The saved copy of that run is gone.")
        }
        let agentConfig = target.config.agents[run.agent]
        let location = try await dependencies.discovery.preflight(run.agent, config: agentConfig)
        let adapter = AgentAdapters.adapter(for: run.agent)
        let prepared = try await dependencies.worktrees.prepare(
            pr.ref, host: target.host, context: context, threads: [], revision: run.headSha,
            excluding: .init(paths: Set(run.excludedInstructions ?? []), globs: target.repository.instructionExcludes)
        )
        try artifacts.restore(into: prepared.url)
        let resolved = target.config.permissions(for: target.repository, trigger: run.trigger)
        for (path, data) in try adapter.worktreeFiles(deniedCommands: resolved.deniedCommands, permissions: LaunchPermissions(resolved)) {
            try SafeDirectory(prepared.url).write(data, to: path)
        }
        let secrets = await secrets(target.config)
        var redactor = Redactor()
        secrets.forEach { redactor.register(secret: $0) }
        try checkNotCancelled(run.prKey)
        return ReopenedRun(
            run: run, target: target, url: prepared.url, fetched: prepared.fetched, sessionID: sessionID, adapter: adapter,
            location: location, agentConfig: agentConfig, permissions: resolved, secrets: secrets, redactor: redactor,
            artifacts: artifacts
        )
    }

    /// Marks a reopened run as running again, and watches its findings and brief from what it had already written.
    private func markResumed(_ reopened: ReopenedRun) async throws {
        var run = reopened.run
        let prKey = run.prKey
        // Kept with the run, so that quitting during the session doesn't cost it what it had
        // come to. Its mode stays what the review was: reviewing again repeats that.
        let restoredStatus = run.status
        run.beforeResume = RunRecord.Standing(status: run.status, endedAt: run.endedAt, error: run.error)
        run.status = .running
        run.endedAt = nil
        run.error = nil
        try await state.save(run)
        sessions[prKey]?.worktree = reopened.url
        sessions[prKey]?.redactor = reopened.redactor
        sessions[prKey]?.started = true
        sessions[prKey]?.restoredStatus = restoredStatus
        sessions[prKey]?.fingerprint = try? await dependencies.mirrors.fingerprint(
            of: reopened.target.pr.ref.repo, from: reopened.fetched.mergeBase, to: reopened.fetched.headSha
        )
        let artifacts = reopened.artifacts
        sessions[prKey]?.findings = artifacts.findingsData.map { Self.snapshot(.success($0), runID: run.id, prKey: prKey) }
        sessions[prKey]?.brief = artifacts.briefData.map { BriefSnapshot.read(.success($0), runID: run.id, prKey: prKey) }
        await watch(prKey: prKey, runID: run.id, worktree: reopened.url, brief: run.brief == true, ignoringCurrent: true)
    }

    /// Continues a Review Stack session: every member whose pull request is still open, in the worktree it ran in.
    private func resumeGroup(_ group: String) async throws -> TerminalLaunch {
        let runs = try await state.runs(sessionGroup: group)
        guard let anchorRun = runs.first(where: { $0.id == group }) else {
            throw RunError("The run the session ran in has been deleted, so the session can't be continued.")
        }
        // One whose pull request has closed is left out: nothing can be posted to it.
        var members = [anchorRun]
        for run in runs where run.id != group {
            if let pr = try? await state.pr(run.prKey), pr.state == .open { members.append(run) }
        }
        // Checked for all before any is reserved: the session in the way may be this group's own, already continued,
        // and releasing the group would take its reservations away.
        if let run = members.first(where: { sessions[$0.prKey] != nil }), let existing = sessions[run.prKey] {
            let number = (try? await state.pr(run.prKey))?.number
            throw RunError(
                "\(number.map { "#\($0)" } ?? "A pull request of the session") already has a session. End it before continuing this one.",
                activeRunID: existing.runID
            )
        }
        for run in members {
            var session = Session(runID: run.id, prKey: run.prKey, mode: .interactive)
            session.group = group
            session.heldBy = run.id == group ? nil : anchorRun.prKey
            session.harnessID = run.harnessId
            sessions[run.prKey] = session
        }
        emit(.changed)
        do {
            var reopened: [ReopenedRun] = []
            for run in members { reopened.append(try await reopen(run)) }
            let anchor = reopened[0]
            let others = reopened.dropFirst().map(\.url.path)
            var permissions = LaunchPermissions(anchor.permissions)
            permissions.directories += others
            permissions.otherWorktrees = others
            let temp = sandboxTemp(permissions, agent: anchorRun.agent, artifacts: anchor.artifacts)
            let arguments = try anchor.adapter.resumeArguments(sessionID: anchor.sessionID, LaunchRequest(
                mode: .interactive, worktree: anchor.url.path, model: anchorRun.modelRequested, effort: anchorRun.effort,
                context: anchorRun.context, deniedCommands: anchor.permissions.deniedCommands, permissions: permissions,
                extraArgs: anchor.agentConfig.extraArgs, grok: anchor.target.repository.grok
            ))
            let environment = AgentEnvironment.make(base: await dependencies.shell.environment(), secrets: anchor.secrets, terminal: true)
                .merging(temp) { _, new in new }
            try checkNotCancelled(anchorRun.prKey)
            for member in reopened { try await markResumed(member) }
            emit(.changed)
            return TerminalLaunch(
                runID: group, prKey: anchorRun.prKey, executable: anchor.location.path, arguments: arguments,
                environment: environment, directory: anchor.url, transcript: anchor.artifacts.transcript, redactor: anchor.redactor
            )
        } catch {
            for session in sessions.values where session.group == group {
                await session.monitor?.stop()
                await session.briefMonitor?.stop()
            }
            releaseGroup(group)
            emit(.changed)
            throw error
        }
    }

    private func releaseGroup(_ group: String) {
        for (key, session) in sessions where session.group == group { sessions[key] = nil }
    }

    // MARK: Review Stack

    /// Opens one terminal session that reviews several pull requests of a stack, from the bottom up (SPEC §7.4). Each is
    /// prepared as a single review is, with its own run record, worktree, prompt, findings and brief, and its run carries
    /// the session's group. The agent runs in the lowest one's worktree, with the others added as directories, and is
    /// sent through each one's prompt in turn. It holds each pull request's one session, and is shown on the lowest.
    /// - Parameter requests: Members of one stack, from the bottom up, with the same harness and settings.
    public func startReviewStack(_ requests: [RunRequest]) async throws -> TerminalLaunch {
        guard let anchorKey = requests.first?.prKey else { throw RunError("Choose a pull request to review.") }
        // Reserved before the first suspension, so nothing else can start on any of them meanwhile.
        var runIDs: [String] = []
        for request in requests {
            if let existing = sessions[request.prKey] {
                if let group = runIDs.first { releaseGroup(group) }
                let number = (try? await state.pr(request.prKey))?.number
                throw RunError(
                    "\(number.map { "#\($0)" } ?? "A pull request in the stack") already has a session. End it before reviewing the stack.",
                    activeRunID: existing.runID
                )
            }
            let runID = Self.makeID(dependencies.now())
            var session = Session(runID: runID, prKey: request.prKey, mode: .interactive)
            session.group = runIDs.first ?? runID
            session.heldBy = request.prKey == anchorKey ? nil : anchorKey
            sessions[request.prKey] = session
            runIDs.append(runID)
        }
        emit(.changed)
        var records = [RunRecord?](repeating: nil, count: requests.count)
        do {
            return try await prepareReviewStack(requests, runIDs: runIDs, records: &records)
        } catch {
            for session in sessions.values where session.group == runIDs[0] {
                await session.monitor?.stop()
                await session.briefMonitor?.stop()
            }
            releaseGroup(runIDs[0])
            for case var failed? in records {
                failed.status = error is CancellationError ? .cancelled : .failed
                failed.error = error is CancellationError ? nil : error.localizedDescription
                failed.endedAt = dependencies.now()
                try? await state.save(failed)
            }
            emit(.changed)
            throw error
        }
    }

    private func prepareReviewStack(_ requests: [RunRequest], runIDs: [String], records: inout [RunRecord?]) async throws -> TerminalLaunch {
        let anchorKey = requests[0].prKey
        let anchorPR = try await target(anchorKey).pr
        let prs = try await state.prs(inRepo: anchorPR.repoKey)
        guard let stack = PRStacks.find(in: prs).first(where: { $0.member(anchorKey) != nil }),
              requests.allSatisfy({ stack.member($0.prKey) != nil })
        else { throw RunError("These pull requests aren't one stack any more.") }
        var staged: [StagedReview] = []
        for (index, request) in requests.enumerated() {
            var request = request
            request.attended = true
            staged.append(try await stage(request, runID: runIDs[index], record: &records[index]))
            try checkNotCancelled(anchorKey)
        }
        let anchor = staged[0]
        guard staged.allSatisfy({ $0.adapter.kind == anchor.adapter.kind }) else {
            throw RunError("The pull requests of one session have to be reviewed with the same tool.")
        }
        let others = staged.dropFirst().map(\.prepared.url.path)
        var permissions = LaunchPermissions(anchor.permissions)
        permissions.directories += others
        permissions.otherWorktrees = others
        let temp = sandboxTemp(permissions, agent: anchor.run.agent, artifacts: anchor.artifacts)
        let sessionID = anchor.adapter.preassignsSessionID ? UUID().uuidString.lowercased() : nil
        let launch = LaunchRequest(
            mode: .interactive, worktree: anchor.prepared.url.path, prompt: StackReviewPrompt.initialPrompt, model: anchor.model,
            effort: anchor.run.effort, context: anchor.run.context, deniedCommands: anchor.permissions.deniedCommands,
            permissions: permissions, extraArgs: anchor.agentConfig.extraArgs, sessionID: sessionID, grok: anchor.target.repository.grok
        )
        let arguments = try anchor.adapter.arguments(launch)
        let environment = AgentEnvironment.make(base: await dependencies.shell.environment(), secrets: anchor.secrets, terminal: true)
            .merging(temp) { _, new in new }
        let prompt = StackReviewPrompt.render(
            repository: anchorPR.repo,
            members: staged.map { .init(number: $0.target.pr.number, worktree: $0.prepared.url.path, brief: $0.run.brief == true) },
            others: stack.members.filter { member in !requests.contains { $0.prKey == member.key } }.map(\.number)
        )
        try SafeDirectory(anchor.prepared.url).write(Data(prompt.utf8), to: StackReviewPrompt.path)
        for index in staged.indices {
            try await commit(&staged[index], arguments: arguments, sessionID: sessionID, group: runIDs[0], record: &records[index])
        }
        return TerminalLaunch(
            runID: runIDs[0], prKey: anchorKey, executable: anchor.location.path, arguments: arguments, environment: environment,
            directory: anchor.prepared.url, transcript: anchor.artifacts.transcript, redactor: anchor.redactor
        )
    }

    // MARK: Sessions on the branch

    /// Opens a terminal session in the pull request's fix worktree that grills the user about its open review feedback,
    /// then fixes it, commits and pushes (SPEC §7.4). It isn't a review: it keeps no run record, so it changes nothing
    /// a review decides, and it holds the pull request's one session while it runs.
    /// - Parameter overrides: The tool and the orchestrator's model, effort and context, from Run Options. Mode and post
    ///   mode don't apply: the session is always attended, and posts nothing.
    public func startFix(prKey: String, overrides: SettingsOverride = SettingsOverride()) async throws -> TerminalLaunch {
        try await startOnBranch(prKey: prKey, kind: .fix, overrides: overrides)
    }

    /// Opens a terminal session in the pull request's fix worktree with no task, for the user to direct: to rebase the
    /// branch, for one. Otherwise as `startFix`.
    public func startBlank(prKey: String, overrides: SettingsOverride = SettingsOverride()) async throws -> TerminalLaunch {
        try await startOnBranch(prKey: prKey, kind: .blank, overrides: overrides)
    }

    /// Opens a terminal session in the pull request's fix worktree that rebases its branch onto the base branch and
    /// pushes it with a lease, without asking first: starting it is the go-ahead. It stops for the user on a conflict,
    /// or when the worktree holds work that isn't on GitHub. Refused when there is nowhere to push, or nothing to
    /// rebase. Otherwise as `startFix`.
    /// - Parameter onto: For a pull request stacked on one whose branch was rewritten: that one's new head, and the
    ///   head this one was built on, so that only this one's own commits move.
    public func startRebase(
        prKey: String, overrides: SettingsOverride = SettingsOverride(), onto: RebaseOnto? = nil
    ) async throws -> TerminalLaunch {
        try await startOnBranch(prKey: prKey, kind: .rebase, overrides: overrides, onto: onto)
    }

    /// Opens a session that rebuilds the user's own pull request as a stack, as the brief of its current content
    /// proposed (SPEC §7.4). Refused, with the reason, when the split can't be made.
    public func startSplit(prKey: String, overrides: SettingsOverride = SettingsOverride()) async throws -> TerminalLaunch {
        try await startOnBranch(prKey: prKey, kind: .split, overrides: overrides)
    }

    /// The brief's proposal for a split, once the split is known to be possible, branch names included.
    private func splitProposal(_ pr: PRRecord, host: GitHubHost) async throws -> (brief: BriefDocument, split: BriefSplit) {
        let brief = try await SplitSession.currentBrief(pr, state: state, paths: dependencies.paths)
        let prs = try await state.prs(inRepo: pr.repoKey)
        // Its own session is already reserved.
        if let reason = SplitSession.unavailable(pr: pr, proposal: brief?.split, prs: prs, hasSession: false) { throw RunError(reason) }
        let existing = try await dependencies.mirrors.splitBranches(pr.ref, host: host, original: pr.headRef)
        if let reason = SplitSession.unavailable(pr: pr, proposal: brief?.split, prs: prs, hasSession: false, existing: Array(existing.keys)) {
            throw RunError(reason)
        }
        guard let brief, let split = brief.split else { throw RunError("The brief of its current content proposes no split.") }
        return (brief, split)
    }

    /// Has GitHub rebase the pull request's branch onto its base branch, as its "Update with rebase" does, so that the
    /// approvals a push would dismiss stay. It holds the pull request's one session while it works. When it takes a
    /// session (GitHub refuses, as it does on a conflict, or the branch worktree holds work that isn't on GitHub),
    /// nothing is changed and the answer says why: `startRebase` is then the way to do it.
    /// - Parameter onto: For a pull request stacked on one whose branch moved: that one's new head, and the head this
    ///   one was built on.
    public func rebase(prKey: String, onto: RebaseOnto? = nil) async throws -> GitHubRebase {
        let runID = "\(SessionKind.rebase.idPrefix)\(Self.makeID(dependencies.now()))"
        try reserve(prKey, runID: runID, mode: .interactive)
        sessions[prKey]?.kind = .rebase
        emit(.changed)
        let result: Result<GitHubRebase, any Error>
        do {
            result = .success(try await rebaseOnGitHub(prKey: prKey, onto: onto))
        } catch {
            result = .failure(error)
        }
        sessions[prKey] = nil
        emit(.changed)
        return try result.get()
    }

    /// How long to wait, in turn, for GitHub to move a branch it has agreed to rebase.
    static let rebasePatience: [Duration] = [.seconds(1), .seconds(2), .seconds(3), .seconds(4), .seconds(5)]

    private func rebaseOnGitHub(prKey: String, onto: RebaseOnto?) async throws -> GitHubRebase {
        let target = try await target(prKey)
        let (pr, host) = (target.pr, target.host)
        let client = await dependencies.clients.client(for: host)
        let before: FetchedPR
        switch try await dependencies.worktrees.checkRebase(
            pr.ref, host: host, baseRef: pr.baseRef, branch: pr.headRef, onto: onto, head: try? await client.headSha(of: pr.ref)
        ) {
        case .upToDate: return .upToDate
        case .needsSession(let why): return .needsSession(why)
        case .ready(let fetched): before = fetched
        }
        var head: String
        do {
            head = try await client.rebaseBranch(of: pr.ref, expectedHead: before.headSha)
        } catch let error where GitHubRebase.isRefusal(error) {
            return .needsSession(GitHubRebase.refusal(error))
        }
        for pause in Self.rebasePatience where head == before.headSha {
            try? await Task.sleep(for: pause)
            if let now = try? await client.headSha(of: pr.ref) { head = now }
        }
        let moved = head == before.headSha ? nil : head
        let changed = await dependencies.worktrees.settleRebase(
            pr.ref, host: host, baseRef: pr.baseRef, branch: pr.headRef, before: before, head: moved, onto: onto
        )
        return .rebased(from: before.headSha, to: moved, changed: changed)
    }

    /// Has GitHub rebase the pull requests stacked above one whose branch moved, each onto the new head of the one
    /// below it, parent first, as `rebase` does. One already built on the new head is left alone, and so is everything
    /// stacked on one that GitHub can't rebase, which is for a session.
    /// - Parameter builtOn: The head a pull request's children were built on, by its key, where that isn't the head
    ///   GitHub rebased it from: as it was when a session that pushed to it started.
    public func rebaseAbove(prKey: String, from old: String, to new: String, builtOn: [String: String] = [:]) async -> [StackRebaseStep] {
        guard let pr = try? await state.pr(prKey), let prs = try? await state.prs(inRepo: pr.repoKey),
              let stack = PRStacks.find(in: prs).first(where: { $0.member(prKey) != nil })
        else { return [] }
        var steps: [StackRebaseStep] = []
        var pending = [(prKey, RebaseOnto(new: new, old: old))]
        while !pending.isEmpty {
            let (key, onto) = pending.removeFirst()
            for child in stack.children(of: key) {
                let result: Result<GitHubRebase, any Error>
                do {
                    result = .success(try await rebase(prKey: child.key, onto: onto))
                } catch {
                    result = .failure(error)
                }
                let (step, next) = StackRebaseStep.after(child, result: result, onto: onto, builtOn: builtOn[child.key])
                steps.append(step)
                if let next {
                    pending.append((child.key, next))
                } else if step.holdsBackTheStack {
                    steps += StackRebaseStep.leftAlone(above: child, in: stack)
                }
            }
        }
        return steps
    }

    private func stack(containing key: String) async -> PRStack? {
        guard let pr = try? await state.pr(key), let prs = try? await state.prs(inRepo: pr.repoKey) else { return nil }
        return PRStacks.find(in: prs).first { $0.member(key) != nil }
    }

    /// The pull requests whose branch is somewhere other than `startHeads` has it on GitHub, with where it is now.
    /// `complete` is false when GitHub couldn't be asked about one of them, so that none moved can't be concluded.
    private func movedHeads(since startHeads: [String: String]) async -> (moved: [String: String], complete: Bool) {
        var now: [String: String] = [:]
        var complete = true
        for (key, start) in startHeads {
            // One that is closed or gone has nothing to follow up.
            guard let pr = try? await state.pr(key), pr.state == .open else { continue }
            guard let target = try? await target(key) else {
                // Its repository or host is out of the config, and may be put back.
                complete = false
                continue
            }
            let client = await dependencies.clients.client(for: target.host)
            do {
                let head = try await client.headSha(of: target.pr.ref)
                if head != start { now[key] = head }
            } catch {
                complete = false
            }
        }
        return (now, complete)
    }

    /// A session that pushed to branches with pull requests stacked on them, and has not been followed up.
    public struct StackFollowUp: Equatable, Sendable, Identifiable {
        public var id: String
        public var prKey: String
        public var kind: SessionKind
        /// The pull requests whose branch it moved that have others stacked on them.
        public var moved: [String]
    }

    /// How long a session whose branches can't be asked about is kept for a later start to look at.
    static let followUpLimit: TimeInterval = 7 * 24 * 60 * 60

    /// The sessions whose pushes the stack hasn't been rebased for, as a quit or crash left them, to offer the rebase
    /// for. A session that moved nothing the stack depends on is settled here, as there is nothing to offer for it.
    public func unsettledFollowUps() async -> [StackFollowUp] {
        var found: [StackFollowUp] = []
        let open = Set(sessions.values.map(\.runID))
        for record in (try? await state.unsettledStackSessions()) ?? [] where !open.contains(record.id) {
            let (now, complete) = await movedHeads(since: record.startHeads)
            var withStackAbove: [String] = []
            if let first = record.startHeads.keys.first, let stack = await stack(containing: first) {
                withStackAbove = now.keys.sorted().filter { key in stack.members.contains { $0.parent == key } }
            }
            guard !withStackAbove.isEmpty else {
                // Offline, nothing moving proves nothing: it is looked at again at the next start. Not for ever, as a
                // repository that was transferred or a token that lost access would never answer.
                let stale = dependencies.now().timeIntervalSince(record.endedAt ?? record.startedAt) > Self.followUpLimit
                if complete || stale { try? await state.settleStartHeads(record.id) }
                continue
            }
            found.append(StackFollowUp(id: record.id, prKey: record.prKey, kind: record.kind, moved: withStackAbove))
        }
        return found
    }

    /// Rebases the pull requests stacked on what a session moved, as `rebaseAfterSession` does for one that ended in
    /// front of the app, and settles it if GitHub could be asked about every branch. A session that is not known, or
    /// already settled, has nothing to follow.
    public func followUp(sessionID: String) async -> (moved: [String], steps: [StackRebaseStep]) {
        guard let record = try? await state.branchSession(sessionID), !record.startHeads.isEmpty else { return ([], []) }
        let session = SessionInfo(runID: record.id, prKey: record.prKey, mode: .interactive, kind: record.kind, startHeads: record.startHeads)
        let result = await rebaseStack(after: session)
        // A head that couldn't be read may have moved: the session stays unsettled, and is offered at the next start.
        if result.complete { try? await state.settleStartHeads(sessionID) }
        return (result.moved, result.steps)
    }

    /// Leaves what a session moved as it is: the stack isn't rebased for it.
    public func settleFollowUp(sessionID: String) async {
        try? await state.settleStartHeads(sessionID)
    }

    /// After a session on the branch has ended: for each of its pull requests whose branch moved on GitHub while it
    /// ran, has GitHub rebase the pull requests stacked on it, as `rebaseAbove` does, relative to the heads they were
    /// built on when the session started.
    /// - Returns: The pull requests whose branch moved, and what became of the ones above them.
    public func rebaseAfterSession(_ session: SessionInfo) async -> (moved: [String], steps: [StackRebaseStep]) {
        let result = await rebaseStack(after: session)
        return (result.moved, result.steps)
    }

    /// `complete` is as `movedHeads` gives it.
    private func rebaseStack(after session: SessionInfo) async -> (moved: [String], steps: [StackRebaseStep], complete: Bool) {
        guard let first = session.startHeads.keys.first, let stack = await stack(containing: first) else { return ([], [], true) }
        let (now, complete) = await movedHeads(since: session.startHeads)
        // Rebasing one carries everything stacked on it, moved or not.
        func belowMoved(_ key: String) -> Bool {
            var current = stack.member(key)?.parent
            while let parent = current {
                if now[parent] != nil { return true }
                current = stack.member(parent)?.parent
            }
            return false
        }
        let moved = stack.members.map(\.key).filter { now[$0] != nil }
        var steps: [StackRebaseStep] = []
        for key in moved where !belowMoved(key) {
            guard let start = session.startHeads[key], let head = now[key] else { continue }
            steps += await rebaseAbove(prKey: key, from: start, to: head, builtOn: session.startHeads)
        }
        // One the session itself moved onto the new head below it comes back up to date, which says nothing of the
        // pull requests stacked on it: they were built on its head as the session found it.
        for key in moved where belowMoved(key) && steps.contains(where: { $0.key == key && $0.outcome == .upToDate }) {
            guard let start = session.startHeads[key], let head = now[key] else { continue }
            steps += await rebaseAbove(prKey: key, from: start, to: head, builtOn: session.startHeads)
        }
        return (moved, steps, complete)
    }

    /// What a session on the branch takes from Run Options.
    public static func branchOverrides(_ overrides: SettingsOverride) -> SettingsOverride {
        SettingsOverride(agent: overrides.agent, orchestrator: overrides.orchestrator, mode: .interactive)
    }

    private func startOnBranch(
        prKey: String, kind: SessionKind, overrides: SettingsOverride, onto: RebaseOnto? = nil
    ) async throws -> TerminalLaunch {
        let runID = "\(kind.idPrefix)\(Self.makeID(dependencies.now()))"
        try reserve(prKey, runID: runID, mode: .interactive)
        sessions[prKey]?.kind = kind
        // Announced before the fetch and checkout, so the session can be ended while those run.
        emit(.changed)
        do {
            return try await prepareOnBranch(prKey: prKey, runID: runID, kind: kind, overrides: overrides, onto: onto)
        } catch {
            sessions[prKey] = nil
            emit(.changed)
            throw error
        }
    }

    /// The deny rule a fix session drops, and the only one: a narrower rule, such as one for a force-push, still holds
    /// wherever the tool can name it (`LaunchRequest.pushes`).
    public static func isPushRule(_ command: String) -> Bool {
        command.split(whereSeparator: \.isWhitespace).joined(separator: " ") == "git push"
    }

    /// The agent a session on the branch runs: no harness, the repository's agent settings and Run Options' tool and
    /// model, always attended.
    private struct BranchAgent {
        var settings: ResolvedSettings
        var kind: AgentKind
        var config: AgentConfig
        var location: AgentLocation
        var adapter: any AgentAdapter
        var model: String?
    }

    private func branchAgent(config: Config, repository: RepositoryConfig, overrides: SettingsOverride) async throws -> BranchAgent {
        let settings = SettingsResolver.resolve(
            config: config, harness: SettingsOverride(), repository: repository.agentOverrides, run: Self.branchOverrides(overrides)
        )
        let kind = settings.agent.value
        let agentConfig = config.agents[kind]
        let location = try await dependencies.discovery.preflight(kind, config: agentConfig)
        let adapter = AgentAdapters.adapter(for: kind)
        let requestedModel = settings.model.value
        let available = requestedModel == nil || !adapter.requiresListedModel
            ? [] : await dependencies.discovery.models(kind, location: location)
        let model = try adapter.composeModel(
            requestedModel, effort: settings.effort.value, context: settings.context.value, config: agentConfig, available: available
        )
        return BranchAgent(settings: settings, kind: kind, config: agentConfig, location: location, adapter: adapter, model: model)
    }

    private func prepareOnBranch(
        prKey: String, runID: String, kind: SessionKind, overrides: SettingsOverride, onto: RebaseOnto?
    ) async throws -> TerminalLaunch {
        let target = try await target(prKey)
        let (config, pr, repository) = (target.config, target.pr, target.repository)
        let agent = try await branchAgent(config: config, repository: repository, overrides: overrides)
        try checkNotCancelled(prKey)

        let push = PushTarget.make(for: pr)
        let split = kind == .split ? try await splitProposal(pr, host: target.host) : nil
        if kind == .rebase, push.target == nil {
            throw RunError("A rebase has to be pushed, and this one can't be. \(push.problem ?? "PR Patrol has nowhere to push to.")")
        }
        let client = await dependencies.clients.client(for: target.host)
        let viewer = try await client.viewerLogin()
        let detail = try await client.pullRequestDetails([pr.number], in: pr.ref.repo).first
        let feedback = FeedbackContext.collect(detail: detail, viewer: viewer)
        if kind == .fix, feedback.openCount == 0 {
            throw RunError("There's no open review feedback on this pull request to fix.")
        }
        // Whose commits are whose decides how fixes are committed. Without it the agent asks.
        let logins = (try? await client.commitAuthors(of: pr.ref)) ?? [:]
        try checkNotCancelled(prKey)
        let hadWorktree = dependencies.worktrees.hasFixWorktree(pr.ref)
        let prepared = try await dependencies.worktrees.prepareFix(
            pr.ref, host: target.host, branch: pr.headRef,
            inputs: .init(context: Self.context(pr, detail: detail), feedback: feedback, logins: logins, viewer: viewer),
            excluding: .init(globs: repository.instructionExcludes)
        )
        try checkNotCancelled(prKey)
        if kind == .rebase, prepared.status?.needsRebase == false {
            // Made only to find this out, so it isn't left behind. One that was already there stays.
            if !hadWorktree {
                _ = try? await dependencies.worktrees.removeFix(
                    pr.ref, headSha: prepared.fetched.headSha, branch: pr.headRef, onlyIfSettled: true
                )
            }
            throw RunError("There's nothing to rebase: the branch already has everything on \(pr.baseRef).")
        }

        var stackedOn: Int?
        if onto != nil, let prs = try? await state.prs(inRepo: pr.repoKey) {
            let stack = PRStacks.find(in: prs).first { $0.member(prKey) != nil }
            stackedOn = stack?.member(prKey)?.parent.flatMap { stack?.member($0)?.number }
        }
        var parameters = Self.parameters(pr, prepared: prepared, viewer: viewer, push: push)
        parameters.onto = onto.map { .init(onto: $0, below: stackedOn) }
        if let split {
            let worktree = SafeDirectory(prepared.url)
            let context = SplitSession.context(split.split, brief: split.brief, branch: pr.headRef, head: prepared.fetched.headSha)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try worktree.write(try encoder.encode(context), to: SplitSession.proposalPath)
            // An earlier session's files describe another split.
            try? worktree.remove(SplitSession.resultPath)
            try? worktree.remove(SplitSession.createdPath)
            try await dependencies.mirrors.pinSplitStart(pr.ref, sha: prepared.fetched.headSha)
            parameters.proposedParts = split.split.parts.count
        }
        let prompt = BranchSessionPrompt.render(parameters, kind: kind)
        try SafeDirectory(prepared.url).write(Data(prompt.utf8), to: BranchSessionPrompt.path(for: kind))
        return try await launchOnBranch(
            prKey: prKey, runID: runID, kind: kind, agent: agent, config: config, repository: repository,
            worktrees: [prepared.url], startHeads: [prKey: prepared.fetched.headSha], prKeys: [prKey]
        )
    }

    private static func context(_ pr: PRRecord, detail: PullRequestDetail?) -> PRContext {
        PRContext(
            repository: pr.repo, number: pr.number, title: pr.title, author: pr.author, url: pr.url,
            isDraft: pr.isDraft, labels: pr.labels, description: detail?.body ?? "", baseRef: pr.baseRef,
            baseSha: pr.baseSha, mergeBase: "", headSha: pr.headSha
        )
    }

    private static func parameters(
        _ pr: PRRecord, prepared: PreparedFix, viewer: String, push: (target: PushTarget?, problem: String?)
    ) -> BranchSessionPrompt.Parameters {
        var parameters = BranchSessionPrompt.Parameters(
            repository: pr.repo, number: pr.number, author: pr.author, isMine: pr.isMine, viewer: viewer,
            worktree: prepared.url.path, branch: prepared.branch, tip: prepared.tip, headSha: prepared.fetched.headSha,
            mergeBase: prepared.fetched.mergeBase, containsHead: prepared.containsHead, reused: prepared.reused,
            push: push.target, pushProblem: push.problem,
            baseRef: pr.baseRef, baseSha: prepared.fetched.baseSha, status: prepared.status
        )
        parameters.head = prepared.head
        return parameters
    }

    /// Gives every worktree the agent's configuration and starts the agent in the first, which may work in the others.
    /// What a session on the branch may do: the repository's permissions without the plain `git push` deny rule, or,
    /// for Open Session, the escape hatch, everything allowed and nothing denied.
    private struct BranchAccess {
        var permissions: LaunchPermissions
        var denied: [String]
        var grok: GrokSettings
        var unrestricted: Bool
    }

    private static func branchAccess(kind: SessionKind, config: Config, repository: RepositoryConfig, worktrees: [URL]) -> BranchAccess {
        let resolved = config.permissions(for: repository)
        var permissions = LaunchPermissions(resolved)
        // Sandbox commands is for reviews. A session on the branch commits into the mirror, fetches and pushes, and the
        // sandbox stops all three.
        permissions.sandbox = false
        permissions.directories += worktrees.dropFirst().map(\.path)
        let unrestricted = kind == .blank
        var grok = repository.grok
        if unrestricted {
            permissions.mode = .allowAll
            grok.hardened = false
            grok.sandbox = ""
        }
        let denied = unrestricted ? [] : resolved.deniedCommands.filter { !Self.isPushRule($0) }
        return BranchAccess(permissions: permissions, denied: denied, grok: grok, unrestricted: unrestricted)
    }

    /// Gives every worktree the agent's files for the session. Written even when empty, so that rules an earlier
    /// session left in a worktree don't hold.
    private static func writeAgentFiles(_ adapter: any AgentAdapter, access: BranchAccess, into worktrees: [URL]) throws -> [String: Data] {
        let files = try adapter.worktreeFiles(deniedCommands: access.denied, permissions: access.permissions)
        for url in worktrees {
            for (path, data) in files { try SafeDirectory(url).write(data, to: path) }
        }
        return files
    }

    private static func sessionFolder(_ id: String) -> String { "\(WorktreeManager.scratch)/sessions/\(id)" }

    /// - Parameter prKeys: Every pull request it holds, the one it runs in first.
    private func launchOnBranch(
        prKey: String, runID: String, kind: SessionKind, agent: BranchAgent, config: Config, repository: RepositoryConfig,
        worktrees: [URL], startHeads: [String: String], prKeys: [String]
    ) async throws -> TerminalLaunch {
        guard let home = worktrees.first else { throw RunError("There's no worktree to start the session in.") }
        let worktree = SafeDirectory(home)
        let access = Self.branchAccess(kind: kind, config: config, repository: repository, worktrees: worktrees)
        let (permissions, denied) = (access.permissions, access.denied)
        let files = try Self.writeAgentFiles(agent.adapter, access: access, into: worktrees)

        let secrets = await secrets(config)
        var redactor = Redactor()
        secrets.forEach { redactor.register(secret: $0) }
        let settings = agent.settings
        let sessionID = agent.adapter.preassignsSessionID ? UUID().uuidString.lowercased() : nil
        var launch = LaunchRequest(
            mode: .interactive, worktree: home.path, prompt: BranchSessionPrompt.initialPrompt(for: kind), model: agent.model,
            effort: settings.effort.value, context: settings.context.value, deniedCommands: denied, permissions: permissions,
            extraArgs: agent.config.extraArgs, sessionID: sessionID, grok: access.grok
        )
        launch.unrestricted = access.unrestricted
        launch.pushes = true
        let arguments = try agent.adapter.arguments(launch)
        let environment = AgentEnvironment.make(base: await dependencies.shell.environment(), secrets: secrets, terminal: true)

        // Kept in the fix worktree, with everything else about the fix, and gone with it.
        let folder = Self.sessionFolder(runID)
        let record = LaunchRecord(
            agent: agent.kind, mode: .interactive, executable: agent.location.path, arguments: arguments, model: agent.model,
            effort: settings.effort.value, context: settings.context.value, deniedCommands: denied,
            extraArgs: agent.config.extraArgs, workingDirectory: home.path, worktreeFiles: files.keys.sorted()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try worktree.write(redactor.redact(try encoder.encode(record)), to: "\(folder)/launch.json")
        try checkNotCancelled(prKey)
        try await state.save(BranchSessionRecord(
            id: runID, prKey: prKey, prKeys: prKeys, kind: kind, agent: agent.kind, sessionId: sessionID, model: agent.model,
            effort: settings.effort.value, context: settings.context.value, worktrees: worktrees.map(\.path),
            startedAt: dependencies.now(), startHeads: startHeads
        ))

        sessions[prKey]?.worktree = home
        sessions[prKey]?.redactor = redactor
        sessions[prKey]?.started = true
        sessions[prKey]?.startHeads = startHeads
        emit(.changed)
        return TerminalLaunch(
            runID: runID, prKey: prKey, executable: agent.location.path, arguments: arguments, environment: environment,
            directory: home, transcript: home.appending(path: "\(folder)/transcript.log"), redactor: redactor
        )
    }

    /// Continues a session on the branch in the worktrees it worked in, with the agent's own record of the conversation
    /// and the permissions its kind has today. Only the newest on its pull request can be: a later one has since worked
    /// on the branch.
    public func resumeBranchSession(_ id: String) async throws -> TerminalLaunch {
        guard let record = try await state.branchSession(id) else { throw RunError("That session is no longer known.") }
        let adapter = AgentAdapters.adapter(for: record.agent)
        guard let sessionID = record.sessionId else {
            throw RunError("\(adapter.displayName) gave that session no id that PR Patrol could continue it by.")
        }
        guard try await state.branchSessions(prKey: record.prKey).first?.id == id else {
            throw RunError("A later session has worked on this branch since. Continue that one instead.")
        }
        try reserve(record.prKey, runID: id, mode: .interactive)
        sessions[record.prKey]?.kind = record.kind
        for key in record.prKeys.dropFirst() {
            if let existing = sessions[key] {
                release(id)
                let number = (try? await state.pr(key))?.number
                throw RunError(
                    "\(number.map { "#\($0)" } ?? "A pull request it holds") already has a session. End it before continuing this one.",
                    activeRunID: existing.runID
                )
            }
            var held = Session(runID: id, prKey: key, mode: .interactive, kind: record.kind)
            held.heldBy = record.prKey
            sessions[key] = held
        }
        emit(.changed)
        do {
            let target = try await target(record.prKey)
            let worktrees = record.worktrees.map { URL(filePath: $0, directoryHint: .isDirectory) }
            guard let home = worktrees.first, worktrees.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
                throw RunError("The branch worktree it worked in is gone, so it can't be continued.")
            }
            let agentConfig = target.config.agents[record.agent]
            let location = try await dependencies.discovery.preflight(record.agent, config: agentConfig)
            let access = Self.branchAccess(kind: record.kind, config: target.config, repository: target.repository, worktrees: worktrees)
            _ = try Self.writeAgentFiles(adapter, access: access, into: worktrees)
            var launch = LaunchRequest(
                mode: .interactive, worktree: home.path, model: record.model, effort: record.effort, context: record.context,
                deniedCommands: access.denied, permissions: access.permissions, extraArgs: agentConfig.extraArgs, grok: access.grok
            )
            launch.unrestricted = access.unrestricted
            launch.pushes = true
            let arguments = try adapter.resumeArguments(sessionID: sessionID, launch)
            let secrets = await secrets(target.config)
            var redactor = Redactor()
            secrets.forEach { redactor.register(secret: $0) }
            let environment = AgentEnvironment.make(base: await dependencies.shell.environment(), secrets: secrets, terminal: true)
            // What it started from stays, so that what it pushed before the quit is followed up when it ends. Where
            // that has been done, or nothing was kept, it starts from the heads as they are now.
            var startHeads = record.startHeads
            for key in record.prKeys where startHeads[key] == nil {
                if let pr = try await state.pr(key) { startHeads[key] = pr.headSha }
            }
            let folder = home.appending(path: Self.sessionFolder(id), directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try checkNotCancelled(record.prKey)

            var resumed = record
            resumed.status = .running
            resumed.endedAt = nil
            resumed.exitStatus = nil
            resumed.startHeads = startHeads
            try await state.save(resumed)
            sessions[record.prKey]?.worktree = home
            sessions[record.prKey]?.redactor = redactor
            sessions[record.prKey]?.started = true
            sessions[record.prKey]?.startHeads = startHeads
            emit(.changed)
            return TerminalLaunch(
                runID: id, prKey: record.prKey, executable: location.path, arguments: arguments, environment: environment,
                directory: home, transcript: folder.appending(path: "transcript.log"), redactor: redactor
            )
        } catch {
            release(id)
            emit(.changed)
            throw error
        }
    }

    /// What was found when PR Patrol started and an earlier one had not ended cleanly.
    public struct StartRecovery: Equatable, Sendable {
        /// Agents an earlier PR Patrol left running, which were ended.
        public var agentsEnded: Int
        /// Sessions on the branch recorded from the files they left in their worktrees.
        public var sessionsRecorded: Int
    }

    /// What PR Patrol does first at start, before anything is spawned or shown: ends the agents an earlier one left
    /// running, so that nothing still writes into a worktree; then marks the runs and sessions it left active as
    /// interrupted; then records the sessions it never kept records of. The app and CrashProbe both start with this.
    @discardableResult
    public func recoverAtStart() async throws -> StartRecovery {
        ProcessJournal.keep(in: dependencies.paths.running)
        let ended = await ProcessJournal.reapOrphans(in: dependencies.paths.running)
        // What a run that was cut short left in its sandbox's folder for temporary files goes with it.
        for run in try await state.allRuns() where run.status.isActive {
            if let ref = try await state.pr(run.prKey)?.ref {
                RunArtifacts(dependencies.paths.runDirectory(for: ref, runID: run.id)).removeSandboxTemp()
            }
        }
        try await state.failInterruptedRuns(at: dependencies.now())
        return StartRecovery(agentsEnded: ended.count, sessionsRecorded: await recordLeftoverSessions())
    }

    /// Records the sessions on the branch that PR Patrol started before it kept records of them, from the files they
    /// left in their worktrees, so that they can be found and the newest continued. Whether one ended or was cut short
    /// can't be told, so each is recorded as ended.
    /// - Returns: How many were recorded.
    @discardableResult
    public func recordLeftoverSessions() async -> Int {
        guard let prs = try? await state.allPRs() else { return 0 }
        let files = FileManager.default
        var recorded = 0
        for pr in prs {
            let folder = dependencies.paths.fixWorktree(for: pr.ref).appending(path: "\(WorktreeManager.scratch)/sessions")
            guard let names = try? files.contentsOfDirectory(atPath: folder.path) else { continue }
            for name in names.sorted() where SessionKind.of(runID: name).isOnBranch {
                do {
                    guard try await state.branchSession(name) == nil else { continue }
                } catch {
                    continue
                }
                let launchFile = folder.appending(path: "\(name)/launch.json")
                guard let data = try? Data(contentsOf: launchFile), let launch = try? JSONDecoder().decode(LaunchRecord.self, from: data) else {
                    continue
                }
                func modified(_ url: URL) -> Date? { (try? files.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }
                let started = modified(launchFile) ?? dependencies.now()
                var record = BranchSessionRecord(
                    id: name, prKey: pr.key, prKeys: [pr.key], kind: .of(runID: name), agent: launch.agent,
                    sessionId: Self.sessionID(in: launch.arguments), model: launch.model, effort: launch.effort,
                    context: launch.context, worktrees: [launch.workingDirectory], status: .ended, startedAt: started
                )
                record.endedAt = modified(folder.appending(path: "\(name)/transcript.log")) ?? started
                if (try? await state.save(record)) != nil { recorded += 1 }
            }
        }
        return recorded
    }

    /// The session id a launch line gave the agent, for the tools that take one at the start.
    static func sessionID(in arguments: [String]) -> String? {
        zip(arguments, arguments.dropFirst()).first { $0.0 == "--session-id" }?.1
    }

    // MARK: Fix Stack

    /// Opens one terminal session for several pull requests of a stack. It grills the user about the open feedback on
    /// all of them, checks what the pull requests above each already deal with, then fixes each on its own branch from
    /// the bottom up and pushes each once the user agrees. Each gets a branch worktree as `startFix` makes it, with
    /// the stack context a review gets; the session runs in the lowest one's and may work in the others. It holds
    /// each pull request's one session, and is shown on the lowest.
    /// - Parameter prKeys: Members of one stack, from the bottom up.
    public func startFixStack(prKeys: [String], overrides: SettingsOverride = SettingsOverride()) async throws -> TerminalLaunch {
        guard let anchor = prKeys.first else { throw RunError("Choose a pull request to fix.") }
        let runID = "\(SessionKind.fixStack.idPrefix)\(Self.makeID(dependencies.now()))"
        // Reserved before the first suspension, so nothing else can start on any of them meanwhile.
        try reserve(anchor, runID: runID, mode: .interactive)
        sessions[anchor]?.kind = .fixStack
        for key in prKeys.dropFirst() {
            if let existing = sessions[key] {
                release(runID)
                let number = (try? await state.pr(key))?.number
                throw RunError(
                    "\(number.map { "#\($0)" } ?? "A pull request in the stack") already has a session. End it before fixing the stack.",
                    activeRunID: existing.runID
                )
            }
            var held = Session(runID: runID, prKey: key, mode: .interactive, kind: .fixStack)
            held.heldBy = anchor
            sessions[key] = held
        }
        emit(.changed)
        do {
            return try await prepareFixStack(prKeys: prKeys, runID: runID, overrides: overrides)
        } catch {
            release(runID)
            emit(.changed)
            throw error
        }
    }

    private func release(_ runID: String) {
        for (key, session) in sessions where session.runID == runID { sessions[key] = nil }
    }

    private func prepareFixStack(prKeys: [String], runID: String, overrides: SettingsOverride) async throws -> TerminalLaunch {
        let anchorKey = prKeys[0]
        var targets: [Target] = []
        for key in prKeys { targets.append(try await target(key)) }
        let anchor = targets[0]
        let prs = try await state.prs(inRepo: anchor.pr.repoKey)
        guard let stack = PRStacks.find(in: prs).first(where: { $0.member(anchorKey) != nil }),
              prKeys.allSatisfy({ stack.member($0) != nil })
        else { throw RunError("These pull requests aren't one stack any more.") }
        let (config, repository) = (anchor.config, anchor.repository)
        let agent = try await branchAgent(config: config, repository: repository, overrides: overrides)
        try checkNotCancelled(anchorKey)

        let client = await dependencies.clients.client(for: anchor.host)
        let viewer = try await client.viewerLogin()
        let details = try await client.pullRequestDetails(targets.map(\.pr.number), in: anchor.pr.ref.repo)
        func detail(_ pr: PRRecord) -> PullRequestDetail? { details.first { $0.number == pr.number } }
        let feedback = targets.map { FeedbackContext.collect(detail: detail($0.pr), viewer: viewer) }
        guard feedback.contains(where: { $0.openCount > 0 }) else {
            throw RunError("There's no open review feedback on these pull requests to fix.")
        }
        try checkNotCancelled(anchorKey)

        var members: [StackFixPrompt.Member] = []
        var worktrees: [URL] = []
        var startHeads: [String: String] = [:]
        for (target, feedback) in zip(targets, feedback) {
            let pr = target.pr
            let logins = (try? await client.commitAuthors(of: pr.ref)) ?? [:]
            let prepared = try await dependencies.worktrees.prepareFix(
                pr.ref, host: target.host, branch: pr.headRef,
                inputs: .init(context: Self.context(pr, detail: detail(pr)), feedback: feedback, logins: logins, viewer: viewer),
                excluding: .init(globs: repository.instructionExcludes), stack: StackRequest.make(for: pr, among: prs)
            )
            try checkNotCancelled(anchorKey)
            members.append(StackFixPrompt.Member(
                parameters: Self.parameters(pr, prepared: prepared, viewer: viewer, push: PushTarget.make(for: pr)),
                stackedOn: stack.member(pr.key)?.parent.flatMap { stack.member($0)?.number }, openFeedback: feedback.openCount
            ))
            worktrees.append(prepared.url)
            startHeads[pr.key] = prepared.fetched.headSha
        }
        let others = stack.members.filter { !prKeys.contains($0.key) }.map(\.number)
        let prompt = StackFixPrompt.render(members: members, others: others, viewer: viewer)
        try SafeDirectory(worktrees[0]).write(Data(prompt.utf8), to: StackFixPrompt.path)
        return try await launchOnBranch(
            prKey: anchorKey, runID: runID, kind: .fixStack, agent: agent, config: config, repository: repository,
            worktrees: worktrees, startHeads: startHeads, prKeys: prKeys
        )
    }

    // MARK: Findings

    private func watch(prKey: String, runID: String, worktree: URL, brief: Bool, ignoringCurrent: Bool = false) async {
        let monitor = FindingsMonitor(worktree: worktree) { [weak self] result in
            await self?.received(result, prKey: prKey, runID: runID)
        }
        sessions[prKey]?.monitor = monitor
        if ignoringCurrent { await monitor.prime() }
        await monitor.start()
        guard brief else { return }
        let briefMonitor = FindingsMonitor(worktree: worktree, path: RunArtifacts.briefPath, limit: BriefDocument.sizeLimit) { [weak self] result in
            await self?.receivedBrief(result, prKey: prKey, runID: runID)
        }
        sessions[prKey]?.briefMonitor = briefMonitor
        if ignoringCurrent { await briefMonitor.prime() }
        await briefMonitor.start()
    }

    /// Each version of the brief is kept and summed up as it comes, headless or not: it is read while the review runs.
    /// A bad one never holds up the findings.
    private func receivedBrief(_ result: Result<Data, any Error>, prKey: String, runID: String) async {
        guard let session = sessions[prKey], session.runID == runID else { return }
        let redacted = result.map { session.redactor.redact($0) }
        let snapshot = BriefSnapshot.read(redacted, runID: runID, prKey: prKey)
        sessions[prKey]?.brief = snapshot
        if case .success(let data) = redacted, let ref = try? await state.pr(prKey)?.ref {
            try? SafeDirectory(dependencies.paths.runDirectory(for: ref, runID: runID)).write(data, to: "brief.json", permissions: 0o600)
        }
        _ = try? await state.modifyRun(runID) { $0.noteBrief(snapshot.document) }
        emit(.brief(snapshot))
        emit(.changed)
    }

    private func received(_ result: Result<Data, any Error>, prKey: String, runID: String) async {
        guard let session = sessions[prKey], session.runID == runID else { return }
        // Read as the saved copy will be: triage choices are matched against that copy when posting.
        let snapshot = Self.snapshot(result.map { session.redactor.redact($0) }, runID: runID, prKey: prKey)
        sessions[prKey]?.findings = snapshot
        sessions[prKey]?.restoredStatus = nil
        // Kept as it arrives, headless or not: a crash before the run ends mustn't leave findings only in the worktree,
        // which the next review of the pull request replaces.
        await save(prKey: prKey)
        // A headless run is judged when it exits; the file may still be rewritten until then.
        guard session.mode == .interactive else { return }
        if snapshot.document != nil {
            // New findings are waiting again, including after an earlier set was posted or closed.
            let document = snapshot.document
            _ = try? await state.modifyRun(runID) {
                $0.status = .findingsReady
                $0.closedAs = nil
                if let document { $0.summarize(document) }
            }
            await announce(prKey: prKey, event: PatrolEvent(.findingsReady, summary: "Findings are ready"))
        }
        emit(.findings(snapshot))
        emit(.changed)
        if snapshot.document != nil { await findingsHandler?(snapshot) }
    }

    /// Tells the PR's activity that something happened. A PR counts as reviewed only once its findings
    /// are posted or closed (`StateStore.markReviewed`), not when they appear.
    private func announce(prKey: String, event: PatrolEvent) async {
        try? await state.add([event], prKey: prKey, at: dependencies.now())
        emit(.event(prKey: prKey, event))
    }

    /// Copies the worktree's `.prpatrol/` into the run's folder.
    private func save(prKey: String) async {
        guard let session = sessions[prKey], let worktree = session.worktree,
              let ref = try? await state.pr(prKey)?.ref
        else { return }
        try? RunArtifacts(dependencies.paths.runDirectory(for: ref, runID: session.runID))
            .capture(worktree: worktree, redactor: session.redactor)
    }

    // MARK: Headless runs

    private func acquireSlot(_ runID: String) async -> Bool {
        if slotsInUse < slotLimit, waiting.isEmpty {
            slotsInUse += 1
            return true
        }
        // A run the user starts goes ahead of waiting automatic ones, and one that is running is never stopped for it.
        let priority = sessions.values.first { $0.runID == runID }?.trigger.priority ?? RunTrigger.manual.priority
        return await withCheckedContinuation {
            let index = waiting.firstIndex { $0.priority > priority } ?? waiting.endIndex
            waiting.insert((runID, priority, $0), at: index)
            emit(.changed)
        }
    }

    private func admitWaiting() {
        while slotsInUse < slotLimit, !waiting.isEmpty {
            slotsInUse += 1
            waiting.removeFirst().resume.resume(returning: true)
        }
    }

    private func releaseSlot() {
        slotsInUse -= 1
        admitWaiting()
        emit(.changed)
    }

    private func runHeadless(_ launch: Launch, prKey: String, runID: String) async {
        guard sessions[prKey]?.cancelled == false, await acquireSlot(runID) else {
            await finish(prKey: prKey, status: .cancelled)
            return
        }
        var holdsSlot = true
        defer { if holdsSlot { releaseSlot() } }
        guard sessions[prKey]?.cancelled == false else {
            await finish(prKey: prKey, status: .cancelled)
            return
        }
        let redactor = sessions[prKey]?.redactor ?? Redactor()
        var outcome = HeadlessOutcome()
        outcome.sessionID = launch.sessionID
        do {
            let transcript = try TranscriptWriter(launch.artifacts.stream, redactor: redactor)
            let errors = try TranscriptWriter(launch.artifacts.errorOutput, redactor: redactor)
            let (lines, continuation) = AsyncStream.makeStream(of: Data.self)
            let splitter = LineSplitter { continuation.yield($0) }
            let tail = Tail()
            let process = try SystemProcessRunner().spawn(launch.spec, journaled: true) { stream, data in
                if stream == .output {
                    transcript.append(data)
                    splitter.append(data)
                } else {
                    errors.append(data)
                    tail.append(data)
                }
            }
            sessions[prKey]?.process = process
            if (try? await state.modifyRun(runID, { $0.status = .running })) != nil {
                emit(.changed)
            }
            // Cancelled while the record was being written.
            if sessions[prKey]?.cancelled == true { process.terminate() }
            let timer = Task {
                try await Task.sleep(for: launch.timeout)
                self.timeOut(prKey)
            }
            let waiter = Task {
                let status = await process.wait()
                splitter.finish()
                continuation.finish()
                return status
            }
            var recorded = (session: outcome.sessionID, model: outcome.modelReported)
            for await line in lines {
                if let text = launch.adapter.consume(line, into: &outcome) {
                    emit(.output(runID: runID, text: redactor.redact(text)))
                }
                // Kept once the stream gives them, not only when the run ends, so that a crash leaves a run that can
                // be continued by its session.
                if (outcome.sessionID, outcome.modelReported) != recorded {
                    recorded = (outcome.sessionID, outcome.modelReported)
                    let (sessionID, model) = recorded
                    _ = try? await state.modifyRun(runID) {
                        $0.sessionId = sessionID ?? $0.sessionId
                        $0.modelReported = model ?? $0.modelReported
                    }
                }
            }
            let status = await waiter.value
            timer.cancel()
            // Given back now that the agent has gone: what follows can include posting, and a
            // queued review shouldn't wait on that.
            holdsSlot = false
            releaseSlot()
            transcript.close()
            errors.close()
            await conclude(launch, prKey: prKey, runID: runID, outcome: outcome, status: status, errorOutput: tail.text)
        } catch {
            await finish(prKey: prKey, status: .failed, error: error.localizedDescription)
        }
    }

    private func timeOut(_ prKey: String) {
        sessions[prKey]?.timedOut = true
        sessions[prKey]?.process?.terminate()
    }

    private func conclude(
        _ launch: Launch, prKey: String, runID: String, outcome: HeadlessOutcome, status: Int32, errorOutput: String
    ) async {
        guard let session = sessions[prKey], let worktree = session.worktree else { return }
        await session.monitor?.check()
        await session.briefMonitor?.check()
        if let monitor = session.briefMonitor, sessions[prKey]?.brief == nil, let message = outcome.finalMessage,
           let block = FindingsParser.fencedBlock(in: message, tag: BriefParser.fenceTag) {
            try? SafeDirectory(worktree).write(Data(block.utf8), to: RunArtifacts.briefPath)
            await monitor.check()
        }
        if sessions[prKey]?.findings == nil, let message = outcome.finalMessage,
           let block = FindingsParser.fencedBlock(in: message) {
            try? SafeDirectory(worktree).write(Data(block.utf8), to: RunArtifacts.findingsPath)
            await session.monitor?.check()
        }
        let findings = sessions[prKey]?.findings
        let result: RunStatus
        var reason: String?
        if session.cancelled || sessions[prKey]?.cancelled == true {
            result = .cancelled
        } else if sessions[prKey]?.timedOut == true {
            result = .failed
            reason = "Timed out after \(launch.timeout.components.seconds / 60) minutes."
        } else if findings?.document != nil {
            result = .findingsReady
        } else {
            result = .failed
            let said = [outcome.errorMessage, errorOutput.isEmpty ? nil : String(errorOutput.suffix(600))]
                .compactMap { $0 }.joined(separator: "\n")
            reason = launch.adapter.explain(errorOutput: said)
                ?? findings?.problem
                ?? (said.isEmpty ? "The agent exited with status \(status) without writing findings." : said)
        }
        await finish(
            prKey: prKey, status: result, error: reason.map(session.redactor.redact), exitCode: status,
            sessionID: outcome.sessionID, modelReported: outcome.modelReported
        )
    }

    // MARK: Ending

    /// The app calls this when a hosted terminal session has exited.
    public func terminalEnded(runID: String, exitStatus: Int32?) async {
        guard let session = sessions.values.first(where: { $0.runID == runID }) else { return }
        if session.kind.isOnBranch {
            let held = sessions.values.filter { $0.runID == runID }.map(\.prKey)
            try? await state.endBranchSession(runID, at: dependencies.now(), exitStatus: exitStatus.map(Int.init))
            release(runID)
            // The agent's answers to the threads, written as the session's last step, wait for the user's click.
            if let ended = try? await state.branchSession(runID), ended.kind == .fix || ended.kind == .fixStack {
                let result = await PostFixAnswers.sweep(session: ended, state: state, paths: dependencies.paths, at: dependencies.now())
                emit(.answers(runID: runID, prKey: ended.prKey, notice: PostFixAnswers.notice(result)))
            }
            for key in held { await cleanUpIfClosed(key) }
            emit(.changed)
            return
        }
        // A Review Stack session ends for every pull request it holds, the one it ran in last.
        for held in sessions.values where held.group == runID && held.runID != runID {
            await endAttended(prKey: held.prKey, exitStatus: exitStatus)
        }
        await endAttended(prKey: session.prKey, exitStatus: exitStatus)
    }

    /// Judges a review whose terminal has gone, as its findings and the way it ended say.
    private func endAttended(prKey: String, exitStatus: Int32?) async {
        guard let session = sessions[prKey] else { return }
        let runID = session.runID
        await session.monitor?.check()
        await session.briefMonitor?.check()
        let run = try? await state.run(runID)
        var status: RunStatus
        var reason: String?
        if run?.status == .posted {
            status = .posted
        } else if let restored = sessions[prKey]?.restoredStatus {
            status = restored
            reason = run?.beforeResume?.error
        } else if sessions[prKey]?.findings?.document != nil {
            status = .findingsReady
        } else if sessions[prKey]?.cancelled == true {
            status = .cancelled
        } else if let exitStatus, exitStatus != 0 {
            status = .failed
            reason = exitStatus == 126
                ? "The session couldn't enter its worktree."
                : "The agent exited with status \(exitStatus) without writing findings."
        } else {
            status = .finished
        }
        await finish(prKey: prKey, status: status, error: reason, exitCode: exitStatus)
    }

    private func finish(
        prKey: String, status: RunStatus, error: String? = nil, exitCode: Int32? = nil,
        sessionID: String? = nil, modelReported: String? = nil
    ) async {
        guard let session = sessions[prKey] else { return }
        await session.monitor?.stop()
        await session.briefMonitor?.stop()
        await save(prKey: prKey)
        let pr = try? await state.pr(prKey)
        let endedAt = dependencies.now()
        let document = sessions[prKey]?.findings?.document
        // A run that came back with nothing to say has nothing waiting for anyone.
        // Claims not found and questions for the author on someone else's are something to say.
        // Ones already in the user's reviews, as the last poll saw them, aren't: the posting would leave them out.
        var briefEntries = false
        if let pr, !pr.isMine, let brief = sessions[prKey]?.brief?.document {
            let viewer = (try? await state.repo(pr.repoKey))?.viewerLogin
            let posted = BriefPosting.posted(in: (pr.detail?.reviews ?? []).filter { review in
                viewer.map { review.author.caseInsensitiveCompare($0) == .orderedSame } ?? false
            }.map(\.body))
            briefEntries = BriefPosting.entries(brief).contains { !posted.contains($0.fingerprint) }
        }
        let nothingToSay = status == .findingsReady && document?.findings.isEmpty == true && document?.resolutions.isEmpty == true
            && !briefEntries
        let updated = try? await state.modifyRun(session.runID) { run in
            if run.closedAs != nil {
                // Dealt with while the session was still open; the session ending doesn't reopen it.
                // One continued after it was dealt with goes back to how it stood.
                if run.status.isActive { run.status = run.beforeResume?.status ?? status }
            } else {
                // Posted since the latest findings arrived, which any ending but a failure leaves true.
                run.status = run.status == .posted && status != .failed ? .posted : status
            }
            if let document { run.summarize(document) }
            run.error = error
            run.endedAt = endedAt
            run.sessionId = sessionID ?? run.sessionId
            run.modelReported = modelReported ?? run.modelReported
        }
        if let run = updated {
            if let ref = pr?.ref {
                let artifacts = RunArtifacts(dependencies.paths.runDirectory(for: ref, runID: run.id))
                artifacts.removeSandboxTemp()
                if var meta = artifacts.meta {
                    meta.endedAt = run.endedAt
                    meta.exitCode = exitCode
                    meta.sessionId = run.sessionId
                    meta.modelReported = run.modelReported
                    try? artifacts.write(meta, to: "meta.json")
                }
            }
        }
        if let run = updated, let pr {
            let brief = sessions[prKey]?.brief?.document
            try? await SplitProposals.runEnded(run, pr: pr, brief: brief, state: state, paths: dependencies.paths, at: endedAt)
            // The counters and concessions in its findings wait in Ready to Post; one made already isn't made again.
            _ = try? await AnswerPlanner.sweep(runID: run.id, state: state, paths: dependencies.paths, at: endedAt)
        }
        if nothingToSay, updated?.closedAs == nil {
            _ = try? await state.markReviewed(runID: session.runID, closedAs: .noFindings, status: .finished)
            if let head = updated?.headSha, let pr = try? await state.pr(session.prKey) {
                try? await dependencies.mirrors.pinReviewed(pr.ref, sha: head)
            }
        }
        if session.mode == .headless {
            if status == .findingsReady {
                await announce(prKey: prKey, event: PatrolEvent(.reviewFinished, summary: nothingToSay ? "The review finished with no findings" : "The review finished"))
            } else if status == .failed {
                let event = PatrolEvent(.reviewFailed, summary: "The review failed")
                try? await state.add([event], prKey: prKey, at: dependencies.now())
                emit(.event(prKey: prKey, event))
            }
        }
        let findings = sessions[prKey]?.findings
        sessions[prKey] = nil
        await cleanUpIfClosed(prKey)
        if let findings, session.mode == .headless {
            emit(.findings(findings))
        }
        emit(.changed)
        if session.mode == .headless, status == .findingsReady, !nothingToSay, let findings {
            await findingsHandler?(findings)
        }
    }

    /// Cleanup that waited for the PR's session to end. A fix worktree goes only if nothing in it would be lost.
    private func cleanUpIfClosed(_ prKey: String) async {
        guard let pr = try? await state.pr(prKey), pr.state != .open else { return }
        _ = try? await dependencies.worktrees.remove(pr.ref)
        _ = try? await dependencies.worktrees.removeFix(pr.ref, headSha: pr.headSha, branch: pr.headRef, onlyIfSettled: true)
    }

    /// Stops a headless run. Terminal sessions are ended by their host, which then reports in.
    @discardableResult
    public func cancel(runID: String, grace: Duration = .seconds(10)) -> Task<Void, Never>? {
        // A member of a Review Stack session is cancelled with the whole session.
        let runID = sessions.values.first { $0.runID == runID }?.group ?? runID
        guard let session = sessions.values.first(where: { $0.runID == runID && $0.heldBy == nil }) else { return nil }
        for (key, held) in sessions where held.runID == runID || held.group == runID { sessions[key]?.cancelled = true }
        if let index = waiting.firstIndex(where: { $0.runID == runID }) {
            waiting.remove(at: index).resume.resume(returning: false)
            emit(.changed)
        }
        return session.process?.terminate(grace: grace)
    }

    /// Deletes a run that isn't going: its record and folder, as `StateStore.deleteRun` and
    /// `AppPaths.removeRunDirectory` do. The newest run's files are in the worktree too, so that goes as well.
    public func delete(runID: String) async throws {
        guard let run = try await state.run(runID) else { return }
        let ref = try await state.pr(run.prKey)?.ref
        let isNewest = try await state.runs(prKey: run.prKey).first?.id == runID
        // Asked after the last suspension before anything goes, so a run continued meanwhile keeps its files.
        guard !sessions.values.contains(where: { $0.runID == runID }) else {
            throw RunError("That run is still going. End it before deleting it.")
        }
        if let ref { try dependencies.paths.removeRunDirectory(for: ref, runID: runID) }
        try await state.deleteRun(runID)
        emit(.changed)
        guard let ref, isNewest else { return }
        let prKey = run.prKey
        do {
            try await dependencies.worktrees.remove(ref, keepingRefs: true, unless: { await self.busyPRs().contains(prKey) })
        } catch {
            throw RunError("The run is deleted, but its worktree couldn't be removed: \(error.localizedDescription)")
        }
    }

    /// For quitting: cancels every run and ends the headless processes.
    /// - Returns: One task per process, finishing once its whole group has gone.
    @discardableResult
    public func cancelAll(grace: Duration = .seconds(10)) -> [Task<Void, Never>] {
        sessions.values.map(\.runID).compactMap { cancel(runID: $0, grace: grace) }
    }
}

private final class LineSplitter: @unchecked Sendable {
    // Guards `pending`.
    private let lock = NSLock()
    private var pending = Data()
    private let onLine: @Sendable (Data) -> Void

    init(onLine: @escaping @Sendable (Data) -> Void) {
        self.onLine = onLine
    }

    func append(_ data: Data) {
        lock.withLock {
            pending.append(data)
            while let newline = pending.firstIndex(of: 0x0a) {
                let line = pending[pending.startIndex..<newline]
                if !line.isEmpty { onLine(Data(line)) }
                pending = Data(pending[pending.index(after: newline)...])
            }
        }
    }

    func finish() {
        lock.withLock {
            if !pending.isEmpty { onLine(pending) }
            pending = Data()
        }
    }
}

/// The last few kilobytes of a stream.
private final class Tail: @unchecked Sendable {
    // Guards `data`.
    private let lock = NSLock()
    private var data = Data()

    func append(_ more: Data) {
        lock.withLock { data = Data((data + more).suffix(4000)) }
    }

    var text: String {
        lock.withLock { String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}
