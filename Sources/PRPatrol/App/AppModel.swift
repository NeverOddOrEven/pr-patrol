import PRPatrolCore
import SwiftUI

@Observable
final class AppModel {
    private(set) var paths: AppPaths
    private(set) var configState = ConfigState()
    private(set) var overviews: [PROverview] = []
    private(set) var repoRecords: [RepoRecord] = []
    /// The stack each open pull request is in, by its key, worked out over every pull request known and not only
    /// the ones a list shows.
    private(set) var stacks: [String: PRStack] = [:]
    private(set) var pollStatus = PollStatus()
    /// Pull requests changed on GitHub from here and not read back since, with their repository's key, the change, and
    /// whether a read has failed since, in which case another is on its way.
    private(set) var awaitingSync: [String: (repository: String, change: UUID, failures: Int)] = [:]
    /// Review threads on their way to being resolved on GitHub.
    var resolvingThreads: Set<String> = []
    let library: HarnessLibrary
    var sidebar: SidebarItem = .needsAttention {
        didSet { if let kept = sidebar.kept { UserDefaults.standard.set(kept, forKey: Self.sidebarKey) } }
    }
    var selectedPR: String?
    var searchText = ""
    /// What the toolbar was set to, if it ever was: until then Your Move is sorted by risk and the rest by update.
    var chosenSort: PRSort? {
        didSet { UserDefaults.standard.set(chosenSort?.rawValue, forKey: Self.sortKey) }
    }
    var sort: PRSort {
        get { chosenSort ?? (sidebar == .yourMove ? .risk : .updated) }
        set { chosenSort = newValue }
    }
    /// The thread an Activity entry pointed at, for the Threads tab to scroll to.
    var focusedThread: String?
    @ObservationIgnored var restTask: Task<Void, Never>?
    @ObservationIgnored private var savesInFlight = 0
    /// The PRs a clicked notification was about, listed in the sidebar until dismissed.
    var notificationKeys: [String] = []
    /// When polling last resumed after the screen unlocked or the Mac woke.
    @ObservationIgnored private var resumedAt: Date?
    /// What a quit left of a post, looked at once at start. A held review isn't tried again before it is done.
    @ObservationIgnored private var postRecovery: Task<Void, Never>?
    @ObservationIgnored private var autopilotEvents: [PolledEvent] = []
    @ObservationIgnored private var autopilotFlush: Task<Void, Never>?
    var detailTab: DetailTab = .overview
    /// Kept here so the main window can open Settings at a particular tab.
    var settingsTab = SettingsTab.general
    /// GitHub profile names by lowercase host, then lowercase login.
    var profileNames: [String: [String: String]] = [:]
    /// Logins already looked up or being looked up this launch, as `host/login`.
    @ObservationIgnored private var namesAsked: Set<String> = []
    /// When a host whose last lookup failed may be asked again, by lowercase host.
    @ObservationIgnored private var namesRetryAfter: [String: Date] = [:]
    /// A failed startup or user action, shown until dismissed.
    var failure: String?
    let terminals = TerminalSessions()
    var activeSessions: [SessionInfo] = []
    /// PRs whose session is still being set up.
    var preparing: Set<String> = []
    var findings: [String: FindingsSnapshot] = [:]
    /// The latest Change Brief of each run that sent one while the app was open, by run.
    var briefs: [String: BriefSnapshot] = [:]
    /// The verify-yourself items opened in each run's brief.
    var briefSeen: [String: Set<String>] = [:]
    /// What waits in Ready to Post.
    var heldItems: [HeldPosts.Item] = []
    var selectedHeldPost: Int64?
    var heldPreview: HeldPreviewRequest?
    var heldNotice: String?
    var postingAllHeld = false
    /// Findings banners someone dismissed, by run, with the digest of the findings shown then; new findings bring the
    /// banner back. Kept in the run's record too.
    var dismissedFindingsBanners: [String: String] = [:]
    /// Runs whose post a quit or crash cut short, found at this start: their Post button says Finish Posting. What was
    /// found is in the run's kept note, which outlasts this.
    var interruptedPosts: Set<String> = []
    var headlessOutput: [String: RunOutput] = [:]
    /// Bumped whenever run records may have changed.
    var runsRevision = 0
    var sessionConflict: SessionConflict?
    var discardingFix: FixDiscard?
    var sessionNotice: String?
    /// Sessions that pushed to a branch with others stacked on it before PR Patrol quit, which haven't been rebased.
    var stackFollowUps: [RunCoordinator.StackFollowUp] = []
    /// PRs GitHub is being asked to rebase.
    var rebasing: Set<String> = []
    /// PRs whose approval is on its way to GitHub.
    var approvalsInFlight: Set<String> = []
    let notifier = Notifier()
    /// Brings the main window back; set once it has appeared.
    @ObservationIgnored var showMainWindow: (() -> Void)?
    var posts: [String: PostingState] = [:]
    /// The pull requests' active dismissals, by pull request.
    var dismissals: [String: [DismissalRecord]] = [:]
    var movedHead: MovedHead?
    /// The run whose findings someone asked to close without posting, until they confirm.
    var closingWithoutPosting: String?
    /// The run whose findings were asked for; otherwise the newest with any.
    var shownRun: String?
    /// Sessions on a closed or merged PR that someone has answered for, by run.
    var answeredAboutClosed: Set<String> = []
    /// Each tool's CLI as found on this machine, with what it says it accepts. A tool with no entry isn't installed.
    var detectedAgents: [AgentKind: DetectedAgent] = [:]
    /// False until every tool has been looked for once.
    var toolsDetected = false
    /// Copilot has no model list to ask for, so what has been used is offered again.
    private(set) var usedCopilotModels: Set<String> = []
    var runOptions: RunOptionsRequest?
    /// Pull requests picked together in the list, when there is more than one.
    var multiSelection: Set<String> = []
    var batchRequest: BatchRequest?
    var stackFixRequest: StackFixRequest?
    /// A split whose session has ended, with its pull requests to create.
    var splitReady: SplitResult?
    /// Pull requests whose split has pull requests still to create, by key.
    var splitPending: [String: Bool] = [:]
    var queuedRuns: [QueuedRun] = []
    /// How many places headless runs hold, whoever started them, as of the last change to the queue.
    var placesInUse = 0
    /// What autopilot waits on, and what is due but hasn't started, as of the last reload.
    var autopilotStanding = AutopilotDriver.Standing()
    /// The pull requests a sweep would review now.
    var sweepCandidates: [Autopilot.Candidate] = []
    var sweepRequest: SweepRequest?
    /// Polls a repository when its first pull request's content has settled. Rebuilt from the database at every reload, so
    /// nothing is lost by a quit: the settle clock is `contentChangedAt`.
    @ObservationIgnored let settleTimer = DelayedAction()
    /// Sessions on the branch that were running when PR Patrol last quit or crashed, newest first, until continued or
    /// dismissed.
    var interruptedSessions: [BranchSessionRecord] = []
    /// Reviews of a batch waiting for a terminal, next first: a batch opens `maxConcurrent` at a time. Kept across a
    /// quit, and offered again paused (`pausedQueue`).
    var reviewQueue: [RunRequest] = []
    /// Reviews that were waiting for a terminal when PR Patrol last quit. They wait for Resume or Discard rather than
    /// opening terminals on their own, in case the pull requests have moved on.
    var pausedQueue: [RunRequest] = []
    /// Taken off the queue and not yet running: kept with it until the run exists, so that a quit or crash in between
    /// doesn't lose the request.
    @ObservationIgnored var startingRequests: [RunRequest] = []
    @ObservationIgnored var queueSaving: Task<Void, Never>?
    /// Pull requests whose queued review is being started.
    var startingQueued: Set<String> = []
    /// Pull requests found to have a pending review of mine when a review started.
    var pendingReviewWarnings: Set<String> = []
    var fixItRequest: FixItRequest?
    /// The PR whose session someone asked to end, until they confirm.
    var endingSession: String?
    private(set) var preventingSleep = false
    @ObservationIgnored private let sleepGuard = SleepGuard(system: PowerAssertions())

