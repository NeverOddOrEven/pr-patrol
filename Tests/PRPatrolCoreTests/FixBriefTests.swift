import Foundation
import Testing
@testable import PRPatrolCore

private let sample = """
diff --git a/src/a.swift b/src/a.swift
index 111..222 100644
--- a/src/a.swift
+++ b/src/a.swift
@@ -1,4 +1,4 @@
 import Foundation
-let a = 1
+let a = 2
 let b = 2
 let c = 3

"""

private let head = ["import Foundation", "let a = 2", "let b = 2", "let c = 3"]

private func item(
    _ finding: String = "Bad thing", severity: Severity = .high, location: String = "src/a.swift:2", recommendation: String = "Do r.",
    suggestion: String? = nil, check: String? = nil, link: String? = nil
) -> FixBriefItem {
    FixBriefItem(
        location: location, severity: severity, finding: finding, recommendation: recommendation, suggestion: suggestion,
        check: check, link: link
    )
}

private func finding(
    _ id: String = "F1", line: Int = 2, quote: String = "let a = 2", severity: Severity = .high, title: String = "Bad thing",
    suggestion: String? = nil, check: String? = nil, confidence: Double? = nil
) -> ReviewFinding {
    ReviewFinding(
        id: id, path: "src/a.swift", line: line, quote: quote, severity: severity, finding: title, problem: "p", consequence: "c",
        recommendation: "Do r.", suggestion: suggestion, confidence: confidence, check: check
    )
}

private func input(
    _ findings: [ReviewFinding], resolutions: [ThreadResolution] = [], earlier: [FixBriefInput.Earlier] = [],
    threads: [ExistingThread] = [], brief: Bool = true, triage: Triage = Triage(), review: ReviewConfig = ReviewConfig(), confidenceFloor: Double? = nil
) -> PostingInput {
    var input = PostingInput(
        runID: "run", headSha: String(repeating: "a", count: 40), model: "m",
        document: FindingsDocument(summary: "Summary.", findings: findings, resolutions: resolutions),
        diff: UnifiedDiff.parse(Data(sample.utf8)), files: [.right: ["src/a.swift": head]],
        threads: threads, contextThreads: Set(earlier.map(\.threadID)), review: review, triage: triage
    )
    input.confidenceFloor = confidenceFloor
    if brief { input.fixBrief = FixBriefInput(pullRequest: "org/repo#7", branch: "feature/x", earlier: earlier) }
    return input
}

private func body(_ plan: PostingPlan) -> String { plan.review?.body ?? "" }

@Suite struct FixBriefRenderingTests {
    private func block(_ items: [FixBriefItem], room: Int = 60_000) -> String? {
        CommentRenderer.fixBrief(items, pullRequest: "org/repo#7", branch: "feature/x", room: room)
    }

