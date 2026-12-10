import Foundation
import PRPatrolCore

let usage = """
usage: CrashProbe <command> --home <path> [options]

Kills a real process at a chosen step and reports what a fresh one finds, using the same library the app does and a
private home. Writes to GitHub: use only a repository whose name ends in `-sandbox`.

  setup   --repo owner/x-sandbox --agent <fake-agent.sh>   make the home, configure it, poll the repository

Any command takes --other LOGIN: the sandbox has one account, so a comment in a PR Patrol thread that carries no PR Patrol
marker (one typed by hand, by that account) is read as written by LOGIN, to stand in for the author's reply. Nothing is
told to GitHub; it is a simulation of a second account, and only for the commands of this process.

  poll    --repo owner/x-sandbox                            poll again (reads back what was posted)
  run     --pr N [--fake mode] [--post-mode mode] [--die findings]
                                                            start a headless review with the fake agent; --die kills
                                                            this process once findings.json is in the worktree
  post    --run ID [--die point]                            post a run's findings. point is one of before-review,
                                                            after-review, after-comments, after-reply:N, after-resolve:N
  report  [--pr N]                                          do what the app does at start, then print what is there
  autopilot-config [--settle-hours H] [--reply-settle M] [--max-concurrent N]
                                                            turn autopilot on for the repository with its own harness
                                                            (M is minutes the replies must have been quiet)
  others  --pr N[,N...]                                     treat these pull requests as someone else's, in this home
                                                            only (the account's own are never autopilot's); GitHub is
                                                            not told, and the next poll undoes it
  held                                                      what waits in Ready to Post, and how far a post of it got
  post-held --id N [--die point]                            post a held item (an answer to a reply, or a fix session's):
                                                            point is after-reply, after-resolve or after-comment (a
                                                            split proposal's comment); name the nth one as after-reply:2
  post-held --all yes [--die point]                         Post All: every waiting item, one after another
  fix-session --pr N [--answers-file F] [--status ended|running] [--die before-sweep]
                                                            stand in for a fix session that has just ended (or is
                                                            running), having written .prpatrol/answers.json in the pull
                                                            request's fix worktree: by default every open thread, fixed
                                                            in the pull request's head. --die kills before its answers
                                                            are made. No agent runs.
  standing                                                  what autopilot waits on, with the time left to each settle
  autopilot [--fake mode] [--die running|<post point>]      do what the app does after a poll: recover what a quit left,
                                                            put back the runs that were waiting, start what is due, and
                                                            post what the runs find, as the app does. --die running
                                                            kills this process once a run has written findings
"""

let (command, options) = parseArguments()

func parseArguments() -> (String, [String: String]) {
    var arguments = Array(CommandLine.arguments.dropFirst())
    guard let command = arguments.first, !command.hasPrefix("-") else {
        print(usage)
        exit(2)
    }
    arguments.removeFirst()
    var options: [String: String] = [:]
    while !arguments.isEmpty {
        let key = arguments.removeFirst()
        guard key.hasPrefix("--"), !arguments.isEmpty else {
            print(usage)
            exit(2)
        }
        options[String(key.dropFirst(2))] = arguments.removeFirst()
    }
    return (command, options)
}

guard let home = options["home"] else {
    print(usage)
    exit(2)
}

/// Dies, as a crash would: no handlers, no cleanup, children left behind.
func die(_ why: String) -> Never {
    print("DIE: \(why)")
    fflush(stdout)
    kill(getpid(), SIGKILL)
    fatalError()
}

actor Dying {
    let point: String?
    private var counts: [String: Int] = [:]

    init(_ point: String?) { self.point = point }

    func step(_ name: String) {
        counts[name, default: 0] += 1
        let label = "\(name):\(counts[name]!)"
        if point == name || point == label { die("\(label)") }
    }
}

struct DyingClient: GitHubClient {
    let base: any GitHubClient
    let dying: Dying
    /// See `--other` in the usage.
    var other: String?