    @ObservationIgnored private(set) var services: Services?
    @ObservationIgnored fileprivate(set) var scheduler: PollScheduler?
    @ObservationIgnored private var store: ConfigStore
    @ObservationIgnored private var logger: FileLogger
    @ObservationIgnored private var subscriptions: [Task<Void, Never>] = []
    @ObservationIgnored private var monitor: SessionMonitor?

    /// Also settable for one launch with `-prpatrolHome <path>`.
    private static let homeKey = "prpatrolHome"
    private static let sidebarKey = "prpatrolSidebar"
    private static let sortKey = "prpatrolSort"

    var config: Config { configState.config }

    /// Puts the sidebar and the sort back as they were when PR Patrol last quit. A repository that has since been
    /// removed from the settings isn't gone to.
    private func restoreView() {
        if let raw = UserDefaults.standard.string(forKey: Self.sortKey), let saved = PRSort(rawValue: raw) { chosenSort = saved }
        guard let raw = UserDefaults.standard.string(forKey: Self.sidebarKey), let saved = SidebarItem(kept: raw) else { return }
        if case .repository(let key, _) = saved, !config.repositories.contains(where: { RepoRef($0).key == key }) { return }
        sidebar = saved
    }

    /// The home folder, abbreviated, when it isn't the usual one.
    var homeLabel: String? {
        guard paths.root.standardizedFileURL.path != AppPaths.defaultRoot.standardizedFileURL.path else { return nil }
        return (paths.root.path as NSString).abbreviatingWithTildeInPath
    }

    init() {
        let root = UserDefaults.standard.string(forKey: Self.homeKey)
            .map { URL(filePath: $0, directoryHint: .isDirectory) } ?? AppPaths.defaultRoot
        let paths = AppPaths(root: root)
        self.paths = paths
        library = HarnessLibrary(paths: paths)
        store = ConfigStore(paths: paths)
        logger = FileLogger(directory: paths.logs)
    }

    // MARK: Lifecycle