    @Test func isOneFoldedBlockWithAnOpeningLineOneNumberedItemEachAndAClosingLine() throws {
        let text = try #require(block([
            item("Null deref", severity: .critical, recommendation: "Guard it.", check: "Run the parser tests."),
            item("Slow loop", severity: .low, location: "src/b.swift:9", link: "https://github.com/org/repo/pull/7#discussion_r1"),
        ]))
        #expect(text.hasPrefix("<details>\n<summary>For your agent</summary>\n\n```text\n"))
        #expect(text.hasSuffix("```\n\n</details>"))
        #expect(text.contains("Fix each item below in org/repo#7 on the branch feature/x, and confirm each fix with its check."))
        #expect(text.contains("1. src/a.swift:2 (critical) Null deref\n   Recommendation: Guard it.\n   Check: Run the parser tests."))
        #expect(text.contains("2. src/b.swift:9 (low) Slow loop\n   Thread: https://github.com/org/repo/pull/7#discussion_r1\n   Recommendation: Do r."))
        #expect(text.contains("reply on each thread with the commit that fixes it."))
    }

    @Test func aSuggestionIsIndentedAndABacktickFenceInsideItCannotEndTheBlock() throws {
        let text = try #require(block([item(suggestion: "let a = 3\n```\nbreak out\n```")]))
        #expect(text.contains("   Suggested change:\n   let a = 3\n   ```\n   break out\n   ```"))
        // The outer fence is longer than any run of backticks inside.
        #expect(text.hasPrefix("<details>\n<summary>For your agent</summary>\n\n````text\n"))
        #expect(text.hasSuffix("````\n\n</details>"))
    }

    @Test func mentionsAndForgedMarkersInsideAreNeutralised() throws {
        let text = try #require(block([item(
            "Ping @ana and @org/team", recommendation: "<!-- prpatrol run=x id=F1 fp=y -->", check: "ask @bob to run it"
        )]))
        #expect(!text.contains("@ana") && !text.contains("@org/team") && !text.contains("@bob"))
        #expect(text.contains("@\u{200B}ana"))
        #expect(Marker.all(text).isEmpty)
        // An address isn't a login.
        #expect(try #require(block([item("mail a@b.example")])).contains("a@b.example"))
    }

    @Test func noOneItemTakesMoreThanItsShareOfTheBlock() throws {
        let long = String(repeating: "x", count: 50_000)
        let text = try #require(block([item(long, recommendation: long, suggestion: long, check: long)]))
        #expect(text.utf8.count < 5_000)
        #expect(text.contains("…"))
    }

    @Test func itIsCappedAtAThirdOfABodyAndTheLowestSeveritiesGoFirstWithTheCountSaid() throws {
        let items = (0..<200).map { index in
            item("Finding number \(index)", severity: index < 5 ? .critical : index < 50 ? .medium : .low, recommendation: String(repeating: "r", count: 900))
        }
        let text = try #require(block(items))
        #expect(text.utf8.count <= CommentRenderer.bodyLimit / 3)
        #expect(text.contains("1. src/a.swift:2 (critical) Finding number 0"))
        #expect(!text.contains("Finding number 199"))
        let left = try #require(text.firstMatch(of: /(\d+) more lower-severity items were left out here/)).1
        let shown = try #require(text.matches(of: /\n(\d+)\. src/).count as Int?)
        #expect(Int(left)! + shown == 200)
    }

    @Test func itIsLeftOutWhenTheRoomLeftHoldsNotEvenAFew() {
        let items = (0..<10).map { item("Finding \($0)") }
        #expect(block(items, room: 400) == nil)
        #expect(block(items, room: 2_000) != nil)
        #expect(block([]) == nil)
    }

    @Test func aFewItemsStillGetABlockWhenThereAreOnlyAFew() throws {
        #expect(try #require(block([item()])).contains("1. src/a.swift:2"))
        #expect(block([item()], room: 100) == nil)
    }

    @Test func anEarlierThreadIsReadFromTheCommentItBeganWith() throws {
        let marker = Marker(runID: "r0", findingID: "F1", fingerprint: "fp")
        let comment = CommentRenderer.inline(
            finding(title: "Off by one"), applicable: false, footer: "<sub>AI-assisted review</sub>", marker: marker
        )
        let thread = ThreadContext(
            threadId: "T1", origin: .prpatrol, findingId: "F1", path: "src/a.swift", line: 12, isResolved: false, isOutdated: false,
            comments: [.init(author: "me", body: comment)]
        )
        let read = try #require(FixBriefItem.earlier(thread, link: "https://x/y", severity: nil))
        #expect(read.location == "src/a.swift:12")
        #expect(read.severity == .high)
        #expect(read.finding == "Off by one")
        #expect(read.recommendation == "Do r.")
        #expect(read.link == "https://x/y")
        // What the database knows of the finding is better than what its headline says.
        #expect(FixBriefItem.earlier(thread, link: nil, severity: .low)?.severity == .low)
    }
}

