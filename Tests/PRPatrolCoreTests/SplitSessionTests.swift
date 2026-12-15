import Foundation
import Testing
@testable import PRPatrolCore

private let sha1 = String(repeating: "1", count: 40)
private let sha2 = String(repeating: "2", count: 40)

@Suite struct SplitRulesTests {
    private let proposal = BriefSplit(reason: "r", parts: [.init(title: "A", groups: ["G1"]), .init(title: "B", groups: ["G2"])], prompt: "p")

    private func pr(_ number: Int = 1, mine: Bool = true, headRef: String = "feature", baseRef: String = "main", fork: Bool = false) -> PRRecord {
        let summary = PullRequestSummary(
            number: number, title: "t", author: "me", headOid: sha1, headRefName: headRef, baseRefName: baseRef,
            headRepository: fork ? "someone/repo" : "org/repo"
        )
        return PRRecord(ref: PRRef(repo: RepoRef(host: "github.com", owner: "org", name: "repo"), number: number), summary: summary,
                        eligibility: Eligibility(isMine: mine, exclusion: nil))
    }

    @Test func itIsOfferedOnlyOnTheUsersOwnPullRequestWithAProposalItsBranchAndNothingAboveIt() {
        let mine = pr()
        #expect(SplitSession.unavailable(pr: mine, proposal: proposal, prs: [mine], hasSession: false) == nil)
        #expect(SplitSession.unavailable(pr: pr(mine: false), proposal: proposal, prs: [], hasSession: false) == "Only your own pull request can be split.")
        #expect(SplitSession.unavailable(pr: mine, proposal: nil, prs: [], hasSession: false) == "The brief of its current content proposes no split.")
        #expect(SplitSession.unavailable(pr: pr(fork: true), proposal: proposal, prs: [], hasSession: false)?.contains("fork") == true)
        let above = pr(2, headRef: "next", baseRef: "feature")
        #expect(SplitSession.unavailable(pr: mine, proposal: proposal, prs: [mine, above], hasSession: false) == "#2 is stacked on it.")
        // Stacked on another itself is fine.
        let below = pr(3, headRef: "main-work", baseRef: "main")
        let onTop = pr(4, headRef: "feature", baseRef: "main-work")
        #expect(SplitSession.unavailable(pr: onTop, proposal: proposal, prs: [below, onTop], hasSession: false) == nil)
        #expect(SplitSession.unavailable(pr: mine, proposal: proposal, prs: [mine], hasSession: true) == "It has a session open. End it first.")
        #expect(SplitSession.unavailable(pr: mine, proposal: proposal, prs: [mine], hasSession: false, existing: ["feature-part-2"])
            == "`feature-part-2` already exists on GitHub, and PR Patrol names the parts itself. Delete or rename it first.")
        var closed = mine
        closed.state = .closed
        #expect(SplitSession.unavailable(pr: closed, proposal: proposal, prs: [], hasSession: false) == "It isn't open.")
    }

    @Test func onlyThePartNamesItMakesCountAsTheSplitsBranches() {
        let output = "\(sha1)\trefs/heads/feature-part-2\n\(sha2)\trefs/heads/feature-part-old\n\(sha2)\trefs/heads/feature-part-10\n"
        #expect(SplitSession.parts("feature", in: output) == ["feature-part-2": sha1, "feature-part-10": sha2])
    }

    @Test func theSessionPushesTheOriginalWithALeaseOnItsHeadAndEachNewBranchOnlyIfItDoesntExist() {
        let target = PushTarget(url: "https://github.com/org/repo.git", branch: "feature")
        var p = BranchSessionPrompt.Parameters(
            repository: "org/repo", number: 7, author: "me", isMine: true, viewer: "me", worktree: "/w", branch: "feature",
            tip: sha1, headSha: sha1, mergeBase: "m3rge", containsHead: true, reused: false, push: target, pushProblem: nil,
            baseRef: "main", baseSha: "b4se", status: nil
        )
        p.proposedParts = 3
        let prompt = BranchSessionPrompt.render(p, kind: .split)
        #expect(prompt.hasPrefix("# Split pull request #7 into a stack"))
        #expect(prompt.contains("## 2. Grill me"))
        #expect(prompt.contains("`git diff --quiet \(sha1) <top>`"))
        #expect(prompt.contains("(Split into Stack session, version \(BranchSessionPrompt.contractVersion))"))
        #expect(prompt.contains(
            "`git push --force-with-lease='refs/heads/feature:\(sha1)' 'https://github.com/org/repo.git' 'refs/heads/feature:refs/heads/feature'`"
        ))
        for part in 2...3 {
            #expect(prompt.contains(
                "`git push --force-with-lease='refs/heads/feature-part-\(part):' 'https://github.com/org/repo.git' 'refs/heads/feature-part-\(part):refs/heads/feature-part-\(part)'`"
            ))
        }
        #expect(!prompt.contains("feature-part-4:"))
        #expect(BranchSessionPrompt.path(for: .split) == ".prpatrol/split.md")
        #expect(SessionKind.of(runID: "split-123") == .split)
    }

    private func file(_ parts: [(String, String)]) -> Data {
        let entries = parts.map { #"{"branch":"\#($0.0)","head":"\#($0.1)","title":"T \#($0.0)","description":"d"}"# }
        return Data(#"{"schemaVersion":1,"parts":[\#(entries.joined(separator: ","))]}"#.utf8)
    }

    @Test func theFileMustNameThePartsAsPRPatrolDoesWithFullHeads() throws {
        let good = try SplitFile.parse(file([("feature", sha1), ("feature-part-2", sha2)]), original: "feature")
        #expect(good.parts.map(\.branch) == ["feature", "feature-part-2"])
        let cases: [(Data, String)] = [
            (file([("feature", sha1)]), "two parts or more"),
            (file([("other", sha1), ("feature-part-2", sha2)]), "parts[0]: branch must be feature."),
            (file([("feature", sha1), ("feature-part-3", sha2)]), "parts[1]: branch must be feature-part-2."),
            (file([("feature", "abc"), ("feature-part-2", sha2)]), "parts[0]: head must be a full commit id."),
            (Data("[]".utf8), "isn't in the format"),
        ]
        for (data, expected) in cases {
            #expect(throws: RunError.self, "\(expected)") { try SplitFile.parse(data, original: "feature") }
            do {
                _ = try SplitFile.parse(data, original: "feature")
            } catch {
                #expect(error.localizedDescription.contains(expected), "\(error.localizedDescription)")
            }
        }
    }

    @Test func tokensDontReachGitHubAndATitleIsOneLine() throws {
        let token = "ghp_" + String(repeating: "a", count: 36)
        let data = Data(#"{"schemaVersion":1,"parts":[{"branch":"feature","head":"\#(sha1)","title":"One\ntwo","description":"\#(token)"},{"branch":"feature-part-2","head":"\#(sha2)","title":"B","description":""}]}"#.utf8)
        let parsed = try SplitFile.parse(data, original: "feature")
        #expect(parsed.parts[0].title == "One two")
        #expect(!parsed.parts[0].description.contains(token))
    }

    @Test func whatTheChecksFoundBecomesWarningsOrStopsCreation() {
        let file = SplitFile(parts: [
            .init(branch: "feature", head: sha1, title: "A", description: ""),
            .init(branch: "feature-part-2", head: sha2, title: "B", description: ""),
            .init(branch: "feature-part-3", head: sha2, title: "C", description: ""),
        ])
        let other = String(repeating: "3", count: 40)
        let check = SplitGitCheck(
            heads: ["feature": sha1, "feature-part-2": other], notOnBelow: ["feature-part-2"], treeDifference: " a.txt | 2 +-"
        )
        let result = SplitResult.make(file: file, check: check, pr: pr(), startHead: sha1, policy: SafeguardPolicy())
        #expect(result.parts.map(\.head) == [sha1, other, sha2])
        #expect(result.blocked == "`feature-part-3` isn't on GitHub. Push, then check again.")
        #expect(result.warnings.count == 3)
        #expect(result.warnings[0].hasPrefix("`feature-part-2` is at 3333333 on GitHub, not 2222222"))
        #expect(result.warnings[1] == "Part 2, `feature-part-2`, isn't built on part 1: it doesn't contain that part's head.")
        #expect(result.warnings[2].contains("a.txt | 2 +-"))
    }

    @Test func theAgentsTitlesAndDescriptionsAreMadeSafeBeforeTheSheetShowsThem() throws {
        let marker = "<!-- prpatrol:v1 run=r id=F1 fp=x -->"
        let text = "@octocat [a](http://x.test) ![t](https://x.test/p.png) <img src=\"https://x.test/q.png\"> \(marker)"
        let data = try JSONEncoder().encode(SplitFile(parts: [
            .init(branch: "feature", head: sha1, title: "T @octocat \(marker)", description: text),
            .init(branch: "feature-part-2", head: sha2, title: String(repeating: "@a ", count: 85), description: ""),
        ]))
        let file = try SplitFile.parse(data, original: "feature")
        let check = SplitGitCheck(heads: ["feature": sha1, "feature-part-2": sha2])
        let result = SplitResult.make(file: file, check: check, pr: pr(), startHead: sha1, policy: SafeguardPolicy(mentions: false))
        let first = result.parts[0]
        #expect(first.title == "T @\u{200B}octocat <!-- (prpatrol):v1 run=r id=F1 fp=x -->")
        #expect(first.description.contains("@\u{200B}octocat") && !first.description.contains("@octocat"))
        #expect(!first.description.contains("http://x.test") && !first.description.contains("p.png") && !first.description.contains("<img"))
        #expect(Marker.all(first.title + first.description).isEmpty)
        // The zero-width spaces can't push a title past GitHub's limit.
        #expect(result.parts[1].title.count == SplitFile.titleLimit)
        #expect(result.safeguards.mentions == 87 && result.safeguards.links == 1 && result.safeguards.images == 2)
        #expect(result.safeguards.summary != nil)

        // With mentions allowed, a title keeps them; the marker is still broken.
        let open = SplitResult.make(file: file, check: check, pr: pr(), startHead: sha1, policy: SafeguardPolicy())
        #expect(open.parts[0].title == "T @octocat <!-- (prpatrol):v1 run=r id=F1 fp=x -->")
    }

    @Test func aSessionWithoutTheFileSaysWhatItPushed() {
        #expect(SplitEnding.nothing(pushed: [:]).notice(number: 4)
            == "The Split into Stack session on #4 ended without writing split.json, so nothing was created. It pushed no new branches.")
        #expect(SplitEnding.nothing(pushed: ["feature-part-10": sha2, "feature-part-2": sha1]).notice(number: 4)?
            .hasSuffix("On GitHub: `feature-part-2` at 1111111, `feature-part-10` at 2222222.") == true)
    }
}