    func start() async {
        do {
            let state = try await store.start()
            configState = state
            restoreView()
            await logger.log(.info, "PR Patrol started. Home: \(paths.root.path)")
            await report(state)
            let services = try await Services(paths: paths, configStore: store, logger: logger)
            self.services = services
            library.open(paths)
            let recovery = try await services.runs.recoverAtStart()
            if recovery.agentsEnded > 0 {
                await logger.log(.warning, "Ended \(recovery.agentsEnded) agents that an earlier PR Patrol left running.")
            }
            if recovery.sessionsRecorded > 0 {
                await logger.log(.info, "Recorded \(recovery.sessionsRecorded) earlier sessions on the branch found in their worktrees.")
            }
            await follow(services.runs)
            await loadInterruptedSessions()
            // A kill between a post and the settling of its row leaves a row for a run that did post.
            if let settled = try? await services.state.settleStaleHeldReviews(at: Date()), settled > 0 {
                await logger.log(.info, "Settled \(settled) held reviews whose runs had been posted or closed.")
            }
            if let closed = try? await services.state.closeHeldPostsOfClosedPRs(at: Date()), closed > 0 {
                await logger.log(.info, "Closed \(closed) items waiting in Ready to Post on pull requests that aren't open any more.")
            }
            await postAutomatically(services)
        } catch {
            await fail("Couldn't open the PR Patrol home at \(paths.root.path): \(error.localizedDescription)")
            return
        }
        await reload()
        prepareNotifications()
        applySleepPolicy()
        await tidyWorktrees()
        await startPolling()
        postRecovery = Task { [weak self] in await self?.recoverPosts() }
        if let postRecovery { subscriptions.append(postRecovery) }
        await restoreQueue()
        subscriptions.append(Task { [weak self] in await self?.loadFollowUps() })
        subscriptions.append(Task { [weak self] in await self?.detectTools() })
        let states = await store.states()
        // Compared with what was last acted on: a control shows its new value before the save lands.
        var applied = configState
        subscriptions.append(Task { [weak self] in
            for await state in states {
                guard let self, state != applied else { continue }
                let previous = applied
                applied = state
                // A state an earlier save left would put back what a control has since changed; the last save to
                // land brings what is shown up to date.
                if savesInFlight == 0 { configState = state }
                prepareNotifications()
                applySleepPolicy()
                await report(state)
                await scheduler?.reschedule()
                await reload()
                if state.config.agents != previous.config.agents { await detectTools() }
            }
        })
    }

    /// Clears interrupted clones, repairs worktrees after a move of the home, then removes orphans.
    private func tidyWorktrees() async {
        guard let services else { return }
        for clone in await services.mirrors.removeAbandonedClones() {
            await logger.log(.info, "Removed the interrupted clone at \(clone.path).")
        }
        for repository in config.repositories {
            do {
                try await services.worktrees.repair(repo: RepoRef(repository))
            } catch {
                await logger.log(.warning, "Couldn't repair worktrees of \(repository.name): \(error.localizedDescription)")
            }
        }
        let report = await services.janitor.sweep(config: config)
        for pr in report.removed { await logger.log(.info, "Removed the leftover worktree of \(pr.label).") }
        for error in report.errors { await logger.log(.warning, "Cleanup failed for \(error)") }
        await expireRuns()
    }

    private func expireRuns() async {
        guard let services else { return }
        let expired = await services.janitor.expireRuns(config: config, paths: paths)
        guard !expired.isEmpty else { return }
        await logger.log(.info, "Removed the history of \(expired.count) runs past retention.")
        runsRevision += 1
    }

    /// "Clean up worktrees now" in Settings.
    func cleanUpWorktrees() async -> String {
        guard let services else { return "PR Patrol hasn't finished starting." }
        let report = await services.janitor.removeIdleWorktrees(config: config)
        for error in report.errors { await logger.log(.warning, "Cleanup failed for \(error)") }
        await expireRuns()
        let summary = report.removed.count == 1 ? "Removed 1 worktree." : "Removed \(report.removed.count) worktrees."
        return ([summary] + report.errors).joined(separator: "\n")
    }

    // MARK: Power

    func applySleepPolicy() {
        sleepGuard.apply(config.power.preventIdleSleep, activeSessions: sessionCount)
        preventingSleep = sleepGuard.isActive
    }

    func releaseSleep() {
        sleepGuard.release()
        preventingSleep = false
    }

    private func startPolling() async {
        let configStore = store
        let scheduler = PollScheduler(
            interval: { Double(await configStore.current.config.pollIntervalMinutes) * 60 },
            poll: { [weak self] scope in await self?.performPoll(scope) ?? PollOutcome(failed: false) }
        )
        self.scheduler = scheduler
        let statuses = await scheduler.states()
        subscriptions.append(Task { [weak self] in
            for await status in statuses {
                guard let self else { return }
                if !pollStatus.inhibitors.isEmpty, status.inhibitors.isEmpty { resumedAt = Date() }
                if status.inhibitors != pollStatus.inhibitors {
                    let reasons = status.inhibitors.map(\.rawValue).sorted().joined(separator: ", ")
                    await logger.log(.info, reasons.isEmpty ? "Polling resumed." : "Polling paused: \(reasons).")
                }
                pollStatus = status
            }
        })
        monitor = SessionMonitor { inhibitor, active in
            Task { await scheduler.set(inhibitor, active: active) }
        }
        await scheduler.start()
    }