@Suite struct FixBriefPlanningTests {
    @Test func theBlockIsInTheBodyAfterEverySectionAndJustBeforeTheFooterAndMarker() throws {
        let plan = PostingPlanner.plan(input([finding(), finding("F2", line: 1, quote: "import Foundation", severity: .low, title: "Another")]))
        let text = body(plan)
        let block = try #require(text.range(of: "<summary>For your agent</summary>"))
        #expect(text.contains("Fix each item below in org/repo#7 on the branch feature/x"))
        #expect(text.contains("1. src/a.swift:2 (high) Bad thing"))
        #expect(text.contains("2. src/a.swift:1 (low) Another"))
        // Last before the summary marker.
        let marker = try #require(text.range(of: "<!-- prpatrol", options: .backwards))
        #expect(block.upperBound < marker.lowerBound)
        #expect(!text[block.upperBound...].contains("### "))
    }

    @Test func itHoldsWhatIsPostedAndNothingTheUsersChoicesLeftOut() {
        var triage = Triage()
        triage.excludedFindings = ["F2"]
        var edited = finding("F1", title: "Original title")
        edited.recommendation = "Original recommendation."
        triage.edits["F1"] = { var copy = edited; copy.finding = "Edited title"; copy.recommendation = "Edited recommendation."; return copy }()
        let plan = PostingPlanner.plan(input(
            [edited, finding("F2", line: 1, quote: "import Foundation", title: "Left out"), finding("F3", line: 3, quote: "let b = 2", title: "Held back", confidence: 0.2)],
            triage: triage, confidenceFloor: 0.5
        ))
        let text = body(plan)
        #expect(text.contains("1. src/a.swift:2 (high) Edited title"))
        #expect(text.contains("Recommendation: Edited recommendation."))
        #expect(!text.contains("Original title") && !text.contains("Left out") && !text.contains("Held back"))
    }

    @Test func aFindingThatIsFixedInAPullRequestStackedAboveIsNotATaskHere() throws {
        let plain = PlannedFinding(finding: finding(), fingerprint: "a", placement: .inline, anchor: nil)
        let above = PlannedFinding(finding: finding("F2", title: "Fixed above"), fingerprint: "b", placement: .body(.laterInStack), anchor: nil)
        let items = PostingPlanner.fixBriefItems([plain, above], replies: [], input([], brief: true))
        #expect(items.map(\.finding) == ["Bad thing"])
    }

    @Test func openEarlierThreadsAreListedUnlessThisRunAnswersThem() {
        let earlier = [
            FixBriefInput.Earlier(threadID: "T1", item: item("Earlier one", severity: .medium, location: "src/old.swift:4", link: "https://x/1")),
            FixBriefInput.Earlier(threadID: "T2", item: item("Earlier two", severity: .critical, location: "src/old.swift:8")),
            FixBriefInput.Earlier(threadID: "T3", item: item("Fixed now", severity: .high, location: "src/old.swift:9")),
        ]
        let fixed = ThreadResolution(threadId: "T3", status: .fixed, evidence: "Done.")
        let plan = PostingPlanner.plan(input(
            [finding()], resolutions: [fixed], earlier: earlier, threads: [ExistingThread(threadID: "T3", commentID: 33, fingerprint: "fp3")]
        ))
        #expect(plan.replies.map(\.threadID) == ["T3"])
        let text = body(plan)
        #expect(!text.contains("Fixed now"))
        // Most severe first, whichever review it came from; this review's own before an earlier one of the same severity.
        let order: [String.Index] = ["Earlier two", "Bad thing", "Earlier one"].compactMap { text.range(of: $0)?.lowerBound }
        #expect(order.count == 3 && order == order.sorted())
        #expect(text.contains("Thread: https://x/1"))
    }

