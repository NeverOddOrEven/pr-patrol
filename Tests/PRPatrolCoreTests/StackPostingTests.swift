import Foundation
import Testing
@testable import PRPatrolCore

private let patch = """
diff --git a/src/a.swift b/src/a.swift
index 111..222 100644
--- a/src/a.swift
+++ b/src/a.swift
@@ -1,3 +1,6 @@
 import Foundation
-let a = 1
+let a = 2
+let b = 3
+let c = 4
+let d = 5
 let e = 6

"""

private let headLines = ["import Foundation", "let a = 2", "let b = 3", "let c = 4", "let d = 5", "let e = 6"]

/// #1 under review; #2 on it, #3 on #2, and #4 on #1 in another branch.
private let stack: StackContext = {
    let prs = [
        stackedPR(1, head: "a"), stackedPR(2, head: "b", base: "a"), stackedPR(3, head: "c", base: "b"),
        stackedPR(4, head: "d", base: "a"),
    ]
    return StackRequest.make(for: prs[0], among: prs)!.preview
}()

private func finding(_ id: String, line: Int, quote: String, severity: Severity, later: Int? = nil) -> ReviewFinding {
    ReviewFinding(
        id: id, path: "src/a.swift", line: line, quote: quote, severity: severity, finding: "Finding \(id)",
        problem: "p", consequence: "c", recommendation: "r",
        laterInStack: later.map { LaterInStack(number: $0, evidence: "#\($0) replaces it.") }
    )
}

private let everything: ReviewConfig = {
    var review = ReviewConfig()
    review.minSeverity = .nit
    return review
}()

private func input(
    _ findings: [ReviewFinding], resolutions: [ThreadResolution] = [], threads: [ExistingThread] = [],
    stack: StackContext? = stack, review: ReviewConfig = everything
) -> PostingInput {
    PostingInput(
        runID: "run", headSha: String(repeating: "a", count: 40),
        document: FindingsDocument(summary: "Summary.", findings: findings, resolutions: resolutions),
        diff: UnifiedDiff.parse(Data(patch.utf8)), files: [.right: ["src/a.swift": headLines]],
        threads: threads, contextThreads: Set(threads.map(\.threadID)), hasPosted: true, review: review, stack: stack
    )
}

@Suite struct StackFindingsParsingTests {
    @Test func aFindingCanSayAPullRequestAboveFixesIt() throws {
        let document = try FindingsParser.parse(Data("""
        {"schemaVersion": 1, "summary": "s", "findings": [
          {"id": "F1", "path": "a", "line": 1, "quote": "q", "severity": "high", "finding": "f", "problem": "p",
           "consequence": "c", "recommendation": "r", "category": "correctness", "laterInStack": {"number": "#14", "evidence": "e"}},
          {"id": "F2", "path": "a", "line": 1, "quote": "q", "severity": "high", "finding": "f", "problem": "p",
           "consequence": "c", "recommendation": "r", "category": "correctness", "laterInStack": null}
        ], "resolutions": [
          {"threadId": "T", "status": "fixed_later", "number": 14, "evidence": "e"},
          {"threadId": "U", "status": "fixed_later", "number": "#15", "evidence": "e"},
          {"threadId": "V", "status": "fixed", "number": null, "evidence": "e"}
        ]}
        """.utf8))
        #expect(document.findings[0].laterInStack == LaterInStack(number: 14, evidence: "e"))
        #expect(document.findings[1].laterInStack == nil)
        #expect(document.resolutions[0].status == .fixedLater)
        #expect(document.resolutions.map(\.number) == [14, 15, nil])
    }

    @Test func fixedLaterNeedsANumber() {
        #expect(throws: FindingsError.self) {
            try FindingsParser.parse(Data("""
            {"schemaVersion": 1, "summary": "s", "findings": [],
             "resolutions": [{"threadId": "T", "status": "fixed_later", "evidence": "e"}]}
            """.utf8))
        }
    }
}

@Suite struct StackPlacementTests {
    @Test func seriousFindingsFixedLaterStayInlineWithANoteAndMinorOnesFoldAway() throws {
        let plan = PostingPlanner.plan(input([
            finding("H", line: 2, quote: "let a = 2", severity: .high, later: 2),
            finding("M", line: 3, quote: "let b = 3", severity: .medium, later: 3),
            finding("L", line: 4, quote: "let c = 4", severity: .low, later: 2),
            finding("N", line: 5, quote: "let d = 5", severity: .nit, later: 2),
            finding("O", line: 5, quote: "let d = 5", severity: .low),
        ]))
        #expect(plan.findings.map(\.placement) == [.inline, .inline, .body(.laterInStack), .body(.laterInStack), .inline])
        let review = try #require(plan.review)
        #expect(review.comments.count == 3)
        let high = review.comments[0].body
        #expect(high.contains("↗ **Fixed later in the stack, in #2.** #2 replaces it."))
        #expect(high.contains("This matters only if this pull request merges without #2. #4 is stacked on this too, without the fix."))
        #expect(!review.comments[2].body.contains("Fixed later"))
        // The minor ones are folded under their own heading, each with its note.
        #expect(review.body.contains("<details>\n<summary><b>Addressed later in the stack</b> (2)</summary>"))
        #expect(review.body.contains("</details>"))
        #expect(review.body.components(separatedBy: "Fixed later in the stack, in #2.").count == 3)
        #expect(plan.findings.allSatisfy { $0.laterIgnored == nil })
    }