    private func stopServices() async {
        releaseSleep()
        subscriptions.forEach { $0.cancel() }
        subscriptions = []
        monitor?.stop()
        monitor = nil
        await scheduler?.stop()
        scheduler = nil
        await store.stop()
        services = nil
        awaitingSync = [:]
        resolvingThreads = []
        overviews = []
        stacks = [:]
        repoRecords = []
        selectedPR = nil
    }

    func subscribe(_ task: Task<Void, Never>) {
        subscriptions.append(task)
    }

    func changeHome(to destination: URL, movingData: Bool) async {
        guard activeSessions.isEmpty else {
            await fail("End the running sessions before changing the PR Patrol home.")
            return
        }
        guard !pollStatus.isPolling, preparing.isEmpty, !posts.values.contains(where: \.isBusy),
              await services?.posting.isIdle != false
        else {
            await fail("PR Patrol is still polling, preparing a review, or posting. Try again when it has finished.")
            return
        }
        await stopServices()
        do {
            if movingData {
                try RootRelocator.move(from: paths.root, to: destination)
            }
            paths = AppPaths(root: destination)
            UserDefaults.standard.set(destination.path, forKey: Self.homeKey)
        } catch {
            await fail("Couldn't change the PR Patrol home: \(error.localizedDescription)")
        }
        store = ConfigStore(paths: paths)
        logger = FileLogger(directory: paths.logs)
        configState = ConfigState()
        await start()
    }

    // MARK: Polling

    func refresh() {
        Task { await scheduler?.pollNow() }
    }

    /// Reads these pull requests' repositories back from GitHub after something here changed them there, so that the
    /// change shows without waiting for the next poll.
    func syncAfterChange(_ prKeys: some Sequence<String>) {
        var repositories: Set<String> = []
        for key in prKeys {
            let repository = PRRef.repoKey(ofKey: key)
            awaitingSync[key] = (repository, UUID(), 0)
            repositories.insert(repository)
        }
        Task { await scheduler?.pollNow(repositories: repositories) }
    }

    /// Whether the pull request was changed on GitHub from here and hasn't been read back yet.
    func isAwaitingSync(_ prKey: String) -> Bool {
        awaitingSync[prKey] != nil
    }

    /// Whether reading the pull request back has failed, and is being tried again.
    func isRetryingSync(_ prKey: String) -> Bool {
        (awaitingSync[prKey]?.failures ?? 0) > 0
    }

    /// Failed reads of a changed pull request's repository before it stops waiting: with `PollSchedule.retryDelay`,
    /// about three and a half minutes of retries.
    static let syncReadAttempts = 5

    private func performPoll(_ scope: PollScope) async -> PollOutcome {
        guard let services else { return PollOutcome(failed: false) }
        let config = await services.configStore.current.config
        // Only what was waiting when the poll began: a change made during it may come after its read.
        let covered = awaitingSync.filter { scope.keys?.contains($0.value.repository) ?? true }
        let results = await services.engine.poll(
            config: config, only: scope.keys, listed: { [weak self] in await self?.reload() }
        )
        for result in results {
            if let error = result.error {
                await services.logger.log(.error, "Polling \(result.repo.fullName) failed: \(error)")
            }
            if let warning = result.warning {
                await services.logger.log(.warning, warning)
            }
        }
        await reload()
        // A change in a repository that couldn't be read stays waiting, and the repository is read again shortly,
        // until it has failed `syncReadAttempts` times; the regular polls read it after that.
        let unread = Set(results.filter { $0.error != nil }.map(\.repo.key))
        var retry: Set<String> = []
        for (key, waiting) in covered where awaitingSync[key]?.change == waiting.change {
            if unread.contains(waiting.repository), waiting.failures + 1 < Self.syncReadAttempts {
                awaitingSync[key]?.failures = waiting.failures + 1
                retry.insert(waiting.repository)
            } else {
                if unread.contains(waiting.repository) {
                    await services.logger.log(.warning, "Gave up reading \(key) back after \(Self.syncReadAttempts) failed polls.")
                }
                awaitingSync[key] = nil
            }
        }
        announce(results, full: scope == .all)
        if scope == .all { await expireRuns() }
        startAutomaticReviews(after: results)
        retryHeldReviews(after: results)
        return PollOutcome(
            failed: results.contains { $0.error != nil },
            rateLimit: results.compactMap(\.rateLimit).min { $0.remaining < $1.remaining },
            retry: retry
        )
    }