    func viewerLogin() async throws -> String { try await base.viewerLogin() }
    func openPullRequests(in repo: RepoRef) async throws -> RepositorySnapshot { try await base.openPullRequests(in: repo) }
    func checkContentsAccess(in repo: RepoRef) async throws { try await base.checkContentsAccess(in: repo) }
    func pullRequestDetails(_ numbers: [Int], in repo: RepoRef) async throws -> [PullRequestDetail] {
        let details = try await base.pullRequestDetails(numbers, in: repo)
        guard let other else { return details }
        let viewer = try await base.viewerLogin()
        return details.map { detail in
            var detail = detail
            for thread in detail.threads.indices {
                for comment in detail.threads[thread].comments.indices where comment > 0 {
                    let written = detail.threads[thread].comments[comment]
                    if written.author.caseInsensitiveCompare(viewer) == .orderedSame, Marker.parse(written.body) == nil {
                        detail.threads[thread].comments[comment].author = other
                    }
                }
            }
            return detail
        }
    }
    func serverVersion() async throws -> String? { try await base.serverVersion() }
    func rateLimit() async -> RateLimit? { await base.rateLimit() }
    func pendingReviewID(on pr: PRRef, by login: String) async throws -> Int? { try await base.pendingReviewID(on: pr, by: login) }
    func createReview(_ request: ReviewRequest, on pr: PRRef) async throws -> CreatedReview {
        await dying.step("before-review")
        let created = try await base.createReview(request, on: pr)
        print("GitHub took the review: \(created.databaseId)")
        await dying.step("after-review")
        return created
    }
    func comments(inReview reviewID: Int, on pr: PRRef) async throws -> [PostedComment] {
        let comments = try await base.comments(inReview: reviewID, on: pr)
        await dying.step("after-comments")
        return comments
    }
    func reply(toComment commentID: Int, body: String, on pr: PRRef) async throws -> PostedComment {
        let posted = try await base.reply(toComment: commentID, body: body, on: pr)
        print("GitHub took a reply to comment \(commentID)")
        await dying.step("after-reply")
        return posted
    }
    func resolveThread(id: String) async throws {
        try await base.resolveThread(id: id)
        print("GitHub resolved thread \(id)")
        await dying.step("after-resolve")
    }
    func createIssueComment(_ body: String, on pr: PRRef) async throws -> PostedComment {
        let posted = try await base.createIssueComment(body, on: pr)
        print("GitHub took a conversation comment")
        await dying.step("after-comment")
        return posted
    }
    func createPullRequest(head: String, base baseBranch: String, title: String, body: String, draft: Bool, in repo: RepoRef) async throws -> CreatedPullRequest {
        try await base.createPullRequest(head: head, base: baseBranch, title: title, body: body, draft: draft, in: repo)
    }
    func updatePullRequest(_ pr: PRRef, title: String, body: String) async throws { try await base.updatePullRequest(pr, title: title, body: body) }
    func profileNames(of logins: [String]) async throws -> [String: String] { try await base.profileNames(of: logins) }
    func commitAuthors(of pr: PRRef) async throws -> [String: String] { try await base.commitAuthors(of: pr) }
    func rebaseBranch(of pr: PRRef, expectedHead: String) async throws -> String { try await base.rebaseBranch(of: pr, expectedHead: expectedHead) }
    func headSha(of pr: PRRef) async throws -> String { try await base.headSha(of: pr) }
    func tokenScopes() async throws -> [String]? { try await base.tokenScopes() }
}

struct DyingClients: GitHubClientProviding {
    let base: ClientRegistry
    let dying: Dying
    var other: String? = options["other"]
    func client(for host: GitHubHost) async -> any GitHubClient { DyingClient(base: await base.client(for: host), dying: dying, other: other) }
}

struct Rig {
    let paths: AppPaths
    let state: StateStore
    let store: ConfigStore
    let shell = LoginShell()
    let tokens: TokenProvider
    let clients: ClientRegistry
    let mirrors: MirrorManager
    let worktrees: WorktreeManager
    let runs: RunCoordinator

    init(home: String) async throws {
        paths = AppPaths(root: URL(filePath: home, directoryHint: .isDirectory))
        try paths.createDirectories()
        ProcessJournal.keep(in: paths.running)
        state = try StateStore(path: paths.stateDatabase)
        store = ConfigStore(paths: paths)
        _ = try await store.start()
        tokens = TokenProvider(shell: shell)
        clients = ClientRegistry(tokens: tokens)
        let git = await GitRunner.configured(shell: shell)
        mirrors = MirrorManager(paths: paths, git: git, tokens: tokens)
        worktrees = WorktreeManager(paths: paths, git: git, mirrors: mirrors)
        runs = RunCoordinator(.init(
            paths: paths, state: state, config: store, clients: DyingClients(base: clients, dying: Dying(nil)), tokens: tokens, shell: shell,
            mirrors: mirrors, worktrees: worktrees, discovery: AgentDiscovery(shell: shell)
        ))
    }

