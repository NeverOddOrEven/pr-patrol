import Foundation
import Testing
@testable import PRPatrolCore

func stackedPR(_ number: Int, head: String, base: String = "main", owner: String = "org", repo: String = "repo") -> PRRecord {
    let ref = PRRef(repo: RepoRef(host: "github.com", owner: owner, name: repo), number: number)
    return PRRecord(
        ref: ref,
        summary: PullRequestSummary(
            number: number, title: "PR \(number)", author: "a", headRefName: head, baseRefName: base,
            headRepository: "\(owner)/\(repo)"
        ),
        eligibility: Eligibility(isMine: false, exclusion: nil)
    )
}

@Suite struct StackRequestTests {
    @Test func aPullRequestIsToldAboutWhatIsUnderAndOverItButNotItsSideBranches() throws {
        // 1 ← 2 ← 3, and 4 also on 1.
        let prs = [
            stackedPR(1, head: "a"), stackedPR(2, head: "b", base: "a"), stackedPR(3, head: "c", base: "b"),
            stackedPR(4, head: "d", base: "a"), stackedPR(5, head: "alone"),
        ]
        let middle = try #require(StackRequest.make(for: prs[1], among: prs))
        #expect(middle.number == 2)
        #expect(middle.members.map(\.pr.number) == [1, 2, 3])
        #expect(middle.members.map(\.relation) == [.below, .this, .above])
        #expect(middle.members.map(\.parent) == [nil, 1, 2])

        let bottom = try #require(StackRequest.make(for: prs[0], among: prs))
        #expect(bottom.members.map(\.pr.number) == [1, 2, 3, 4])
        #expect(bottom.members.map(\.relation) == [.this, .above, .above, .above])

        #expect(StackRequest.make(for: prs[4], among: prs) == nil)
    }

    @Test func aFixInOneBranchNamesTheBranchesWithoutIt() throws {
        let prs = [
            stackedPR(1, head: "a"), stackedPR(2, head: "b", base: "a"), stackedPR(3, head: "c", base: "b"),
            stackedPR(4, head: "d", base: "a"),
        ]
        let stack = try #require(StackRequest.make(for: prs[0], among: prs)).preview
        #expect(stack.branches(without: 3) == [4])
        #expect(stack.branches(without: 2) == [4])
        #expect(stack.branches(without: 4) == [2])
        #expect(stack.isAbove(3))
        #expect(!stack.isAbove(1))

        let chain = try #require(StackRequest.make(for: prs[1], among: prs)).preview
        #expect(chain.branches(without: 3).isEmpty)
    }

    @Test func aLongDescriptionIsShortened() throws {
        var prs = [stackedPR(1, head: "a"), stackedPR(2, head: "b", base: "a")]
        prs[1].detail = PullRequestDetail(number: 2, body: String(repeating: "x", count: 5_000))
        let stack = try #require(StackRequest.make(for: prs[0], among: prs)).preview
        #expect(stack.members[1].description.count == StackRequest.descriptionLimit + 1)
    }
}

@Suite struct StackContractTests {
    private func parameters(_ stack: StackContext?) -> PromptRenderer.Parameters {
        var parameters = PromptRenderer.Parameters.sample
        parameters.stack = stack
        return parameters
    }

    @Test func onlyAStackedReviewIsToldAboutTheStack() throws {
        let harness = Harness(id: "h", name: "H", body: "Do the review.")
        let plain = PromptRenderer.render(harness, parameters(nil))
        #expect(!plain.contains("## The stack"))
        #expect(!plain.contains("laterInStack"))

        let prs = [stackedPR(1, head: "a"), stackedPR(2, head: "b", base: "a"), stackedPR(3, head: "c", base: "b")]
        let stack = try #require(StackRequest.make(for: prs[1], among: prs)).preview
        let stacked = PromptRenderer.render(harness, parameters(stack))
        #expect(stacked.contains("## The stack"))
        #expect(stacked.contains("This pull request is 2 of 3 in a stack"))
        #expect(stacked.contains("Stacked on this one: #3."))
        #expect(stacked.contains("\"laterInStack\""))
        #expect(stacked.contains("\"status\": \"fixed_later\""))
        // The section sits in the contract, after the footer, with the context and ahead of the rules.
        let footer = try #require(stacked.range(of: PromptRenderer.footer))
        let section = try #require(stacked.range(of: "## The stack"))
        let rules = try #require(stacked.range(of: "## Rules"))
        #expect(footer.upperBound < section.lowerBound)
        #expect(section.lowerBound < rules.lowerBound)
        #expect(stacked.hasPrefix(PromptRenderer.header))
    }