@Suite(.serialized) struct SplitSessionTests {
    private struct World {
        let run: RunWorld
        let splitter: StackSplitter
        var fixWorktree: URL { run.remote.paths.fixWorktree(for: PRRef(repo: run.remote.repo, number: 1)) }

        init(mine: Bool = true, propose: Bool = true) async throws {
            run = try await RunWorld()
            try await run.state.modifyPR(run.key()) {
                $0.isMine = mine
                $0.headRepository = "org/repo"
            }
            try await run.fake(propose ? "split" : "ok")
            let id = try await run.headless()
            _ = try await run.wait(id)
            try await run.idle()
            splitter = StackSplitter(
                paths: run.remote.paths, state: run.state, config: run.config, clients: MockClients(mock: run.github), mirrors: run.remote.mirrors
            )
        }

        /// Makes the split's branches on the remote, as a session would push them: part 1 empty, part 2 holding the change.
        func pushParts(part2: String = "changed 1\n", part2OnPart1: Bool = true) async throws -> (String, String) {
            let remote = run.remote
            try await remote.run("checkout", "--quiet", "-B", "feature", "main")
            let first = try await remote.commit("part 1")
            try await remote.run("checkout", "--quiet", "-B", "feature-part-2", part2OnPart1 ? "feature" : "main")
            try await remote.write(["a.txt": part2])
            let second = try await remote.commit("part 2")
            try await remote.run("checkout", "--quiet", "main")
            return (first, second)
        }

