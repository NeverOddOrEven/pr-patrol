import Foundation
import Testing
@testable import PRPatrolCore

private struct FixedTokens: TokenProviding {
    static let value = "ghp_FAKEFAKEFAKEFAKEFAKE1234567890"
    func token(for host: GitHubHost) -> String { Self.value }
    func invalidate(host: String) {}
}

private actor Received {
    var snapshots: [FindingsSnapshot] = []
    func add(_ snapshot: FindingsSnapshot) { snapshots.append(snapshot) }
}

/// Holds back whoever waits at it until it is opened.
private actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

let fakeAgent = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../Fixtures/fake-agent.sh")
    .standardizedFileURL.path

/// A coordinator over a fake remote, a mock GitHub and the fake agent.
struct RunWorld {
    let remote: FakeRemote
    let github = MockGitHub()
    let state: StateStore
    let config: ConfigStore
    let coordinator: RunCoordinator
    fileprivate let received = Received()

    init(prs: [Int] = [1], baseFiles: [String: String] = [:]) async throws {
        remote = try await FakeRemote()
        try await remote.write(["a.txt": "one\n"].merging(baseFiles) { _, new in new })
        try await remote.commit("base")
        var heads: [Int: String] = [:]
        for number in prs {
            heads[number] = try await remote.openPR(number, files: ["a.txt": "changed \(number)\n"])
        }
        state = try StateStore()
        config = ConfigStore(paths: remote.paths)
        try await config.start()
        let name = remote.repo.fullName
        try await config.update {
            $0.repositories = [RepositoryConfig(name: name)]
            $0.agents.defaultAgent = .claude
            $0.agents.claude.binary = fakeAgent
        }
        try HarnessStore(paths: remote.paths).seed()
        for number in prs {
            let ref = PRRef(repo: remote.repo, number: number)
            let summary = PullRequestSummary(number: number, title: "t", author: "other", headOid: heads[number]!, baseRefName: "main")
            try await state.save(PRRecord(ref: ref, summary: summary, eligibility: Eligibility(isMine: false, exclusion: nil)))
        }
        let shell = LoginShell(shell: "/usr/bin/false", fallback: [
            "PATH": "/usr/bin:/bin", "GH_TOKEN": "x", "LEAKY": FixedTokens.value, "KEEP": "yes",
        ])
        coordinator = RunCoordinator(.init(
            paths: remote.paths, state: state, config: config, clients: MockClients(mock: github),
            tokens: FixedTokens(), shell: shell, mirrors: remote.mirrors, worktrees: remote.worktrees,
            discovery: AgentDiscovery(shell: shell)
        ))
        await coordinator.onFindings { [received] in await received.add($0) }
    }

    func key(_ number: Int = 1) -> String { PRRef(repo: remote.repo, number: number).key }

    /// Another coordinator over the same home, state and remote, as after PR Patrol quits or crashes and starts again.
    func restarted() -> RunCoordinator {
        let shell = LoginShell(shell: "/usr/bin/false", fallback: ["PATH": "/usr/bin:/bin"])
        return RunCoordinator(.init(
            paths: remote.paths, state: state, config: config, clients: MockClients(mock: github),
            tokens: FixedTokens(), shell: shell, mirrors: remote.mirrors, worktrees: remote.worktrees,
            discovery: AgentDiscovery(shell: shell)
        ))
    }

    func fake(_ mode: String) async throws {
        try await config.update { $0.agents.claude.extraArgs = ["--fake=\(mode)"] }
    }

    func headless(_ number: Int = 1) async throws -> String {
        try await coordinator.start(RunRequest(prKey: key(number), overrides: SettingsOverride(mode: .headless), attended: false)).runID
    }