    @Test func theTopOfAStackIsToldNothingIsAboveIt() throws {
        let prs = [stackedPR(1, head: "a"), stackedPR(2, head: "b", base: "a")]
        let stack = try #require(StackRequest.make(for: prs[1], among: prs)).preview
        let prompt = PromptRenderer.render(Harness(id: "h", name: "H", body: "Review."), parameters(stack))
        #expect(prompt.contains("No pull request is stacked on this one"))
    }
}

@Suite struct StackWorktreeTests {
    @Test func aReviewGetsThePatchesOfThePullRequestsAboveIt() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["f.txt": "one\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["f.txt": "two\n"])
        try await remote.run("checkout", "--quiet", "-B", "pr-2", "pr-1")
        try await remote.write(["f.txt": "three\n", "g.txt": "new\n"])
        try await remote.commit("PR 2")
        try await remote.publish(2)
        try await remote.run("checkout", "--quiet", "main")

        let prs = [stackedPR(1, head: "pr-1"), stackedPR(2, head: "pr-2", base: "pr-1"), stackedPR(3, head: "pr-3", base: "pr-2")]
        let request = try #require(StackRequest.make(for: prs[0], among: prs))
        let prepared = try await remote.worktrees.prepare(
            PRRef(repo: remote.repo, number: 1), host: remote.host, context: remote.context(1), threads: [], stack: request
        )
        let stack = try #require(prepared.stack)
        #expect(stack.members.map(\.number) == [1, 2, 3])
        #expect(stack.members[1].patch == "stack/pr-2.patch")
        #expect(stack.members[1].headSha != nil)
        // #3 has no head to fetch: it is described, with no patch, and the review still starts.
        #expect(stack.members[2].patch == nil)
        #expect(stack.members[2].note?.contains("couldn't be fetched") == true)
        #expect(stack.upstack.map(\.top) == [3])
        #expect(stack.upstack.first?.patch == nil)

        let context = prepared.url.appending(path: ".prpatrol/context")
        let own = try String(contentsOf: context.appending(path: "stack/pr-2.patch"), encoding: .utf8)
        #expect(own.contains("-two") && own.contains("+three") && own.contains("g.txt"))
        let written = try JSONDecoder().decode(StackContext.self, from: Data(contentsOf: context.appending(path: "stack.json")))
        #expect(written == stack)
    }

    @Test func theEndOfTheStackIsDiffedFromThisHead() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["f.txt": "one\n"])
        try await remote.commit("base")
        try await remote.openPR(1, files: ["f.txt": "two\n"])
        try await remote.run("checkout", "--quiet", "-B", "pr-2", "pr-1")
        try await remote.write(["f.txt": "three\n"])
        try await remote.commit("PR 2")
        try await remote.publish(2)
        try await remote.run("checkout", "--quiet", "main")

        let prs = [stackedPR(1, head: "pr-1"), stackedPR(2, head: "pr-2", base: "pr-1")]
        let prepared = try await remote.worktrees.prepare(
            PRRef(repo: remote.repo, number: 1), host: remote.host, context: remote.context(1), threads: [],
            stack: StackRequest.make(for: prs[0], among: prs)
        )
        #expect(prepared.stack?.upstack == [.init(top: 2, patch: "stack/upstack-2.patch", note: nil)])
        let upstack = try String(
            contentsOf: prepared.url.appending(path: ".prpatrol/context/stack/upstack-2.patch"), encoding: .utf8
        )
        #expect(upstack.contains("-two") && upstack.contains("+three"))
    }
}

@Suite struct StackRunTests {
    /// PR 2 stacked on PR 1, on the branches `openPR` made for them.
    private func stacked() async throws -> RunWorld {
        let world = try await RunWorld(prs: [1, 2])
        for number in [1, 2] {
            var record = try #require(try await world.state.pr(world.key(number)))
            record.headRef = "pr-\(number)"
            record.headRepository = world.remote.repo.fullName
            if number == 2 { record.baseRef = "pr-1" }
            try await world.state.save(record)
        }
        return world
    }