    /// Starts what autopilot says is due once a poll has read the repositories. Not awaited: staging a review takes a
    /// while, and the next poll mustn't wait for it. Only a poll that read something counts, so a locked screen, which
    /// stops polling, starts nothing (SPEC §9).
    private func startAutomaticReviews(after results: [RepoPollResult]) {
        guard let services, results.contains(where: { $0.error == nil }) else { return }
        Task {
            let report = await services.autopilot.afterPoll()
            for start in report.putBack {
                await services.logger.log(.info, "Started \(start.prKey) again after PR Patrol quit while it waited (\(start.runID)).")
            }
            for start in report.started {
                await services.logger.log(.info, "Autopilot started a \(start.kind.rawValue) of \(start.prKey) (\(start.runID)).")
            }
            for (key, message) in report.failures {
                await services.logger.log(.warning, "Autopilot couldn't start a review of \(key): \(message)")
            }
        }
    }

    /// Held reviews that post on their own are looked at again after the poll of their repository, once what a quit left
    /// of a post is recovered. Not awaited, for the same reason as the reviews autopilot starts.
    private func retryHeldReviews(after results: [RepoPollResult]) {
        guard let services else { return }
        let read = Set(results.filter { $0.error == nil }.map(\.repo.key))
        guard !read.isEmpty else { return }
        Task { [weak self] in
            await self?.postRecovery?.value
            let report = await services.retries.afterPoll(repoKeys: read)
            for row in report.posted {
                await services.logger.log(.info, "Posted the held review of \(row.prKey) that was waiting for a pending review or a failure to pass.")
                let nothing = row.id.map(report.sentNothing.contains) ?? false
                let summary = nothing ? "The held review is settled: nothing of it was left to send." : "The held review went out."
                await self?.announceAutopilot(PatrolEvent(.autopilotPosted, summary: summary), prKey: row.prKey)
            }
            for row in report.nowWaiting {
                await services.logger.log(.info, "The held review of \(row.prKey) now waits for a click: \(row.label).")
                await self?.announceAutopilot(PatrolEvent(.autopilotHeld, summary: row.label), prKey: row.prKey)
            }
            if !report.posted.isEmpty || !report.nowWaiting.isEmpty {
                await self?.loadHeldPosts()
                await self?.reload()
            }
        }
    }