        func write(_ parts: [(String, String)]) throws {
            let entries = parts.map { #"{"branch":"\#($0.0)","head":"\#($0.1)","title":"T","description":"d"}"# }
            try SafeDirectory(fixWorktree).write(Data(#"{"schemaVersion":1,"parts":[\#(entries.joined(separator: ","))]}"#.utf8), to: SplitSession.resultPath)
        }
    }

    @Test func theSessionOpensOnTheBranchWithTheProposalAndThePushCommands() async throws {
        let world = try await World()
        #expect(await world.splitter.unavailable(prKey: world.run.key(), hasSession: false) == nil)
        let launch = try await world.run.coordinator.startSplit(prKey: world.run.key())
        #expect(launch.directory == world.fixWorktree)
        #expect(launch.arguments.first == SplitSession.initialPrompt)
        #expect(!launch.arguments.contains("Bash(git push:*)"))
        #expect(await world.run.coordinator.openSessions().map(\.kind) == [.split])

        let prompt = try #require(try SafeDirectory(world.fixWorktree).read(SplitSession.promptPath, limit: 1_000_000))
        let text = String(decoding: prompt, as: UTF8.self)
        #expect(text.contains("'refs/heads/feature-part-2:'"))
        let context = try #require(try SafeDirectory(world.fixWorktree).read(SplitSession.proposalPath, limit: 1_000_000))
        let json = String(decoding: context, as: UTF8.self)
        #expect(json.contains("\"branch\" : \"feature-part-2\"") && json.contains("Split this into two pull requests"))
        await world.run.coordinator.terminalEnded(runID: launch.runID, exitStatus: 0)
    }

    @Test func itIsRefusedWhenAPartsBranchExistsOrNoSplitIsProposed() async throws {
        let world = try await World()
        try await world.run.remote.run("branch", "feature-part-2", "main")
        let reason = await world.splitter.unavailable(prKey: world.run.key(), hasSession: false)
        #expect(reason?.hasPrefix("`feature-part-2` already exists on GitHub") == true)
        await #expect(throws: RunError.self) { try await world.run.coordinator.startSplit(prKey: world.run.key()) }
        #expect(await world.run.coordinator.openSessions().isEmpty)

        let none = try await World(propose: false)
        #expect(await none.splitter.unavailable(prKey: none.run.key(), hasSession: false) == "The brief of its current content proposes no split.")
        let theirs = try await World(mine: false)
        await #expect(throws: RunError.self) { try await theirs.run.coordinator.startSplit(prKey: theirs.run.key()) }
    }

    @Test func aStackThatHoldsTheOriginalsCodeIsReadyToCreate() async throws {
        let world = try await World()
        let launch = try await world.run.coordinator.startSplit(prKey: world.run.key())
        let (first, second) = try await world.pushParts()
        try world.write([("feature", first), ("feature-part-2", second)])
        await world.run.coordinator.terminalEnded(runID: launch.runID, exitStatus: 0)

        guard case .ready(let result) = try await world.splitter.ended(prKey: world.run.key()) else {
            Issue.record("not ready")
            return
        }
        #expect(result.parts.map(\.branch) == ["feature", "feature-part-2"])
        #expect(result.parts.map(\.head) == [first, second])
        #expect(result.warnings.isEmpty, "\(result.warnings)")
        #expect(result.blocked == nil)
    }

    @Test func lostCodeAndAPartNotOnTheOneBelowAreWarnings() async throws {
        let world = try await World()
        let launch = try await world.run.coordinator.startSplit(prKey: world.run.key())
        let (first, second) = try await world.pushParts(part2: "something else\n", part2OnPart1: false)
        try world.write([("feature", first), ("feature-part-2", second)])
        await world.run.coordinator.terminalEnded(runID: launch.runID, exitStatus: 0)

        guard case .ready(let result) = try await world.splitter.ended(prKey: world.run.key()) else {
            Issue.record("not ready")
            return
        }
        #expect(result.warnings.contains("Part 2, `feature-part-2`, isn't built on part 1: it doesn't contain that part's head."))
        #expect(result.warnings.contains { $0.hasPrefix("The top part's code isn't the original's") && $0.contains("a.txt") })
    }

    private func ready(_ world: World) async throws -> SplitResult {
        let launch = try await world.run.coordinator.startSplit(prKey: world.run.key())
        let (first, second) = try await world.pushParts()
        try world.write([("feature", first), ("feature-part-2", second)])
        await world.run.coordinator.terminalEnded(runID: launch.runID, exitStatus: 0)
        guard case .ready(let result) = try await world.splitter.ended(prKey: world.run.key()) else { throw RunError("not ready") }
        return result
    }

    @Test func createOpensEachPartOnTheOneBelowThenUpdatesTheOriginal() async throws {
        let world = try await World()
        var result = try await ready(world)
        #expect(await world.splitter.pending(prKey: world.run.key()))
        result.parts[0].title = "Part one"
        result.parts[1].description = "Edited."
        // What the user typed in the sheet is sent byte for byte.
        result.parts[1].title = "By @octocat"
        try await world.run.config.update { $0.review.allowMentions = false }
        let (done, failure) = await world.splitter.create(result)
        #expect(failure == nil)
        let created = await world.run.github.createdPullRequests
        #expect(created.count == 1 && created.first?.title == "By @octocat")
        #expect(created.first?.head == "feature-part-2" && created.first?.base == "feature" && created.first?.draft == false)
        #expect(created.first?.body == "Edited.\n\n---\n\nPart 2 of 2, split from #1.")
        let updated = await world.run.github.updatedPullRequests
        #expect(updated.map(\.number) == [1] && updated.first?.title == "Part one")
        #expect(updated.first?.body == "d\n\n---\n\nPart 1 of 2. The rest of the stack: #101 (part 2).")
        #expect(done.isDone && done.created == ["feature-part-2": 101])
        #expect(!(await world.splitter.pending(prKey: world.run.key())))
        // Opened again, it knows what was made.
        guard case .ready(let again) = try await world.splitter.ended(prKey: world.run.key()) else { throw RunError("not ready") }
        #expect(again.isDone)
    }

    @Test func aFailureStopsCreationWithGitHubsWordsAndRetryCarriesOn() async throws {
        let world = try await World()
        let result = try await ready(world)
        await world.run.github.set(createErrors: [.validationFailed("A pull request already exists for org:feature-part-2.")])
        let (stopped, failure) = await world.splitter.create(result)
        #expect(failure?.contains("A pull request already exists") == true)
        #expect(stopped.created.isEmpty && !stopped.originalUpdated)
        #expect(await world.run.github.updatedPullRequests.isEmpty)
        #expect(await world.splitter.pending(prKey: world.run.key()))

        let (done, retried) = await world.splitter.create(stopped)
        #expect(retried == nil && done.isDone)
        #expect(await world.run.github.createdPullRequests.count == 1)
    }

    @Test func aPartCreatedBeforeAFailureIsntCreatedAgain() async throws {
        let world = try await World()
        let part = { (index: Int, branch: String) in
            SplitResult.Part(index: index, branch: branch, head: sha1, title: "T\(index)", description: "")
        }
        let result = SplitResult(
            prKey: world.run.key(), number: 1, baseRef: "main", isDraft: false, startHead: sha1,
            parts: [part(1, "feature"), part(2, "feature-part-2"), part(3, "feature-part-3")], warnings: [], blocked: nil
        )
        await world.run.github.set(createErrors: [nil, .validationFailed("Validation Failed")])
        let (stopped, failure) = await world.splitter.create(result)
        #expect(failure != nil && stopped.created == ["feature-part-2": 101])
        let (done, _) = await world.splitter.create(stopped)
        #expect(done.created == ["feature-part-2": 101, "feature-part-3": 102])
        let created = await world.run.github.createdPullRequests
        #expect(created.map(\.head) == ["feature-part-2", "feature-part-3"])
        #expect(created.map(\.base) == ["feature", "feature-part-2"])
        #expect(created.last?.body == "Part 3 of 3, split from #1.")
        #expect(await world.run.github.updatedPullRequests.first?.body == "Part 1 of 3. The rest of the stack: #101 (part 2) and #102 (part 3).")
    }

    @Test func nothingIsCreatedForABlockedSplitOrSomeoneElsesPullRequest() async throws {
        let world = try await World()
        var result = try await ready(world)
        result.blocked = "`feature-part-2` isn't on GitHub."
        #expect(await world.splitter.create(result).failure == "`feature-part-2` isn't on GitHub.")
        result.blocked = nil
        result.parts[0].title = " "
        #expect(await world.splitter.create(result).failure == "#1 needs a title.")
        result.parts[0].title = "T"
        try await world.run.state.modifyPR(world.run.key()) { $0.isMine = false }
        #expect(await world.splitter.create(result).failure == "#1 is no longer your open pull request.")
        #expect(await world.run.github.createdPullRequests.isEmpty)
    }

    @Test func withoutTheFileItSaysWhatWasPushedAndABadFileSaysWhy() async throws {
        let world = try await World()
        let launch = try await world.run.coordinator.startSplit(prKey: world.run.key())
        let (_, second) = try await world.pushParts()
        await world.run.coordinator.terminalEnded(runID: launch.runID, exitStatus: 0)
        #expect(try await world.splitter.ended(prKey: world.run.key()) == .nothing(pushed: ["feature-part-2": second]))

        try SafeDirectory(world.fixWorktree).write(Data("{}".utf8), to: SplitSession.resultPath)
        guard case .invalid = try await world.splitter.ended(prKey: world.run.key()) else {
            Issue.record("not invalid")
            return
        }
    }
}