    @Test func anEarlierThreadFoundDealtWithIsNotATaskEvenWhenNothingIsSaidOnIt() {
        let earlier = [
            FixBriefInput.Earlier(threadID: "T1", item: item("Fixed quietly", location: "src/old.swift:4")),
            FixBriefInput.Earlier(threadID: "T2", item: item("Fixed above", location: "src/old.swift:5")),
            FixBriefInput.Earlier(threadID: "T3", item: item("Unchecked", location: "src/old.swift:6")),
            FixBriefInput.Earlier(threadID: "T4", item: item("Still there", location: "src/old.swift:7")),
        ]
        var review = ReviewConfig()
        review.resolveFixed = false
        var triage = Triage()
        triage.excludedResolutions = ["T3"]
        var later = ThreadResolution(threadId: "T2", status: .fixedLater, evidence: "Done above.")
        later.number = 8
        var input = input(
            [],
            resolutions: [
                ThreadResolution(threadId: "T1", status: .fixed, evidence: "Done."), later,
                ThreadResolution(threadId: "T3", status: .fixed, evidence: "Done."),
                ThreadResolution(threadId: "T4", status: .stillPresent, evidence: "No."),
            ],
            earlier: earlier,
            threads: [
                ExistingThread(threadID: "T1", commentID: 1, fingerprint: "fp1"),
                ExistingThread(threadID: "T2", commentID: 2, fingerprint: "fp2", laterReplies: [8]),
                ExistingThread(threadID: "T3", commentID: 3, fingerprint: "fp3"),
                ExistingThread(threadID: "T4", commentID: 4, fingerprint: "fp4"),
            ],
            triage: triage, review: review
        )
        input.stack = try? JSONDecoder().decode(StackContext.self, from: Data("""
        {"number": 7, "upstack": [], "members": [
          {"number": 7, "title": "", "author": "", "branch": "a", "baseBranch": "main", "relation": "this", "description": ""},
          {"number": 8, "title": "", "author": "", "branch": "b", "baseBranch": "a", "relation": "above", "parent": 7, "description": ""}
        ]}
        """.utf8))
        let plan = PostingPlanner.plan(input)
        #expect(plan.replies.isEmpty)
        #expect(PostingPlanner.fixBriefItems([], replies: plan.replies, input).map(\.finding) == ["Unchecked", "Still there"])
    }

    @Test func noBriefWhereTheInputHasNone() {
        let plan = PostingPlanner.plan(input([finding()], brief: false))
        #expect(plan.review?.comments.count == 1)
        #expect(!body(plan).contains("For your agent"))
    }

    @Test func noBriefWhenThereIsNothingToFix() {
        // A first review with nothing to report still says so, and has no task list.
        let text = body(PostingPlanner.plan(input([])))
        #expect(!text.contains("For your agent"))
    }

    @Test func theFallbackBodyCarriesItToo() throws {
        let plan = PostingPlanner.plan(input([finding()]))
        let fallback = try #require(plan.fallback)
        #expect(fallback.body.contains("<summary>For your agent</summary>"))
        #expect(fallback.body.contains("1. src/a.swift:2 (high) Bad thing"))
    }

    @Test func itNeverPushesAFindingOutOfTheBody() throws {
        // Findings that fill the body leave the block no room, and it is the block that goes.
        let findings = (0..<60).map { index in
            ReviewFinding(
                id: "F\(index)", path: "src/gone\(index).swift", line: 1, quote: "q\(index)", severity: .low,
                finding: "Long \(index)", problem: String(repeating: "p", count: 9_000), recommendation: "r"
            )
        }
        let plain = PostingPlanner.plan(input(findings, brief: false))
        let with = PostingPlanner.plan(input(findings))
        #expect(body(with).utf8.count <= CommentRenderer.bodyLimit)
        let shown = { (plan: PostingPlan) in plan.findings.filter { $0.placement != .skipped(.noRoom) }.count }
        #expect(shown(with) == shown(plain))
        #expect(!body(with).contains("For your agent") || body(with).utf8.count <= CommentRenderer.bodyLimit)
    }

    @Test func aSharedBodyKeepsTheBriefAtAThirdOfALimitAtMost() throws {
        let findings = (0..<150).map { index in
            ReviewFinding(
                id: "F\(index)", path: "src/a.swift", line: 2, quote: "let a = 2", severity: .nit,
                finding: "Finding \(index)", recommendation: String(repeating: "r", count: 800), category: "c\(index)"
            )
        }
        let text = body(PostingPlanner.plan(input(findings)))
        if let start = text.range(of: "<details>\n<summary>For your agent</summary>"), let end = text.range(of: "</details>", range: start.upperBound..<text.endIndex) {
            #expect(text[start.lowerBound..<end.upperBound].utf8.count <= CommentRenderer.bodyLimit / 3)
        }
        #expect(text.utf8.count <= CommentRenderer.bodyLimit)
    }