    /// What autopilot did on its own is recorded as an event and told about, with events that arrive close together
    /// coalesced per repository.
    func announceAutopilot(_ event: PatrolEvent, prKey: String) async {
        try? await services?.state.add([event], prKey: prKey, at: Date())
        guard let overview = overviews.first(where: { $0.id == prKey }) else { return }
        autopilotEvents.append(PolledEvent(pr: overview.pr.ref, title: overview.pr.title, event: event))
        autopilotFlush?.cancel()
        autopilotFlush = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            let batch = autopilotEvents
            autopilotEvents = []
            notifier.post(NotificationPlanner.plan(batch, config: config.notifications, muted: mutedKeys))
        }
    }

    private func announce(_ results: [RepoPollResult], full: Bool) {
        let news = results.filter { !$0.isFirstSync }.flatMap(\.events)
        if !news.isEmpty, config.notifications.dockBounce {
            NSApp.requestUserAttention(.informationalRequest)
        }
        // The poll that catches up after an unlock or wake gets one notification, not one per repository.
        // A poll of a few repositories that waited for polling to resume is catching up as well, and leaves the full
        // one that follows to end it.
        let catchingUp = resumedAt.map { Date().timeIntervalSince($0) < 300 } ?? false
        if full { resumedAt = nil }
        notifier.post(NotificationPlanner.plan(
            results, config: config.notifications, digest: catchingUp, muted: mutedKeys, unreviewed: sweepCandidates.count
        ))
    }

    func reload() async {
        guard let services else { return }
        do {
            let watched = Set(config.repositories.filter(\.enabled).map { RepoRef($0).key })
            let stored = try await services.state.overviews()
            // Off the main actor: it grows with every pull request and comment known.
            let limits = Dictionary(
                config.repositories.map { (RepoRef($0).key, config.talkToAuthorAfter(for: $0)) }, uniquingKeysWith: { first, _ in first }
            )
            let fallback = config.review.talkToAuthorAfter
            let read = await Task.detached { Self.prepare(stored, watched: watched, limits: limits, fallback: fallback) }.value
            // Assigned only when changed, as each assignment redraws every view that reads it.
            if read.overviews != overviews {
                overviews = read.overviews
                if read.stacks != stacks { stacks = read.stacks }
            }
            for (host, logins) in read.logins { lookUpNames(logins, host: host) }
            let repos = try await services.state.repos()
            if repos != repoRecords { repoRecords = repos }
            let models = try await services.state.modelsRequested(by: .copilot)
            if models != usedCopilotModels { usedCopilotModels = models }
            await loadHeldPosts()
            await refreshAutopilot()
        } catch {
            await fail("Couldn't read the state database: \(error.localizedDescription)")
        }
        updateDockBadge()
    }

    private func updateDockBadge() {
        let count = DockBadge.count(
            overviews, mode: config.notifications.dockBadgeCounts,
            mutedRepositories: Set(config.repositories.filter(\.muted).map { RepoRef($0).key }), now: Date()
        )
        NSApp.dockTile.badgeLabel = config.notifications.dockBadge && count > 0 ? String(count) : nil
    }

    // MARK: Selection

    var selectedOverview: PROverview? {
        overviews.first { $0.id == selectedPR }
    }

    /// How many pull requests a sidebar item lists, whatever the search. Unsorted and unsearched, so the sidebar
    /// doesn't redraw as someone types.
    func count(in item: SidebarItem) -> Int {
        if item == .readyToPost { return heldItems.count }
        if item == .autopilot { return automaticRuns.count + queuedRuns.count { $0.trigger.isAutomatic } }
        let now = Date()
        let sessions = Set(activeSessions.map(\.prKey))
        return overviews.count { item.filter.includes($0, hasSession: sessions.contains($0.id), now: now) }
    }

    func overviews(in item: SidebarItem, keepingSelection: Bool = true) -> [PROverview] {
        // The selected PR stays listed after reading it removes it from a filter.
        let now = Date()
        let listed = overviews.filter {
            (item.filter.includes($0, hasSession: hasSession($0.id), now: now)
                || keepingSelection && $0.id == selectedPR && item == sidebar)
                && PRListing.matches($0, query: searchText)
        }
        var seen: Set<String> = []
        let listedStacks = listed.compactMap { stacks[$0.id] }.filter { seen.insert($0.id).inserted }
        return PRListing.order(listed, by: sort, keeping: listedStacks)
    }

    /// Selects a pull request from somewhere other than the list, which keeps it listed.
    func show(_ prKey: String) {
        selectedPR = prKey
        markSeen(prKey)
    }

    /// The selected PR stays selected only if the new list has it, or it would be kept listed in every list shown.
    func showList(_ item: SidebarItem) {
        guard item != sidebar else { return }
        sidebar = item
        if let selectedPR, !overviews(in: item, keepingSelection: false).contains(where: { $0.id == selectedPR }) {
            self.selectedPR = nil
        }
    }

    func markSeen(_ prKey: String) {
        Task {
            try? await services?.state.markSeen(prKey: prKey, at: Date())
            await reload()
        }
    }

    func markAllSeen() {
        Task {
            try? await services?.state.markAllSeen(at: Date())
            await reload()
        }
    }

    // MARK: Configuration

    /// `failure` leads the message shown when the save fails.
    func update(failure: String? = nil, _ change: @escaping @Sendable (inout Config) -> Void) {
        savesInFlight += 1
        Task {
            do {
                try await store.update(change)
            } catch {
                // Drops the value a control showed ahead of the save.
                configState = await store.current
                await fail([failure, error.localizedDescription].compactMap { $0 }.joined(separator: " "))
            }
            savesInFlight -= 1
            if savesInFlight == 0 {
                let current = await store.current
                // Another save may have begun meanwhile.
                if savesInFlight == 0, current != configState { configState = current }
            }
        }
    }

    func binding<Value: Sendable>(_ keyPath: any WritableKeyPath<Config, Value> & Sendable) -> Binding<Value> {
        Binding(
            get: { self.config[keyPath: keyPath] },
            set: { value in
                // Shown immediately so a control doesn't snap back while the save is in flight.
                self.configState.config[keyPath: keyPath] = value
                self.update { $0[keyPath: keyPath] = value }
            }
        )
    }

    // MARK: Helpers

    func openConfigFile() {
        NSWorkspace.shared.open(paths.configFile)
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openFolder(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    func copyPath(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    /// The pull request's checkout, while there is one.
    func worktree(prKey: String) -> URL? {
        guard let ref = overviews.first(where: { $0.id == prKey })?.pr.ref else { return nil }
        let url = paths.worktree(for: ref)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The pull request's fix worktree, while there is one.
    func fixWorktreePath(prKey: String) -> URL? {
        guard let ref = overviews.first(where: { $0.id == prKey })?.pr.ref else { return nil }
        let url = paths.fixWorktree(for: ref)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Opens only web links: URLs here arrive from GitHub.
    func openWeb(_ string: String) {
        guard let url = URL(string: string), url.scheme == "https" else { return }
        NSWorkspace.shared.open(url)
    }

    private func report(_ state: ConfigState) async {
        if let error = state.error {
            await logger.log(.error, "config.yaml rejected:\n\(error)")
        } else {
            await logger.log(.info, "config.yaml loaded with \(state.config.repositories.count) repositories.")
        }
    }

    func fail(_ message: String) async {
        failure = message
        await logger.log(.error, message)
    }
}

// MARK: - GitHub settings

extension AppModel {
    func forgetGitHubIdentity(host: String) async {
        await services?.tokens.invalidate(host: host)
        await services?.clients.reset()
    }

    /// Reads what a review needs from the repository. Writing can't be tried without writing.
    func checkAccess(_ repository: RepositoryConfig) async -> String {
        guard let services else { return "PR Patrol hasn't finished starting." }
        guard let host = config.github.hosts.first(where: { $0.host.caseInsensitiveCompare(repository.host) == .orderedSame })
        else { return "\(repository.host) isn't in github.hosts." }
        await forgetGitHubIdentity(host: host.host)
        do {
            let client = await services.clients.client(for: host)
            let login = try await client.viewerLogin()
            let repo = RepoRef(repository)
            let permission = try await client.openPullRequests(in: repo).viewerPermission?.lowercased() ?? "unknown"
            try await client.checkContentsAccess(in: repo)
            // The reads above passed, so a token that can't read its own user (an app's) still gets that answer.
            let writes: String
            do {
                writes = WriteAccess.describe(scopes: try await client.tokenScopes(), host: host.host)
            } catch {
                writes = "Whether the token may post shows at the first post."
            }
            return "\(login) can read pull requests and contents (\(permission) access). \(writes)"
        } catch {
            return error.localizedDescription
        }
    }

    func testConnection(_ host: GitHubHost) async -> String {
        guard let services else { return "PR Patrol hasn't finished starting." }
        await forgetGitHubIdentity(host: host.host)
        do {
            let client = await services.clients.client(for: host)
            let login = try await client.viewerLogin()
            let version = try await client.serverVersion()
            return "Signed in as \(login)." + (version.map { " GitHub Enterprise Server \($0)." } ?? "")
        } catch {
            return error.localizedDescription
        }
    }
}

// MARK: - Suggestions for agent settings

struct DetectedAgent: Equatable {
    var location: AgentLocation
    var capabilities: AgentCapabilities
}

extension AppModel {
    func knownModels(for agent: AgentKind) -> [String] {
        let configured = [config.agents[agent].orchestrator.model].compactMap { $0 }
            + config.agents[agent].modelSlugs.map(\.model)
        let fromHarnesses = library.entries.compactMap(\.harness).filter { $0.defaults.agent == agent }.compactMap(\.defaults.model)
        let listed = (detectedAgents[agent]?.capabilities.models ?? []) + (agent == .copilot ? Array(usedCopilotModels) : [])
        let adapter = AgentAdapters.adapter(for: agent)
        // The unpinned model is the empty choice, which suggestion menus already offer first.
        return Set(configured + fromHarnesses + adapter.fixedModels + listed)
            .filter { !$0.isEmpty && $0 != adapter.unpinnedModel }.sorted()
    }

    // MARK: Names

    /// A GitHub user's profile name, or the login when there's none.
    func displayName(_ login: String, host: String) -> String {
        profileNames[host.lowercased()]?[login.lowercased()] ?? login
    }

    /// "Name (@login)", or the login alone.
    func identity(_ login: String, host: String) -> String {
        let name = displayName(login, host: host)
        return name == login ? login : "\(name) (@\(login))"
    }

    private nonisolated static func prepare(
        _ stored: [PROverview], watched: Set<String>, limits: [String: Int], fallback: Int
    ) -> (overviews: [PROverview], stacks: [String: PRStack], logins: [String: Set<String>]) {
        let overviews = stored.map { stored in
            var overview = stored
            overview.talkToAuthorAfter = limits[overview.pr.repoKey] ?? fallback
            guard overview.pr.eligible, !watched.contains(overview.pr.repoKey) else { return overview }
            // No poll will update or close it, so as stored it would wait in Your Move for good.
            overview.pr.eligible = false
            overview.pr.exclusion = "its repository isn't watched"
            return overview
        }
        var stacks: [String: PRStack] = [:]
        for stack in PRStacks.find(in: overviews.map(\.pr)) {
            for member in stack.members { stacks[member.key] = stack }
        }
        return (overviews, stacks, loginsShown(overviews))
    }

    /// The people each host's pull requests show, by host.
    private nonisolated static func loginsShown(_ overviews: [PROverview]) -> [String: Set<String>] {
        var logins: [String: Set<String>] = [:]
        for pr in overviews.map(\.pr) {
            var people = [pr.author]
            if let detail = pr.detail {
                people += detail.comments.map(\.author) + detail.reviews.map(\.author)
                people += detail.threads.flatMap(\.comments).map(\.author) + [detail.closedBy].compactMap { $0 }
            }
            logins[pr.host.lowercased(), default: []].formUnion(people)
        }
        return logins
    }

    /// Looks up the names of logins not asked about yet this launch. Each is looked up on GitHub at most weekly,
    /// and one whose lookup failed is asked about again, a few minutes later at the earliest.
    func lookUpNames(_ logins: some Sequence<String>, host: String) {
        let host = host.lowercased()
        let fresh = Set(logins.map { $0.lowercased() }).filter { !namesAsked.contains("\(host)/\($0)") }
        guard let services, !fresh.isEmpty || profileNames[host] == nil,
              Date() >= namesRetryAfter[host] ?? .distantPast,
              let entry = config.github.hosts.first(where: { $0.host.lowercased() == host })
        else { return }
        let asked = fresh.map { "\(host)/\($0)" }
        namesAsked.formUnion(asked)
        Task {
            let client = await services.clients.client(for: entry)
            guard let lookup = try? await ProfileNames(store: services.state).refresh(fresh, host: host, client: client) else {
                namesAsked.subtract(asked)
                namesRetryAfter[host] = Date().addingTimeInterval(300)
                return
            }
            // Merged, not replaced: a lookup that overlapped this one read the store before this one wrote to it.
            var names = profileNames[host] ?? [:]
            for login in fresh.subtracting(lookup.unanswered) where lookup.names[login] == nil { names[login] = nil }
            names.merge(lookup.names) { _, new in new }
            profileNames[host] = names
            if !lookup.unanswered.isEmpty {
                namesAsked.subtract(lookup.unanswered.map { "\(host)/\($0)" })
                namesRetryAfter[host] = Date().addingTimeInterval(300)
            }
        }
    }

    /// Leaves Review Harnesses for a list of pull requests, for something that selects one: the detail column shows a
    /// pull request only there. The selected one stays listed in Sessions even before its session starts.
    func showPullRequests() {
        if sidebar == .harnesses { sidebar = .sessions }
    }

    func makeDefaultHarness(_ id: String) {
        update { $0.review.defaultHarness = id }
    }

    /// Renames a harness, and moves the settings and run history that name it to the new id.
    func renameHarness(_ id: String, to newID: String, name: String) async -> Bool {
        if newID != id {
            if await services?.runs.harnessInUse(id) == true {
                library.failure = "A review using \(id) is starting, queued or running. Rename it once that review ends."
                return false
            }
            if (try? await services?.state.hasRuns(harnessID: newID)) == true {
                library.failure = "Run history from a removed harness already uses the id \(newID). Choose another id."
                return false
            }
        }
        let shaBefore = try? library.store.sha256(of: id)
        guard library.rename(id, to: newID, name: name) else { return false }
        let shaAfter = try? library.store.sha256(of: newID)
        let config = config
        if newID != id, config.review.defaultHarness == id
            || config.repositories.contains(where: { $0.defaultHarness == id || $0.harnesses.contains(id) }) {
            update(failure: "The harness is now \(newID), but the settings that name \(id) couldn't be changed to match:") { config in
                if config.review.defaultHarness == id { config.review.defaultHarness = newID }
                for index in config.repositories.indices {
                    if config.repositories[index].defaultHarness == id { config.repositories[index].defaultHarness = newID }
                    config.repositories[index].harnesses = config.repositories[index].harnesses.map { $0 == id ? newID : $0 }
                }
            }
        }
        Task {
            do {
                try await services?.state.renameHarness(id, to: newID, shaBefore: shaBefore, shaAfter: shaAfter)
            } catch {
                await fail("The harness was renamed, but its run history still names \(id): \(error.localizedDescription)")
            }
            runsRevision += 1
            await reload()
        }
        return true
    }

    /// What an empty Model field sends.
    func unpinnedModel(for agent: AgentKind) -> String {
        AgentAdapters.adapter(for: agent).unpinnedModel
    }

    func modelNotice(for agent: AgentKind, model: String?) -> SettingNotice? {
        AgentAdapters.adapter(for: agent).modelNotice(model)
    }

    func effortProblem(for agent: AgentKind, model: String?, effort: String) -> String? {
        AgentAdapters.adapter(for: agent).effortProblem(effort, model: model)
    }

    /// Looks for each tool's CLI and reads what it accepts, again only where a different CLI is found.
    /// Settings → Tools looks afresh on Re-detect.
    func detectTools() async {
        guard let discovery = services?.discovery else { return }
        for agent in AgentKind.allCases {
            guard let location = try? await discovery.locate(agent, config: config.agents[agent]) else {
                detectedAgents[agent] = nil
                continue
            }
            // A model list the CLI cut short, as when signed out, is read again: signing in changes it and not the CLI.
            guard detectedAgents[agent]?.location != location || detectedAgents[agent]?.capabilities.modelsNote != nil
            else { continue }
            detectedAgents[agent] = DetectedAgent(location: location, capabilities: await discovery.capabilities(agent, location: location))
        }
        toolsDetected = true
    }

    /// The tools to choose between: the installed ones, and the one already chosen even if it isn't.
    /// How many pull requests turning autopilot on for a repository would review now.
    func autopilotBacklog(forRepositoryKey key: String) async -> Int {
        await services?.autopilot.backlog(inRepository: key) ?? 0
    }

    func toolChoices(selected: AgentKind?) -> [AgentKind] {
        AgentKind.allCases.filter { !toolsDetected || detectedAgents[$0] != nil || $0 == selected }
    }

    func toolLabel(_ agent: AgentKind) -> String {
        toolsDetected && detectedAgents[agent] == nil ? "\(agent.rawValue) (not installed)" : agent.rawValue
    }

    private func effortQuery(for agent: AgentKind, model: String?) -> EffortQuery {
        EffortQuery(model: model, capabilities: detectedAgents[agent]?.capabilities ?? .init(), config: config.agents[agent])
    }

    func knownEfforts(for agent: AgentKind, model: String?) -> [String] {
        AgentAdapters.adapter(for: agent).efforts(for: effortQuery(for: agent, model: model))
    }

    /// Nil until the CLI has been looked at, so that nothing is said about it before then.
    func effortNotice(for agent: AgentKind, model: String?, effort: String) -> SettingNotice? {
        guard detectedAgents[agent] != nil else { return nil }
        return AgentAdapters.adapter(for: agent).effortNotice(effort, for: effortQuery(for: agent, model: model))
    }

    func knownContexts(for agent: AgentKind) -> [String] {
        AgentAdapters.adapter(for: agent).knownContexts
    }
}