    @Test func aClaimAboutAPullRequestNotAboveIsSetAside() {
        let plan = PostingPlanner.plan(input([
            finding("Below", line: 4, quote: "let c = 4", severity: .low, later: 1),
            finding("Stranger", line: 5, quote: "let d = 5", severity: .nit, later: 99),
        ]))
        #expect(plan.findings.map(\.placement) == [.inline, .inline])
        #expect(plan.findings.allSatisfy { $0.later == nil })
        #expect(plan.findings[1].laterIgnored?.contains("#99 isn't stacked on this pull request") == true)
        #expect(plan.review?.comments.allSatisfy { !$0.body.contains("Fixed later") } == true)

        let unaware = PostingPlanner.plan(input([finding("L", line: 4, quote: "let c = 4", severity: .low, later: 2)], stack: nil))
        #expect(unaware.findings[0].placement == .inline)
        #expect(unaware.findings[0].laterIgnored?.contains("wasn't told about a stack") == true)
    }

    @Test func theMinimumSeverityStillComesFirst() {
        var review = everything
        review.minSeverity = .medium
        let plan = PostingPlanner.plan(input([finding("L", line: 4, quote: "let c = 4", severity: .low, later: 2)], review: review))
        #expect(plan.findings[0].placement == .body(.belowSeverity))
        // Still described as fixed later wherever it goes.
        #expect(plan.review?.body.contains("Fixed later in the stack, in #2.") == true)
    }

    @Test func anEarlierThreadFixedAboveGetsAReplyAndStaysOpen() throws {
        let threads = [
            ExistingThread(threadID: "T", commentID: 5, fingerprint: "t"),
            ExistingThread(threadID: "Told", commentID: 6, fingerprint: "u", laterReplies: [2]),
            ExistingThread(threadID: "Shut", commentID: 7, fingerprint: "v", isResolved: true),
            ExistingThread(threadID: "Below", commentID: 8, fingerprint: "w"),
        ]
        let resolutions = ["T", "Told", "Shut"].map { ThreadResolution(threadId: $0, status: .fixedLater, evidence: "moved in #2", number: 2) }
            + [ThreadResolution(threadId: "Below", status: .fixedLater, evidence: "e", number: 1)]
        let plan = PostingPlanner.plan(input([], resolutions: resolutions, threads: threads))
        let reply = try #require(plan.replies.first)
        #expect(plan.replies.count == 1)
        #expect(reply.threadID == "T")
        #expect(!reply.resolve)
        #expect(reply.body?.hasPrefix("↗ Addressed in #2, which is stacked on this: moved in #2") == true)
        #expect(reply.body?.contains("id=later-2") == true)
        #expect(Dictionary(uniqueKeysWithValues: plan.ignored.map { ($0.id, $0.reason) }) == [
            "Told": "already said to be addressed in #2",
            "Shut": "already resolved",
            "Below": "#1 isn't stacked on this pull request",
        ])
        #expect(PostingPreview.payload(plan).contains("\"thenResolve\" : false"))

        // Turning off resolving fixed findings doesn't stop a reply that resolves nothing.
        var off = everything
        off.resolveFixed = false
        #expect(PostingPlanner.plan(input([], resolutions: resolutions, threads: threads, review: off)).replies.count == 1)
    }
}

@Suite(.serialized) struct StackPostingServiceTests {
    @Test func aFixedLaterReplyLeavesTheThreadOpenAndIsntRepeated() async throws {
        let world = try await RunWorld()
        let posting = PostingService(
            paths: world.remote.paths, state: world.state, config: world.config,
            clients: MockClients(mock: world.github), mirrors: world.remote.mirrors
        )
        func review() async throws -> String {
            let id = try await world.coordinator.start(RunRequest(prKey: world.key(), overrides: SettingsOverride(mode: .headless), attended: false)).runID
            _ = try await world.wait(id)
            try await world.idle()
            return id
        }
        func sayFixedLater(_ runID: String) throws {
            let directory = SafeDirectory(world.directory(runID))
            let document = FindingsDocument(summary: "s", resolutions: [
                ThreadResolution(threadId: "T1001-0", status: .fixedLater, evidence: "#2 moves it.", number: 2),
            ])
            try directory.write(try JSONEncoder().encode(document), to: "findings.json")
            let prs = [stackedPR(1, head: "pr-1"), stackedPR(2, head: "pr-2", base: "pr-1")]
            try directory.write(try JSONEncoder().encode(StackRequest.make(for: prs[0], among: prs)!.preview), to: "context/stack.json")
        }

        let first = try await review()
        _ = try await posting.post(runID: first)
        let second = try await review()
        try sayFixedLater(second)
        let result = try await posting.post(runID: second)
        #expect(result.replied == 1)
        #expect(result.resolved == 0)
        #expect(await world.github.resolved.isEmpty)
        #expect(await world.github.replies.last?.1.contains("Addressed in #2") == true)
        // Watched from now on, at the finding's severity.
        let deferral = try #require(try await world.state.deferrals(prKey: world.key()).first)
        #expect(deferral.threadId == "T1001-0")
        #expect(deferral.laterNumber == 2)
        #expect(deferral.laterKey == PRRef(repo: world.remote.repo, number: 2).key)
        #expect(deferral.path == "a.txt")
        #expect(deferral.status == .active)

        let third = try await review()
        try sayFixedLater(third)
        let preview = try await posting.preview(runID: third)
        #expect(preview.plan.replies.isEmpty)
        #expect(preview.plan.ignored.map(\.reason) == ["already said to be addressed in #2"])
    }
}