    @Test func theSafeguardsCountWhatTheBlockNeutralised() {
        var review = ReviewConfig()
        review.allowMentions = false
        #expect(PostingPlanner.plan(input([finding(title: "Ask @ana")], review: review)).safeguards.mentions == 2)
        // Allowed, the one in the finding's title stays, and the block's is neutralised as ever.
        #expect(PostingPlanner.plan(input([finding(title: "Ask @ana")])).safeguards.mentions == 1)
    }
}

@Suite(.serialized) struct FixBriefServiceTests {
    private struct World {
        let run: RunWorld
        let posting: PostingService

        init() async throws {
            run = try await RunWorld()
            posting = PostingService(
                paths: run.remote.paths, state: run.state, config: run.config,
                clients: MockClients(mock: run.github), mirrors: run.remote.mirrors
            )
        }

        func review(harness: String? = nil) async throws -> FindingsSnapshot {
            let id = try await run.coordinator.start(RunRequest(
                prKey: run.key(), harnessID: harness, overrides: SettingsOverride(mode: .headless, postMode: .triage), attended: false
            )).runID
            _ = try await run.wait(id)
            try await run.idle()
            return try #require(await run.coordinator.findings(runID: id))
        }
    }

    @Test func aReviewOfSomeoneElsesPullRequestCarriesTheBlockNamingItsPullRequestAndBranch() async throws {
        let world = try await World()
        let snapshot = try await world.review()
        let preview = try await world.posting.preview(runID: snapshot.runID)
        let text = body(preview.plan)
        let pr = try #require(try await world.run.state.pr(world.run.key()))
        #expect(text.contains("<summary>For your agent</summary>"))
        #expect(text.contains("Fix each item below in \(pr.repo)#\(pr.number) on the branch \(pr.headRef)"))
        #expect(text.contains("Something is wrong"))
    }

    @Test func notOnTheUsersOwnPullRequest() async throws {
        let world = try await World()
        let snapshot = try await world.review()
        try await world.run.state.modifyPR(world.run.key()) { $0.isMine = true }
        let preview = try await world.posting.preview(runID: snapshot.runID)
        #expect(!body(preview.plan).contains("For your agent"))
    }

    @Test func notOnAReCheckWhichRepliesAndResolves() async throws {
        let world = try await World()
        let snapshot = try await world.review(harness: HarnessTemplate.recheckID)
        let preview = try await world.posting.preview(runID: snapshot.runID)
        #expect(!body(preview.plan).contains("For your agent"))
    }

    @Test func openEarlierThreadsOfPRPatrolsAreInItAsTheRunSawThem() async throws {
        let world = try await World()
        let marker = Marker(runID: "r0", findingID: "E1", fingerprint: "fp-earlier")
        let first = CommentRenderer.inline(
            ReviewFinding(
                id: "E1", path: "z.txt", line: 3, quote: "q", severity: .critical, finding: "An earlier problem", recommendation: "Fix it earlier."
            ),
            applicable: false, footer: nil, marker: marker
        )
        await world.run.github.set(detail: PullRequestDetail(number: 1, threads: [
            ReviewThread(id: "TE", path: "z.txt", line: 3, comments: [
                ThreadComment(id: "e1", author: "me", body: first, url: "https://github.com/o/r/pull/1#discussion_r9"),
            ]),
        ]))
        try await world.run.state.save(ThreadRecord(threadId: "TE", prKey: world.run.key(), origin: .prpatrol, isResolved: false))
        try await world.run.fake("stillpresent")
        let snapshot = try await world.review()
        let preview = try await world.posting.preview(runID: snapshot.runID)
        let text = body(preview.plan)
        #expect(text.contains("z.txt:3 (critical) An earlier problem"))
        #expect(text.contains("Thread: https://github.com/o/r/pull/1#discussion_r9"))
        #expect(text.contains("Recommendation: Fix it earlier."))
    }
}