    func poll() async throws {
        let config = await store.current.config
        let engine = SyncEngine(store: state, clients: DyingClients(base: clients, dying: Dying(nil)), fingerprinter: mirrors)
        for result in await engine.poll(config: config) {
            print("polled \(result.repo.fullName): \(result.error ?? "ok")")
        }
    }

    func prKey(_ number: Int) async throws -> String {
        let config = await store.current.config
        guard let repository = config.repositories.first else { throw ProbeError("No repository is configured.") }
        return PRRef(repo: RepoRef(repository), number: number).key
    }
}

struct ProbeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func need<T>(_ value: T?) throws -> T {
    guard let value else { throw ProbeError("Something expected wasn't there.") }
    return value
}

func require(_ key: String) throws -> String {
    guard let value = options[key] else { throw ProbeError("--\(key) is required.") }
    return value
}

func requireSandbox(_ repository: String) throws {
    guard repository.hasSuffix("-sandbox") else { throw ProbeError("Refusing to write to \(repository): its name doesn't end in -sandbox.") }
}

/// Ready to Post as the app builds it, over clients that can die.
func heldPosts(_ rig: Rig, dying: Dying) -> HeldPosts {
    let clients = DyingClients(base: rig.clients, dying: dying)
    return HeldPosts(state: rig.state, handlers: [
        SplitProposals(paths: rig.paths, state: rig.state, config: rig.store, clients: clients),
        ReplyAnswers(paths: rig.paths, state: rig.state, config: rig.store, clients: clients),
        ResolutionAnswers(paths: rig.paths, state: rig.state, config: rig.store, clients: clients, mirrors: rig.mirrors),
    ])
}

/// What a waiting item says about how far a post of it got.
func describe(_ item: HeldPostRecord) -> String {
    var parts = ["held #\(item.id ?? 0) \(item.kind.rawValue) on \(item.prKey) thread \(item.threadId ?? "-") \(item.status.rawValue)"]
    if let detail = item.detail { parts.append("detail: \(detail)") }
    if let payload = ReplyPayload(json: item.payload), let attempt = payload.attempt {
        parts.append("\(payload.verdict.rawValue); attempt steps \(attempt.steps.map(\.rawValue)) done \(attempt.done.map(\.rawValue)) ended \(attempt.ended)")
    } else if let payload = ResolutionPayload(json: item.payload) {
        let progress = payload.attempt.map { "attempt steps \($0.steps.map(\.rawValue)) done \($0.done.map(\.rawValue)) ended \($0.ended)" } ?? "no attempt"
        parts.append("\(payload.outcome.rawValue) \(payload.commit.map { String($0.prefix(7)) } ?? "-"); canResolve \(payload.canResolve); \(progress)")
    }
    return parts.joined(separator: " · ")
}