    func wait(_ runID: String, until done: @Sendable (RunRecord) -> Bool = { $0.endedAt != nil }) async throws -> RunRecord {
        for _ in 0..<400 {
            if let run = try await state.run(runID), done(run) { return run }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw RunError("Timed out waiting for the run: \(String(describing: try await state.run(runID)))")
    }

    func idle() async throws {
        for _ in 0..<400 {
            if await coordinator.openSessions().isEmpty { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw RunError("Sessions didn't end.")
    }

    func directory(_ runID: String, number: Int = 1) -> URL {
        remote.paths.runDirectory(for: PRRef(repo: remote.repo, number: number), runID: runID)
    }

    var snapshots: [FindingsSnapshot] {
        get async { await received.snapshots }
    }
}

private func contents(_ url: URL) -> String {
    (try? String(contentsOf: url, encoding: .utf8)) ?? ""
}

@Suite(.serialized) struct RunCoordinatorTests {
    @Test func aHeadlessRunProducesFindingsAndAFullRecord() async throws {
        let world = try await RunWorld()
        let id = try await world.headless()
        let run = try await world.wait(id)
        try await world.idle()
        #expect(run.status == .findingsReady, "\(run.error ?? "")")
        #expect(run.modelReported == "fake-model")
        #expect(UUID(uuidString: run.sessionId ?? "") != nil)

        let directory = world.directory(id)
        for file in ["prompt.md", "context/pr.json", "context/diff.patch", "context/threads.json", "context/files.txt",
                     "findings.json", "agent.jsonl", "meta.json"] {
            #expect(FileManager.default.fileExists(atPath: directory.appending(path: file).path), "\(file)")
        }
        let meta = try #require(RunArtifacts(directory).meta)
        #expect(meta.exitCode == 0)
        #expect(meta.binaryVersion == "fake-agent 1.0")
        #expect(meta.harnessSha256.count == 64)
        #expect(meta.headSha == run.headSha)

        // What the run was given is kept with it.
        let artifacts = RunArtifacts(directory)
        let launch = try #require(artifacts.launch)
        #expect(launch.executable == fakeAgent)
        #expect(launch.arguments.first == PromptRenderer.initialPrompt)
        #expect(launch.arguments.contains("-p"))
        #expect(launch.mode == .headless)
        let instructions = try #require(artifacts.instructions)
        #expect(instructions.analysis.headSha == run.headSha)

        let arguments = contents(directory.appending(path: "agent-files/fake-args.txt"))
        #expect(arguments.hasPrefix("Read .prpatrol/prompt.md and follow it exactly.\n-p\n"))
        let environment = contents(directory.appending(path: "agent-files/fake-env.txt"))
        #expect(environment.contains("KEEP=yes"))
        #expect(!environment.contains("GH_TOKEN"))
        #expect(!environment.contains("LEAKY"))

        // Findings waiting aren't a review: that takes posting them or closing the run.
        let pr = try #require(try await world.state.pr(world.key()))
        #expect(pr.lastReviewedSha == nil)
        #expect(pr.lastReviewedFingerprint == nil)
        #expect(run.fingerprint != nil)
        let overview = try #require(try await world.state.overviews().first)
        #expect(overview.pendingRun?.id == id)
        #expect(PRChip.of(overview) == .findingsReady)
        #expect(try await world.state.events(prKey: world.key()).map(\.type) == [.reviewFinished])
        #expect(await world.snapshots.count == 1)
        #expect(await world.coordinator.findings(runID: id)?.document?.findings.first?.id == "F1")
    }

    @Test func aHeadlessRunWithNothingToSayCountsAsReviewedWithoutAClick() async throws {
        let world = try await RunWorld()
        try await world.fake("clean")
        let id = try await world.headless()
        let run = try await world.wait(id)
        try await world.idle()
        let closed = try #require(try await world.state.run(id))
        #expect(closed.status == .finished, "\(run.error ?? "")")
        #expect(closed.closedAs == .noFindings)
        let pr = try #require(try await world.state.pr(world.key()))
        #expect(pr.lastReviewedSha == closed.headSha)
        #expect(pr.lastReviewedFingerprint == closed.fingerprint)
        let overview = try #require(try await world.state.overviews().first)
        #expect(overview.pendingRun == nil)
        #expect(PRChip.of(overview) == .reviewedWithoutFindings(sha: shortSHA(closed.headSha)))
        #expect(try await world.state.events(prKey: world.key()).map(\.type) == [.reviewFinished])
        // Nothing waiting means nothing to post for the app to offer.
        #expect(await world.snapshots.isEmpty)
    }

    @Test func aLaterFailedRunDoesNotHideFindingsStillWaiting() async throws {
        let world = try await RunWorld()
        let first = try await world.headless()
        _ = try await world.wait(first)
        try await world.idle()
        try await world.fake("error")
        let second = try await world.headless()
        let failed = try await world.wait(second)
        try await world.idle()
        #expect(failed.status == .failed)
        let overview = try #require(try await world.state.overviews().first)
        #expect(overview.latestRun?.id == second)
        #expect(overview.pendingRun?.id == first)
        #expect(PRChip.of(overview) == .findingsReady)
        #expect(overview.pr.lastReviewedSha == nil)
    }

    @Test func theLaunchRecordNeverCarriesATokenOrTheEnvironment() async throws {
        let world = try await RunWorld()
        try await world.config.update { $0.agents.claude.extraArgs = ["--fake=ok", "--note=\(FixedTokens.value)"] }
        let id = try await world.headless()
        _ = try await world.wait(id)
        try await world.idle()
        let text = contents(world.directory(id).appending(path: "launch.json"))
        #expect(text.contains("--note="))
        #expect(!text.contains(FixedTokens.value))
        #expect(!text.contains("LEAKY"))
        #expect(!contents(world.directory(id).appending(path: "instructions.json")).contains(FixedTokens.value))
    }

    @Test func reviewingAgainKeepsWhatTheRunUsed() async throws {
        let world = try await RunWorld()
        let id = try await world.coordinator.start(RunRequest(
            prKey: world.key(), overrides: SettingsOverride(mode: .headless, postMode: .triage), attended: false
        )).runID
        let run = try await world.wait(id)
        try await world.idle()
        let again = RunRequest(repeating: run)
        #expect(again.overrides.postMode == .triage)
        #expect(again.overrides.mode == .headless)
        #expect(again.overrides.agent == .claude)
        #expect(again.harnessID == run.harnessId)
        #expect(run.overrides?.postMode == .triage)
    }

    @Test func fallsBackToTheFencedBlock() async throws {
        let world = try await RunWorld()
        try await world.fake("fallback")
        let id = try await world.headless()
        let run = try await world.wait(id)
        #expect(run.status == .findingsReady, "\(run.error ?? "")")
    }

    @Test func aReviewWritesABriefThatIsKeptAndSummedUp() async throws {
        let world = try await RunWorld()
        let id = try await world.headless()
        let run = try await world.wait(id)
        try await world.idle()
        #expect(run.status == .findingsReady, "\(run.error ?? "")")
        #expect(run.brief == true && run.briefState == .valid)
        #expect(run.claimsNotFound == 1 && run.claimsPartial == 0 && run.splitProposed == false)
        let directory = world.directory(id)
        #expect(contents(directory.appending(path: "prompt.md")).contains("## Change Brief"))
        #expect(contents(directory.appending(path: "context/commits.json")).contains("PR 1"))
        #expect(RunArtifacts(directory).briefData != nil)
        let snapshot = try #require(await world.coordinator.brief(runID: id))
        #expect(snapshot.document?.notFound.map(\.claim) == ["Adds tests"])
    }

    @Test func aBriefSwitchedOffIsNeitherAskedForNorWatched() async throws {
        let world = try await RunWorld()
        let request = RunRequest(prKey: world.key(), overrides: SettingsOverride(mode: .headless), brief: false, attended: false)
        let id = try await world.coordinator.start(request).runID
        let run = try await world.wait(id)
        try await world.idle()
        #expect(run.status == .findingsReady, "\(run.error ?? "")")
        #expect(run.brief == false && run.briefState == nil)
        #expect(!contents(world.directory(id).appending(path: "prompt.md")).contains("Change Brief"))
        #expect(await world.coordinator.brief(runID: id) == nil)
    }

    @Test func aRecheckWritesNoBriefEvenWhenOneIsChosen() async throws {
        let world = try await RunWorld()
        let request = RunRequest(
            prKey: world.key(), harnessID: HarnessTemplate.recheckID, overrides: SettingsOverride(mode: .headless), brief: true, attended: false
        )
        let id = try await world.coordinator.start(request).runID
        let run = try await world.wait(id)
        try await world.idle()
        #expect(run.brief == false)
        #expect(!contents(world.directory(id).appending(path: "prompt.md")).contains("Change Brief"))
    }

    @Test func aHeadlessBriefCanComeInTheFinalMessage() async throws {
        let world = try await RunWorld()
        try await world.fake("fallback")
        let id = try await world.headless()
        let run = try await world.wait(id)
        try await world.idle()
        #expect(run.status == .findingsReady, "\(run.error ?? "")")
        #expect(run.briefState == .valid && run.claimsNotFound == 1)
        #expect(RunArtifacts(world.directory(id)).briefData != nil)
    }

    @Test func aRunWithNoFindingsButAClaimNotFoundWaitsToBePosted() async throws {
        let world = try await RunWorld()
        try await world.fake("briefonly")
        let id = try await world.headless()
        _ = try await world.wait(id)
        try await world.idle()
        let run = try #require(try await world.state.run(id))
        #expect(run.status == .findingsReady && run.closedAs == nil)
        #expect(try await world.state.pr(world.key())?.lastReviewedSha == nil)
    }

    @Test func aBadBriefNeverHoldsUpTheFindings() async throws {
        let world = try await RunWorld()
        try await world.fake("badbrief")
        let id = try await world.headless()
        let run = try await world.wait(id)
        try await world.idle()
        #expect(run.status == .findingsReady, "\(run.error ?? "")")
        #expect(run.briefState == .invalid && run.claimsNotFound == nil)
        let snapshot = try #require(await world.coordinator.brief(runID: id))
        #expect(snapshot.document == nil)
        #expect(snapshot.problem?.contains("missing \"claims\"") == true, "\(snapshot.problem ?? "nil")")
    }

    @Test(arguments: [("none", "without writing findings"), ("invalid", "missing \"summary\""), ("error", "The model is unavailable.")])
    func failuresSayWhy(mode: String, reason: String) async throws {
        let world = try await RunWorld()
        try await world.fake(mode)
        let id = try await world.headless()
        let run = try await world.wait(id)
        try await world.idle()
        #expect(run.status == .failed)
        #expect(run.error?.contains(reason) == true, "\(run.error ?? "nil")")
        #expect(try await world.state.events(prKey: world.key()).map(\.type) == [.reviewFailed])
        #expect(await world.snapshots.isEmpty)
        #expect(try await world.state.pr(world.key())?.lastReviewedSha == nil)
    }

    @Test func oneSessionPerPRAndAQueueForTheRest() async throws {
        let world = try await RunWorld(prs: [1, 2])
        try await world.fake("slow")
        try await world.config.update { $0.review.maxConcurrent = 1 }
        let first = try await world.headless(1)
        _ = try await world.wait(first) { $0.status == .running }
        let error = await #expect(throws: RunError.self) { try await world.headless(1) }
        #expect(error?.activeRunID == first)

        let second = try await world.headless(2)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await world.state.run(second)?.status == .queued)

        await world.coordinator.cancel(runID: first)
        #expect(try await world.wait(first).status == .cancelled)
        _ = try await world.wait(second) { $0.status == .running }
        await world.coordinator.cancelAll()
        #expect(try await world.wait(second).status == .cancelled)
        try await world.idle()
    }

    // The Autopilot entry says a review can't start for want of a place, so it has to count the user's own runs too.
    @Test func aRunTheUserStartsHoldsAPlaceAndAWaitingOneDoesNot() async throws {
        let world = try await RunWorld(prs: [1, 2])
        try await world.fake("slow")
        try await world.config.update { $0.review.maxConcurrent = 1 }
        #expect(await world.coordinator.placesInUse() == 0)
        let first = try await world.headless(1)
        _ = try await world.wait(first) { $0.status == .running }
        #expect(await world.coordinator.placesInUse() == 1)

        let second = try await world.headless(2)
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await world.state.run(second)?.status == .queued)
        #expect(await world.coordinator.placesInUse() == 1)
        #expect(await world.coordinator.queue().map(\.runID) == [second])

        await world.coordinator.cancelAll()
        _ = try await world.wait(first)
        _ = try await world.wait(second)
        try await world.idle()
        #expect(await world.coordinator.placesInUse() == 0)
    }

    @Test func aFinishedRunGivesUpItsSlotBeforeItsFindingsAreDealtWith() async throws {
        let world = try await RunWorld(prs: [1, 2])
        try await world.config.update { $0.review.maxConcurrent = 1 }
        // Stands in for posting that takes its time.
        let gate = Gate()
        await world.coordinator.onFindings { _ in await gate.pass() }
        let first = try await world.headless(1)
        let second = try await world.headless(2)
        #expect(try await world.wait(first).status == .findingsReady)
        #expect(try await world.wait(second).status == .findingsReady)
        await gate.open()
        try await world.idle()
    }

    @Test func aFailedStartIsRecordedAndFreesThePR() async throws {
        let world = try await RunWorld()
        try await world.config.update { $0.agents.claude.binary = "/nonexistent/claude" }
        await #expect(throws: AgentError.self) { try await world.headless() }
        #expect(await world.coordinator.openSessions().isEmpty)
        let run = try #require(try await world.state.runs(prKey: world.key()).first)
        #expect(run.status == .failed)
        #expect(run.error?.contains("isn't an executable file") == true)
    }

    @Test func reviewUsesTheDefaultHarnessUnlessTheRepositoryChoosesOne() async throws {
        let world = try await RunWorld(prs: [1, 2])
        try await world.config.update { $0.review.defaultHarness = "recheck" }
        let first = try await world.wait(try await world.headless(1))
        #expect(first.harnessId == "recheck")
        try await world.config.update {
            $0.repositories[0].harnesses = ["deep-review"]
        }
        // The repository allows only deep-review, and follows a default it doesn't allow.
        await #expect(throws: RunError.self) { try await world.headless(2) }
        try await world.config.update { $0.repositories[0].defaultHarness = "deep-review" }
        let second = try await world.wait(try await world.headless(2))
        #expect(second.harnessId == "deep-review")
    }

    @Test func deletingARunRemovesItsRecordAndFilesButKeepsWhatWasPosted() async throws {
        let world = try await RunWorld()
        let first = try await world.wait(try await world.headless())
        // A run is recorded as ended a moment before its session lets go of the pull request.
        try await world.idle()
        let second = try await world.wait(try await world.headless())
        try await world.idle()
        let ref = PRRef(repo: world.remote.repo, number: 1)
        try await world.state.save([FindingRecord(
            runId: first.id, findingId: "P1", prKey: world.key(), fingerprint: "f", path: "a.txt",
            requestedLine: 1, severity: .low, category: "c", quote: "q", status: .posted
        )])

        try await world.coordinator.delete(runID: first.id)
        #expect(try await world.state.run(first.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: world.remote.paths.runDirectory(for: ref, runID: first.id).path))
        #expect(try await world.state.findings(runID: first.id).map(\.findingId) == ["P1"])
        // An older run's files aren't in the worktree, so it stays.
        #expect(FileManager.default.fileExists(atPath: world.remote.paths.worktree(for: ref).path))

        try await world.coordinator.delete(runID: second.id)
        #expect(try await world.state.runs(prKey: world.key()).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: world.remote.paths.worktree(for: ref).path))
        #expect(!FileManager.default.fileExists(atPath: world.remote.paths.runDirectory(for: ref, runID: second.id).deletingLastPathComponent().path))
    }

    @Test func aReviewTheUserStartsIsAlwaysInATerminal() async throws {
        let world = try await RunWorld(prs: [1, 2])
        try await world.config.update { $0.review.mode = .headless }
        guard case .terminal(let launch) = try await world.coordinator.start(RunRequest(prKey: world.key(), overrides: SettingsOverride(mode: .headless))) else {
            Issue.record("a review the user started ran in the background")
            return
        }
        #expect(try await world.state.run(launch.runID)?.mode == .interactive)
        await world.coordinator.terminalEnded(runID: launch.runID, exitStatus: 0)

        let id = try await world.headless(2)
        let headless = try await world.wait(id)
        try await world.idle()
        #expect(headless.mode == .headless)
        guard case .terminal(let again) = try await world.coordinator.start(RunRequest(repeating: headless)) else {
            Issue.record("reviewing a headless run again ran in the background")
            return
        }
        #expect(try await world.state.run(again.runID)?.mode == .interactive)
    }

    @Test func aRunThatIsStillGoingCantBeDeleted() async throws {
        let world = try await RunWorld()
        guard case .terminal = try await world.coordinator.start(RunRequest(prKey: world.key())) else {
            Issue.record("expected a terminal launch")
            return
        }
        let runID = try #require(await world.coordinator.openSessions().first?.runID)
        await #expect(throws: RunError.self) { try await world.coordinator.delete(runID: runID) }
        #expect(try await world.state.run(runID) != nil)
    }

    @Test func anInteractiveSessionReportsFindingsAsTheyLand() async throws {
        let world = try await RunWorld()
        guard case .terminal(let launch) = try await world.coordinator.start(RunRequest(prKey: world.key())) else {
            Issue.record("expected a terminal launch")
            return
        }
        #expect(await world.coordinator.openSessions().map(\.mode) == [.interactive])
        let command = launch.guardedCommand
        let result = try await SystemProcessRunner().run(ProcessSpec(
            executable: command.executable, arguments: command.arguments, environment: launch.environment,
            input: Data("steer\n".utf8)
        ))
        #expect(result.status == 0, "\(result.errorText)")
        #expect(result.outputText.contains("written"))
        let run = try await world.wait(launch.runID) { $0.status == .findingsReady }
        #expect(run.endedAt == nil)
        #expect(await world.snapshots.first?.document != nil)

        await world.coordinator.terminalEnded(runID: launch.runID, exitStatus: 0)
        #expect(try await world.state.run(launch.runID)?.status == .findingsReady)
        #expect(await world.coordinator.openSessions().isEmpty)
        #expect(try await world.state.events(prKey: world.key()).map(\.type) == [.findingsReady])
        #expect(try await world.state.pr(world.key())?.lastReviewedSha == nil)
    }

    @Test func aFinishedHeadlessRunContinuesInATerminal() async throws {
        let world = try await RunWorld()
        let id = try await world.headless()
        let first = try await world.wait(id)
        try await world.idle()
        // The PR moves on before the session is resumed.
        try await world.remote.run("checkout", "--quiet", "pr-1")
        try await world.remote.write(["a.txt": "newer\n"])
        try await world.remote.commit("newer")
        try await world.remote.publish(1)
        try await world.remote.run("checkout", "--quiet", "main")

        let launch = try await world.coordinator.resume(runID: id)
        #expect(launch.arguments.prefix(2) == ["--resume", first.sessionId ?? ""])
        #expect(try await world.remote.git.text(["rev-parse", "HEAD"], in: launch.directory) == first.headSha)
        #expect(contents(launch.directory.appending(path: "a.txt")) == "changed 1\n")
        #expect(FileManager.default.fileExists(atPath: launch.directory.appending(path: ".prpatrol/findings.json").path))
        // Findings already seen aren't announced again.
        try await Task.sleep(for: .milliseconds(500))
        #expect(await world.snapshots.count == 1)
        #expect(await world.coordinator.findings(runID: id)?.document != nil)

        // It is still the headless review it was, only with someone at it now.
        let resumed = try #require(try await world.state.run(id))
        #expect(resumed.status == .running)
        #expect(resumed.mode == .headless)
        #expect(resumed.isResumed)
        #expect(resumed.wasAttended)
        let overview = try #require(try await world.state.overviews().first)
        #expect(PRChip.of(overview, sessionOpen: true) == .sessionOpen)

        await world.coordinator.terminalEnded(runID: id, exitStatus: 0)
        let ended = try #require(try await world.state.run(id))
        #expect(ended.status == .findingsReady)
        #expect(RunRequest(repeating: ended).overrides.mode == .headless)
    }

    @Test func continuingARunThatWasDealtWithLeavesItAsItStood() async throws {
        let world = try await RunWorld()
        let id = try await world.headless()
        _ = try await world.wait(id)
        try await world.idle()
        try await world.state.modifyRun(id) { $0.status = .posted }
        try await world.state.markReviewed(runID: id, closedAs: .posted)

        _ = try await world.coordinator.resume(runID: id)
        #expect(try await world.state.run(id)?.status == .running)
        await world.coordinator.terminalEnded(runID: id, exitStatus: 0)
        let ended = try #require(try await world.state.run(id))
        #expect(ended.status == .posted)
        #expect(ended.closedAs == .posted)
    }

    @Test func quittingDuringAContinuedSessionLeavesTheRunAsItStood() async throws {
        let world = try await RunWorld(prs: [1, 2])
        let id = try await world.headless(1)
        _ = try await world.wait(id)
        try await world.idle()
        let posted = try #require(try await world.state.modifyRun(id) { $0.status = .posted })
        _ = try await world.coordinator.resume(runID: id)
        try await world.fake("slow")
        let interrupted = try await world.headless(2)
        _ = try await world.wait(interrupted) { $0.status == .running }

        // What the next launch does.
        try await world.state.failInterruptedRuns(at: Date())
        let run = try #require(try await world.state.run(id))
        #expect(run.status == .posted)
        #expect(run.endedAt == posted.endedAt)
        #expect(run.error == nil)
        #expect(run.mode == .headless)
        let other = try #require(try await world.state.run(interrupted))
        #expect(other.status == .interrupted)
        #expect(other.error == "PR Patrol quit during this run.")

        await world.coordinator.terminalEnded(runID: id, exitStatus: 0)
        await world.coordinator.cancelAll()
        try await world.idle()
    }

    @Test func aCrashDuringAHeadlessRunKeepsItsFindingsAndSessionAndCountsAsInterrupted() async throws {
        let world = try await RunWorld()
        try await world.fake("lingers")
        let id = try await world.headless()
        let saved = world.directory(id).appending(path: "findings.json")
        // The agent has written its findings and is still going.
        for _ in 0..<400 where !FileManager.default.fileExists(atPath: saved.path) { try await Task.sleep(for: .milliseconds(25)) }
        #expect(FileManager.default.fileExists(atPath: saved.path), "kept as it arrived, not only when the run ends")
        #expect(try await world.state.run(id)?.status == .running)
        #expect(UUID(uuidString: try await world.state.run(id)?.sessionId ?? "") != nil)

        // What the next launch does, with everything in memory gone.
        try await world.state.failInterruptedRuns(at: Date())
        let run = try #require(try await world.state.run(id))
        #expect(run.status == .interrupted)
        #expect(run.status != .failed)
        #expect(!run.status.isActive)
        let snapshot = try #require(await world.restarted().findings(runID: id))
        #expect(snapshot.document?.findings.count == 1)

        await world.coordinator.cancelAll()
        try await world.idle()
    }

    @Test func theTerminalCommandRefusesToStartElsewhere() async throws {
        let launch = TerminalLaunch(
            runID: "r", prKey: "p", executable: "/bin/pwd", arguments: [], environment: [:],
            directory: URL(filePath: "/nonexistent-dir"), transcript: URL(filePath: "/dev/null"), redactor: Redactor()
        )
        let command = launch.guardedCommand
        let result = try await SystemProcessRunner().run(ProcessSpec(executable: command.executable, arguments: command.arguments))
        #expect(result.status == 126)
        #expect(result.outputText.isEmpty)
    }
}