    @Test func aReviewOfAStackedPullRequestIsToldAboutTheStack() async throws {
        let world = try await stacked()
        let run = try await world.wait(try await world.headless(1))
        #expect(run.stackAware == true)
        let directory = world.directory(run.id)
        let prompt = try String(contentsOf: directory.appending(path: "prompt.md"), encoding: .utf8)
        #expect(prompt.contains("## The stack"))
        let stack = try JSONDecoder().decode(StackContext.self, from: Data(contentsOf: directory.appending(path: "context/stack.json")))
        #expect(stack.above.map(\.number) == [2])
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "context/stack/pr-2.patch").path))
        // Retrying repeats the choice.
        #expect(RunRequest(repeating: run).stackAware == true)
    }

    @Test func theRepositoryOrTheRunCanTurnItOff() async throws {
        let world = try await stacked()
        let chosen = try await world.coordinator.start(RunRequest(
            prKey: world.key(1), overrides: SettingsOverride(mode: .headless), stackAware: false, attended: false
        )).runID
        let first = try await world.wait(chosen)
        #expect(first.stackAware == false)
        #expect(!FileManager.default.fileExists(atPath: world.directory(first.id).appending(path: "context/stack.json").path))

        try await world.config.update { $0.repositories[0].stackAware = false }
        let second = try await world.wait(try await world.headless(1))
        #expect(second.stackAware == false)
        let prompt = try String(contentsOf: world.directory(second.id).appending(path: "prompt.md"), encoding: .utf8)
        #expect(!prompt.contains("## The stack"))
    }

    @Test func aPullRequestOnItsOwnIsntToldAboutAStack() async throws {
        let world = try await RunWorld()
        let run = try await world.wait(try await world.headless(1))
        #expect(run.stackAware == true)
        #expect(!FileManager.default.fileExists(atPath: world.directory(run.id).appending(path: "context/stack.json").path))
    }
}

@Suite struct StackConfigTests {
    @Test func stackAwarenessIsOnUnlessARepositoryTurnsItOff() throws {
        let config = try ConfigCodec.decode("""
        repositories:
          - name: o/on
          - name: o/off
            stackAware: false
        """)
        #expect(config.repositories.map(\.stackAware) == [true, false])
        #expect(try ConfigCodec.decode(ConfigCodec.encode(config)) == config)
    }
}

@Suite struct ReviewStackPlanTests {
    @Test func reviewStackTakesTheEligibleMembersAndSaysWhyTheOthersArentReviewed() throws {
        var prs = [stackedPR(1, head: "a"), stackedPR(2, head: "b", base: "a"), stackedPR(3, head: "c", base: "b")]
        prs[1].eligible = false
        prs[1].exclusion = "missing label ready for review"
        let overviews = prs.map { PROverview(pr: $0, unseen: [], latestRun: nil, trackedThreads: []) }
        let stack = try #require(PRStacks.find(in: prs).first)
        let plan = stack.reviewPlan(among: overviews)
        #expect(plan.choices.map(\.key) == [prs[0].key, prs[2].key])
        #expect(plan.chosen == [prs[0].key, prs[2].key])
        #expect(plan.skipped.map(\.key) == [prs[1].key])
        #expect(plan.skipped.map(\.reason) == ["not eligible: missing label ready for review"])
    }

    @Test func anApprovedMemberIsOfferedButNotChosen() throws {
        var prs = [stackedPR(1, head: "a"), stackedPR(2, head: "b", base: "a"), stackedPR(3, head: "c", base: "b")]
        // Mine, approved by its reviewers; someone else's, approved by me.
        prs[0].isMine = true
        prs[0].reviewDecision = "APPROVED"
        prs[1].detail = PullRequestDetail(number: 2, reviews: [
            SubmittedReview(id: "r", databaseId: 1, author: "me", body: "", state: "APPROVED", submittedAt: Date(), url: ""),
        ])
        let overviews = prs.map { PROverview(pr: $0, unseen: [], latestRun: nil, trackedThreads: [], viewer: "me") }
        let plan = try #require(PRStacks.find(in: prs).first).reviewPlan(among: overviews)
        #expect(plan.choices.map(\.chosen) == [false, false, true])
        #expect(plan.choices.map(\.note) == ["Approved", "Approved", nil])
        #expect(plan.chosen == [prs[2].key])
    }

    @Test func fixStackChoosesTheMembersWithOpenFeedbackAndOffersTheRest() throws {
        var prs = [stackedPR(1, head: "a"), stackedPR(2, head: "b", base: "a"), stackedPR(3, head: "c", base: "b")]
        let open = ReviewThread(id: "T", isResolved: false, isOutdated: false, path: "a.txt", line: 1, comments: [])
        prs[0].detail = PullRequestDetail(number: 1, threads: [open, open])
        prs[1].detail = PullRequestDetail(number: 2)
        prs[2].state = .merged
        let overviews = prs.map { PROverview(pr: $0, unseen: [], latestRun: nil, trackedThreads: []) }
        let plan = try #require(PRStacks.find(in: prs.map { var pr = $0; pr.state = .open; return pr }).first)
            .fixPlan(among: overviews)
        #expect(plan.choices.map(\.key) == [prs[0].key, prs[1].key])
        #expect(plan.choices.map(\.chosen) == [true, false])
        #expect(plan.choices.map(\.note) == ["2 open comments", "No open feedback"])
        #expect(plan.skipped.map(\.reason) == ["not open"])
    }
}