do {
    let rig = try await Rig(home: home)
    switch command {
    case "setup":
        let repository = try require("repo")
        try requireSandbox(repository)
        let agent = try require("agent")
        try await rig.store.update {
            $0.repositories = [RepositoryConfig(name: repository)]
            $0.agents.defaultAgent = .claude
            $0.agents.claude.binary = agent
            $0.agents.claude.orchestrator.effort = "low"
            $0.agents.claude.timeoutMinutes = 10
        }
        let harnesses = HarnessStore(paths: rig.paths)
        try harnesses.seed()
        if (try? harnesses.load("single")) == nil {
            try harnesses.create(HarnessTemplate.singleReviewer.harness(id: "single", name: "Single reviewer"))
        }
        try await rig.poll()

    case "poll":
        try await rig.poll()

    case "run":
        let number = try Int(require("pr")) ?? 0
        let key = try await rig.prKey(number)
        let fake = options["fake"] ?? "ok"
        let postMode = options["post-mode"].flatMap { PostMode(rawValue: $0) } ?? .comment
        try await rig.store.update { $0.agents.claude.extraArgs = ["--fake=\(fake)"] }
        let id = try await rig.runs.start(RunRequest(
            prKey: key, harnessID: "single", overrides: SettingsOverride(mode: .headless, postMode: postMode), attended: false
        )).runID
        print("run: \(id)")
        fflush(stdout)
        if options["die"] == "findings" {
            let ref = try need(try await rig.state.pr(key)).ref
            let file = rig.paths.worktree(for: ref).appending(path: ".prpatrol/findings.json")
            for _ in 0..<600 {
                // The coordinator has seen it once the record says running and the file is there.
                if FileManager.default.fileExists(atPath: file.path), try await rig.state.run(id)?.status == .running {
                    try await Task.sleep(for: .seconds(2))
                    die("findings.json is in the worktree and the run is still going")
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            throw ProbeError("findings.json never appeared.")
        }
        while try await rig.state.run(id)?.endedAt == nil { try await Task.sleep(for: .seconds(1)) }
        let run = try need(try await rig.state.run(id))
        print("ended: \(run.status.rawValue) \(run.error ?? "")")

    case "post":
        let id = try require("run")
        let dying = Dying(options["die"])
        let posting = PostingService(
            paths: rig.paths, state: rig.state, config: rig.store, clients: DyingClients(base: rig.clients, dying: dying),
            mirrors: rig.mirrors
        )
        let run = try need(try await rig.state.run(id))
        let result = try await posting.post(runID: id, options: PostingOptions(sendReplies: run.postMode != .pending))
        print("result: \(result.summary) \(result.warnings)")

    case "report":
        // What the app does at start.
        let recovery = try await rig.runs.recoverAtStart()
        print("agents an earlier process left running, now ended: \(recovery.agentsEnded)")
        print("recorded leftover sessions: \(recovery.sessionsRecorded)")
        let posting = PostingService(paths: rig.paths, state: rig.state, config: rig.store, clients: rig.clients, mirrors: rig.mirrors)
        for item in await posting.recoverInterruptedPosts() {
            print("interrupted post found for \(item.runID): \(item.note)")
        }
        let held = heldPosts(rig, dying: Dying(nil))
        for (item, note) in await held.recoverInterrupted() { print("interrupted held post #\(item.id ?? 0) found: \(note)") }
        let made = await AnswerPlanner.sweepAll(state: rig.state, paths: rig.paths, at: Date())
        let fixed = await PostFixAnswers.sweepAll(state: rig.state, paths: rig.paths, at: Date())
        print("answers made at start: \(made) from earlier reviews, \(fixed) from fix sessions")
        for item in try await rig.state.heldPosts(status: .waiting) { print(describe(item)) }
        let runs = try await rig.state.allRuns().sorted { $0.startedAt < $1.startedAt }
        for run in runs {
            guard options["pr"].map({ run.prKey.hasSuffix("#\($0)") || run.prKey.hasSuffix("/\($0)") }) ?? true else { continue }
            print("")
            print("run \(run.id) \(run.prKey) mode=\(run.mode.rawValue) postMode=\(run.postMode.rawValue)")
            print("  status=\(run.status.rawValue) closedAs=\(run.closedAs?.rawValue ?? "-") reviewId=\(run.reviewId.map(String.init) ?? "-") session=\(run.sessionId ?? "-")")
            print("  error=\(run.error ?? "-")")
            print("  kept note=\(run.postNote ?? "-")")
            let ref = try need(try await rig.state.pr(run.prKey)).ref
            let folder = rig.paths.runDirectory(for: ref, runID: run.id)
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
            print("  run folder: \(names.filter { ["findings.json", "meta.json", "posted.json", "payload.json", "brief.json", "stream.jsonl", "transcript.log"].contains($0) }.joined(separator: " "))")
            let worktree = rig.paths.worktree(for: ref).appending(path: ".prpatrol/findings.json")
            print("  findings.json in worktree: \(FileManager.default.fileExists(atPath: worktree.path))")
            let snapshot = await rig.runs.findings(runID: run.id)
            print("  findings the app would show: \(snapshot?.document.map { "\($0.findings.count) findings, \($0.resolutions.count) resolutions" } ?? snapshot?.problem ?? "none")")
            if run.status == .findingsReady || run.status == .posted, snapshot?.document != nil {
                do {
                    let preview = try await posting.preview(runID: run.id)
                    let sendable = preview.plan.findings.filter { if case .inline = $0.placement { true } else if case .body = $0.placement { true } else { false } }.count
                    print("  a Post now would send: \(sendable) findings, \(preview.plan.replies.count) replies; hasPendingReview=\(preview.hasPendingReview)")
                } catch {
                    print("  a Post now would fail: \(error.localizedDescription)")
                }
            }
            for finding in try await rig.state.findings(runID: run.id) {
                print("  finding \(finding.findingId): \(finding.status.rawValue) comment=\(finding.commentId.map(String.init) ?? "-") thread=\(finding.threadId ?? "-")")
            }
        }
        let config = await rig.store.current.config
        if let repository = config.repositories.first {
            let repo = RepoRef(repository)
            let client = await rig.clients.client(for: GitHubHost(host: repo.host))
            let numbers = Set(runs.compactMap { run in Int(run.prKey.split(whereSeparator: { "/#".contains($0) }).last ?? "") })
            for number in numbers.sorted() {
                guard let detail = try await client.pullRequestDetails([number], in: repo).first else { continue }
                let viewer = try await client.viewerLogin()
                print("")
                print("GitHub #\(number): \(detail.reviews.filter { $0.author == viewer }.count) reviews by \(viewer), \(detail.threads.count) threads")
                for thread in detail.threads {
                    print("  thread \(thread.id) resolved=\(thread.isResolved) comments=\(thread.comments.count)")
                }
                print("  pending review: \(try await client.pendingReviewID(on: PRRef(repo: repo, number: number), by: viewer).map(String.init) ?? "none")")
            }
        }

    case "held":
        for status in [HeldPostStatus.waiting, .posted, .closed, .superseded] {
            for item in try await rig.state.heldPosts(status: status) { print(describe(item)) }
        }

    case "post-held":
        let held = heldPosts(rig, dying: Dying(options["die"]))
        if options["all"] != nil {
            let result = await held.postAll()
            print("Post All: \(result.posted) posted, \(result.left.count) left, \(result.blocked.count) blocked, \(result.failed.count) failed")
        } else {
            let id = try Int64(require("id")) ?? 0
            try await held.post(id: id)
            print("posted held #\(id)")
        }

    case "fix-session":
        let number = try Int(require("pr")) ?? 0
        let key = try await rig.prKey(number)
        let pr = try need(try await rig.state.pr(key))
        let directory = rig.paths.fixWorktree(for: pr.ref)
        try FileManager.default.createDirectory(at: directory.appending(path: ".prpatrol/context"), withIntermediateDirectories: true)
        let client = await DyingClients(base: rig.clients, dying: Dying(nil)).client(for: GitHubHost(host: pr.ref.repo.host))
        let viewer = try await client.viewerLogin()
        let detail = try await client.pullRequestDetails([number], in: pr.ref.repo).first
        let feedback = FeedbackContext.collect(detail: detail, viewer: viewer)
        try JSONEncoder().encode(feedback).write(to: directory.appending(path: ".prpatrol/context/feedback.json"))
        let answers: Data
        if let path = options["answers-file"] {
            answers = try Data(contentsOf: URL(filePath: path))
        } else {
            let threads = feedback.threads.map {
                "{\"threadId\":\"\($0.threadId)\",\"outcome\":\"fixed\",\"commitSha\":\"\(pr.headSha)\",\"reply\":\"Fixed in the sandbox probe.\"}"
            }
            answers = Data("{\"schemaVersion\":1,\"threads\":[\(threads.joined(separator: ","))]}".utf8)
        }
        try answers.write(to: directory.appending(path: PostFixAnswers.path))
        let running = options["status"] == "running"
        let id = "fix-probe-\(number)-\(Int(Date().timeIntervalSince1970))"
        var record = BranchSessionRecord(
            id: id, prKey: key, prKeys: [key], kind: .fix, agent: .claude, sessionId: nil, model: "fake", effort: "low",
            context: "default", worktrees: [], status: running ? .running : .ended, startedAt: Date().addingTimeInterval(-60)
        )
        if !running { record.endedAt = Date() }
        try await rig.state.save(record)
        print("session \(id) \(running ? "running" : "ended") with \(feedback.threads.count) threads of feedback")
        fflush(stdout)
        if options["die"] == "before-sweep" { die("the session has ended, and its answers aren't made yet") }
        let result = await PostFixAnswers.sweep(session: record, state: rig.state, paths: rig.paths, at: Date())
        print(PostFixAnswers.notice(result))

    case "autopilot-config":
        let hours = options["settle-hours"].flatMap(Double.init) ?? 0.1
        let concurrent = options["max-concurrent"].flatMap(Int.init) ?? 1
        let replyMinutes = options["reply-settle"].flatMap(Double.init)
        try await rig.store.update {
            $0.review.maxConcurrent = concurrent
            $0.autopilot.settleHours = hours
            if let replyMinutes { $0.autopilot.replySettleMinutes = replyMinutes }
            for index in $0.repositories.indices {
                $0.repositories[index].autopilot.enabled = true
                $0.repositories[index].autopilot.harness = "single"
            }
        }
        print("autopilot on, settle time \(hours) h, \(concurrent) at a time")

    case "others":
        // The account's own pull requests are never autopilot's, and the sandbox has no one else's. In this home only.
        let numbers = try require("pr").split(separator: ",").compactMap { Int($0) }
        for number in numbers {
            let key = try await rig.prKey(number)
            var record = try need(try await rig.state.pr(key))
            record.isMine = false
            try await rig.state.save(record)
            print("\(key): treated as someone else's")
        }

    case "standing":
        let driver = AutopilotDriver(state: rig.state, config: rig.store, starter: rig.runs)
        let standing = await driver.standing()
        let now = Date()
        print("startedToday=\(standing.startedToday) dailyLimit=\(standing.dailyLimit.map(String.init) ?? "none")")
        for next in standing.upNext {
            let record = try await rig.state.pr(next.prKey)
            print("up next: \(next.prKey) settles in \(Int(next.settlesAt.timeIntervalSince(now))) s (contentChangedAt \(record?.contentChangedAt.map { String(Int($0.timeIntervalSince1970)) } ?? "-"))")
        }
        for due in standing.due { print("due: \(due.prKey)") }
        print("dueByLimit=\(standing.dueByLimit) dueByPendingReview=\(standing.dueByPendingReview)")

    case "autopilot":
        let dying = Dying(options["die"] == "running" ? nil : options["die"])
        let posting = PostingService(
            paths: rig.paths, state: rig.state, config: rig.store, clients: DyingClients(base: rig.clients, dying: dying), mirrors: rig.mirrors
        )
        if let fake = options["fake"] { try await rig.store.update { $0.agents.claude.extraArgs = ["--fake=\(fake)"] } }
        // What the app does at start, then after a poll.
        let recovery = try await rig.runs.recoverAtStart()
        print("agents an earlier process left running, now ended: \(recovery.agentsEnded)")
        for item in await posting.recoverInterruptedPosts() { print("interrupted post found for \(item.runID): \(item.note)") }
        await rig.runs.onFindings { snapshot in
            switch await posting.automatic(snapshot) {
            case .posted(let result): print("posted \(snapshot.runID) (\(snapshot.prKey)): \(result.summary) \(result.warnings)")
            case .held(let why): print("held \(snapshot.runID) (\(snapshot.prKey)): \(why)")
            }
            fflush(stdout)
        }
        let driver = AutopilotDriver(
            state: rig.state, config: rig.store, starter: rig.runs, hasPendingReview: { await posting.hasPendingReview(prKey: $0) }
        )
        let report = await driver.afterPoll()
        for start in report.putBack { print("put back: \(start.prKey) \(start.runID) (\(start.trigger.rawValue))") }
        for start in report.started { print("started: \(start.prKey) \(start.runID) (\(start.trigger.rawValue), \(start.kind.rawValue))") }
        for (key, message) in report.failures.sorted(by: { $0.key < $1.key }) { print("failed to start \(key): \(message)") }
        print("held by the daily limit: \(report.heldByLimit.map(\.prKey)); by a pending review: \(report.heldByPendingReview)")
        fflush(stdout)
        let ids = (report.putBack + report.started).map(\.runID)
        if options["die"] == "running" {
            for _ in 0..<600 {
                for id in ids {
                    guard let run = try await rig.state.run(id), run.status == .running else { continue }
                    let ref = try need(try await rig.state.pr(run.prKey)).ref
                    if FileManager.default.fileExists(atPath: rig.paths.worktree(for: ref).appending(path: ".prpatrol/findings.json").path) {
                        try await Task.sleep(for: .seconds(2))
                        die("\(run.prKey) is running with findings.json in its worktree; the others wait")
                    }
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            throw ProbeError("No run got as far as findings.json.")
        }
        let deadline = Date().addingTimeInterval(Double(options["wait"] ?? "") ?? 300)
        while Date() < deadline {
            var open = false
            for id in ids where try await rig.state.run(id)?.endedAt == nil { open = true }
            if !open { break }
            try await Task.sleep(for: .seconds(1))
        }
        // Posting follows the end of a run by a moment.
        try await Task.sleep(for: .seconds(3))
        for id in ids {
            let run = try need(try await rig.state.run(id))
            print("ended: \(run.prKey) \(run.status.rawValue) closedAs=\(run.closedAs?.rawValue ?? "-") trigger=\(run.trigger.rawValue) reviewId=\(run.reviewId.map(String.init) ?? "-") \(run.error ?? "")")
        }

    default:
        print(usage)
        exit(2)
    }
} catch {
    print("error: \(error.localizedDescription)")
    exit(1)
}
