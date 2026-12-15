import cmark_gfm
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
@@ -20,3 +20,4 @@ func f() {
 one()
 two()
+three()
 four()
diff --git a/old name.txt b/new name.txt
similarity index 90%
rename from old name.txt
rename to new name.txt
index 333..444 100644
--- a/old name.txt\t
+++ b/new name.txt\t
@@ -1 +1 @@
--- not a header
+++ also not a header
\\ No newline at end of file
diff --git a/gone.txt b/gone.txt
deleted file mode 100644
index 555..000
--- a/gone.txt
+++ /dev/null
@@ -1,2 +0,0 @@
-x
-y
diff --git a/img.png b/img.png
new file mode 100644
index 000..666
Binary files /dev/null and b/img.png differ
diff --git "a/tab\\there" "b/tab\\there"
old mode 100644
new mode 100755

"""

private let head: [String] = {
    var lines = ["import Foundation", "let a = 2", "let b = 2", "let c = 3"]
    lines += (5...19).map { "// \($0)" }
    lines += ["one()", "two()", "three()", "four()", "", "let a = 2"]
    return lines
}()

private func finding(
    _ id: String = "F1", path: String = "src/a.swift", line: Int, start: Int? = nil, side: DiffSide = .right,
    quote: String, severity: Severity = .high, suggestion: String? = nil
) -> ReviewFinding {
    ReviewFinding(
        id: id, path: path, line: line, startLine: start, side: side, quote: quote, severity: severity,
        finding: "Bad thing", problem: "p", consequence: "c", recommendation: "r", suggestion: suggestion
    )
}

private func input(
    _ findings: [ReviewFinding], resolutions: [ThreadResolution] = [], threads: [ExistingThread] = [],
    contextThreads: Set<String> = [], sent: Set<String> = [], hasPosted: Bool = false,
    review: ReviewConfig = ReviewConfig(), excludes: [String] = [], event: String? = "COMMENT", triage: Triage = Triage(),
    dismissals: Set<String> = []
) -> PostingInput {
    PostingInput(
        runID: "run", headSha: String(repeating: "a", count: 40), model: "m",
        document: FindingsDocument(summary: "Summary.", findings: findings, resolutions: resolutions),
        diff: UnifiedDiff.parse(Data(sample.utf8)),
        files: [.right: ["src/a.swift": head], .left: ["src/a.swift": ["import Foundation", "let a = 1"], "gone.txt": ["x", "y"]]],
        threads: threads, contextThreads: contextThreads, sent: sent, hasPosted: hasPosted, review: review,
        pathExcludes: excludes, event: event, triage: triage, dismissals: dismissals
    )
}

@Suite struct UnifiedDiffTests {
    let diff = UnifiedDiff.parse(Data(sample.utf8))

    @Test func findsFilesAndHunks() {
        #expect(diff.files.map(\.path) == ["src/a.swift", "new name.txt", "gone.txt", "img.png", "tab\there"])
        #expect(diff.files[0].hunks.count == 2)
        #expect(diff.files[0].commentable(.right) == [1, 2, 3, 4, 20, 21, 22, 23])
        #expect(diff.files[0].commentable(.left) == [2])
    }

    @Test func handlesRenamesDeletionsAndBinaries() {
        #expect(diff.files[1].oldPath == "old name.txt")
        #expect(diff.file("old name.txt")?.path == "new name.txt")
        // Content that looks like a header stays content.
        #expect(diff.files[1].hunks[0].lines.map(\.text) == ["-- not a header", "++ also not a header"])
        #expect(diff.files[2].newPath == nil)
        #expect(diff.files[2].commentable(.left) == [1, 2])
        #expect(diff.files[2].commentable(.right).isEmpty)
        #expect(diff.files[3].isBinary)
        #expect(diff.files[3].oldPath == nil)
    }

    @Test func rangesStayWithinOneHunk() {
        let file = diff.files[0]
        #expect(file.allows(start: 1, end: 3, side: .right))
        #expect(!file.allows(start: 4, end: 20, side: .right))
        #expect(!file.allows(start: 3, end: 3, side: .right))
        #expect(!file.allows(start: nil, end: 10, side: .right))
    }

    @Test func parsesWhatGitWrites() async throws {
        let remote = try await FakeRemote()
        try await remote.write(["a b.txt": "1\r\n2\r\n3", "moved.txt": "k\nl\nm\nn\no\n", "ünï.txt": "x\n"])
        try await remote.commit("base")
        try await remote.write(["a b.txt": "1\r\n2!\r\n3", "ünï.txt": "y\n"])
        try await remote.run("mv", "moved.txt", "dir.txt")
        try await remote.commit("change")
        let data = try await remote.git.run(["diff"] + DiffFingerprint.options + ["HEAD~1", "HEAD"], in: remote.source)
        let diff = UnifiedDiff.parse(data)
        #expect(Set(diff.files.map(\.path)) == ["a b.txt", "dir.txt", "ünï.txt"])
        #expect(diff.file("dir.txt")?.oldPath == "moved.txt")
        #expect(diff.file("a b.txt")?.commentable(.right) == [1, 2, 3])
        #expect(diff.file("a b.txt")?.hunks[0].lines.contains { $0.kind == .added && $0.text == "2!\r" } == true)
    }
}

@Suite struct AnchorTests {
    private func locate(_ item: ReviewFinding, preferred: Set<Int> = [1, 2, 3, 4, 20, 21, 22, 23]) -> Anchor? {
        AnchorCorrector.locate(item, in: head, preferred: preferred)
    }

    @Test func keepsACorrectLine() {
        #expect(locate(finding(line: 22, quote: "three()")) == Anchor(start: nil, end: 22, corrected: false))
    }

    @Test func movesToTheNearestMatchPreferringTheDiff() {
        #expect(locate(finding(line: 3, quote: "  three()  ")) == Anchor(start: nil, end: 22, corrected: true))
        // "let a = 2" is at 2 (in a hunk) and at 25 (not).
        #expect(locate(finding(line: 24, quote: "let a = 2")) == Anchor(start: nil, end: 2, corrected: true))
        #expect(locate(finding(line: 24, quote: "let a = 2"), preferred: []) == Anchor(start: nil, end: 25, corrected: true))
    }

    @Test func rangesComeFromTheQuote() {
        #expect(locate(finding(line: 5, quote: "one()\ntwo()\nthree()")) == Anchor(start: 20, end: 22, corrected: true))
        #expect(locate(finding(line: 22, quote: "two()\nthree()")) == Anchor(start: 21, end: 22, corrected: false))
        #expect(locate(finding(line: 10, start: 8, quote: "three()")) == Anchor(start: 20, end: 22, corrected: true))
    }

    @Test func aQuoteOfSeveralLinesOutweighsAHalfRightRange() {
        // Only the first line of the quote is where the finding says.
        #expect(locate(finding(line: 20, quote: "one()\ntwo()\nthree()")) == Anchor(start: 20, end: 22, corrected: true))
        #expect(locate(finding(line: 23, start: 20, quote: "one()\ntwo()")) == Anchor(start: 20, end: 23, corrected: false))
    }

    @Test func toleratesDiffMarkersAndFragments() {
        #expect(locate(finding(line: 1, quote: "+three()"))?.end == 22)
        #expect(locate(finding(line: 1, quote: "Foundation"))?.end == 1)
        #expect(locate(finding(line: 1, quote: "()")) == nil)
        #expect(locate(finding(line: 1, quote: "nothing like this")) == nil)
    }

    @Test func fingerprintsIgnoreSpacingButNotPlace() {
        let one = QuoteText.fingerprint(path: "a", category: "Security", quote: "  x =  1\n\n y")
        #expect(one == QuoteText.fingerprint(path: "a", category: "security", quote: "x = 1\ny"))
        #expect(one != QuoteText.fingerprint(path: "b", category: "security", quote: "x = 1\ny"))
        #expect(one != QuoteText.fingerprint(path: "a", category: "style", quote: "x = 1\ny"))
        #expect(one.count == 20)
    }

    @Test(arguments: [
        ("**/*.lock", "a.lock", true), ("**/*.lock", "x/y/a.lock", true), ("vendor/**", "vendor/a/b", true),
        ("vendor/**", "src/vendor.swift", false), ("**/*.generated.*", "a/b.generated.ts", true),
        ("*.md", "docs/a.md", false), ("src/?.c", "src/a.c", true),
    ])
    func globs(pattern: String, path: String, matches: Bool) {
        #expect(PathGlob(pattern).matches(path) == matches, "\(pattern) \(path)")
    }
}

@Suite struct RenderingTests {
    @Test func inlineCommentHasFourSectionsFooterAndMarker() {
        let marker = Marker(runID: "run", findingID: "F1", fingerprint: "abc")
        let text = CommentRenderer.inline(
            finding(line: 1, quote: "q", suggestion: "let a = 3\n"), applicable: true,
            footer: CommentRenderer.footer(agent: .claude, model: "m"), marker: marker
        )
        #expect(text == """
        **🟠 High — Bad thing**

        **Problem:** p

        **Consequence:** c

        **Recommendation:** r

        ```suggestion
        let a = 3
        ```

        <sub>AI-assisted review · PR Patrol · claude m</sub>
        <!-- prpatrol:v1 run=run id=F1 fp=abc -->
        """)
        let bare = CommentRenderer.inline(finding(line: 1, quote: "q"), applicable: true, footer: nil, marker: marker)
        #expect(!bare.contains("<sub>"))
        #expect(bare.hasSuffix("<!-- prpatrol:v1 run=run id=F1 fp=abc -->"))
    }

    @Test func agentTextCannotForgeMarkersOrBreakFences() {
        var item = finding(line: 1, quote: "q", suggestion: "```\ncode\n```")
        item.problem = "see <!-- prpatrol:v1 run=x id=y fp=z -->"
        let text = CommentRenderer.inline(item, applicable: true, footer: nil, marker: Marker(runID: "r", findingID: "F", fingerprint: "f"))
        #expect(Marker.all(text).map(\.runID) == ["r"])
        #expect(text.contains("````suggestion"))
    }

    @Test func oversizedBodiesSayWhatWasLeftOut() {
        let entries = (0..<30).map { _ in String(repeating: "x", count: 5000) }
        let body = CommentRenderer.body(summary: "s", sections: [("More", entries)], footer: nil, marker: Marker(runID: "r", findingID: "summary", fingerprint: ""))
        #expect(body.utf8.count <= CommentRenderer.bodyLimit)
        #expect(body.contains("more entries didn't fit"))
    }
}

@Suite struct PlannerTests {
    @Test func placesEveryFindingSomewhere() {
        var config = ReviewConfig()
        config.maxInlineComments = 1
        config.minSeverity = .medium
        let plan = PostingPlanner.plan(input([
            finding("low", line: 22, quote: "three()", severity: .medium),
            finding("top", line: 2, quote: "let a = 2", severity: .critical),
            finding("lost", line: 2, quote: "no such code"),
            finding("far", line: 10, quote: "// 10"),
            finding("elsewhere", path: "other.swift", line: 1, quote: "x"),
            finding("vendored", path: "vendor/a.swift", line: 1, quote: "x"),
            finding("nit", line: 3, quote: "let b = 2", severity: .nit),
        ], review: config, excludes: ["vendor/**"]))
        #expect(plan.findings.map(\.placement) == [
            .body(.overLimit), .inline, .body(.unanchored), .body(.outsideDiff), .body(.outsideDiff),
            .body(.excludedPath), .body(.belowSeverity),
        ])
        let review = plan.review!
        #expect(review.comments.map(\.line) == [2])
        #expect(review.event == "COMMENT")
        for heading in ["beyond the limit of 1", "not anchored", "outside the diff", "excluded paths", "below medium"] {
            #expect(review.body.contains(heading), "\(heading)")
        }
        #expect(Marker.all(review.body).count == 7)
        #expect(plan.fallback?.comments.isEmpty == true)
        #expect(plan.fallback?.body.contains("wouldn't accept inline") == true)
    }

    @Test func leftSideAndRanges() {
        let plan = PostingPlanner.plan(input([
            finding("del", path: "gone.txt", line: 2, side: .left, quote: "x\ny", suggestion: "z"),
            finding("range", line: 22, quote: "two()\nthree()", suggestion: "z"),
        ]))
        let comments = plan.review!.comments
        #expect(comments[0].side == "LEFT")
        #expect(comments[0].startLine == 1)
        #expect(!comments[0].body.contains("```suggestion"))
        #expect(comments[1].startLine == 21)
        #expect(comments[1].startSide == "RIGHT")
        #expect(comments[1].body.contains("```suggestion"))
    }

    @Test func offersASuggestionOnlyForTheLinesTheQuoteShows() {
        func offered(_ item: ReviewFinding) -> Bool {
            PostingPlanner.plan(input([item])).review!.comments[0].body.contains("```suggestion")
        }
        #expect(offered(finding(line: 22, quote: "three()", suggestion: "z")))
        #expect(!offered(finding(line: 22, start: 20, quote: "three()", suggestion: "z")))
        #expect(!offered(finding(line: 22, quote: "three()", suggestion: "key = \"[redacted]\"")))
    }

    @Test func whatTheBodyCannotHoldIsNotCountedAsSent() {
        let long = String(repeating: "x", count: 30_000)
        let findings = (1...5).map { number in
            var item = finding("an id \(number)", line: 2, quote: "missing \(number)")
            item.problem = long
            return item
        }
        let plan = PostingPlanner.plan(input(findings))
        let omitted = plan.findings.filter { $0.placement == .skipped(.noRoom) }
        #expect(!omitted.isEmpty)
        #expect(omitted.count < findings.count)
        let body = plan.review!.body
        #expect(body.utf8.count <= CommentRenderer.bodyLimit)
        #expect(Marker.all(body).count == findings.count - omitted.count + 1)
    }

    @Test func choicesAboutARewrittenFindingAreDropped() {
        var triage = Triage()
        triage.choose(about: item) { $0.excludedFindings.insert("F1") }
        #expect(PostingPlanner.plan(input([item], triage: triage)).findings[0].placement == .skipped(.triagedOut))
        let other = finding(line: 2, quote: "let a = 2")
        #expect(PostingPlanner.plan(input([other], triage: triage)).findings[0].placement == .inline)

        // A choice made on the rewrite holds for it, without bringing the old one along.
        var edit = other
        edit.finding = "Reworded"
        triage.choose(about: other) { $0.edits["F1"] = edit }
        #expect(triage.current(for: FindingsDocument(summary: "", findings: [other], resolutions: [])).edits["F1"] == edit)
        #expect(!triage.excludedFindings.contains("F1"))
        // One made on the earlier text doesn't carry over.
        triage.choose(about: item) { $0.excludedFindings.insert("F1") }
        #expect(PostingPlanner.plan(input([other], triage: triage)).findings[0].placement == .inline)
    }

    @Test func aVeryLongIdStillFits() {
        let id = String(repeating: "i", count: 30_000)
        let plan = PostingPlanner.plan(input([finding(id, line: 2, quote: "missing")]))
        #expect(plan.findings[0].placement == .body(.unanchored))
        #expect(plan.review!.body.utf8.count <= CommentRenderer.bodyLimit)
    }

    @Test func whatTheFallbackCarriesCountsAsSent() {
        var omitted = PostingPlanner.plan(input([item])).findings
        omitted[0].placement = .skipped(.noRoom)
        let fallback = PostingPlanner.plan(input([item])).fallback!
        #expect(PostingPlanner.movedToBody(omitted, from: fallback).map(\.placement) == [.body(.outsideDiff)])
    }

    private let item = finding(line: 22, quote: "three()")
    private var fingerprint: String { QuoteText.fingerprint(path: "src/a.swift", category: "correctness", quote: "three()") }

    private func thread(resolved: Bool = false, byUs: Bool = false, changed: Bool = false) -> ExistingThread {
        ExistingThread(threadID: "T", commentID: 5, fingerprint: fingerprint, isResolved: resolved, resolvedByPRPatrol: byUs, quoteChanged: changed)
    }

    @Test func skipsDuplicatesAndDismissals() {
        func placement(_ threads: [ExistingThread]) -> Placement {
            PostingPlanner.plan(input([item], threads: threads)).findings[0].placement
        }
        #expect(placement([thread()]) == .skipped(.duplicate))
        #expect(placement([thread(resolved: true)]) == .skipped(.dismissed))
        #expect(placement([thread(resolved: true, byUs: true)]) == .inline)
        #expect(placement([thread(resolved: true, changed: true)]) == .inline)
        #expect(PostingPlanner.plan(input([item], threads: [thread()])).review == nil)
    }

    @Test func findingsInOneRunAreNotDeduplicatedAgainstEachOther() {
        var twin = item
        twin.id = "F2"
        #expect(PostingPlanner.plan(input([item, twin])).inlineCount == 2)
    }

    @Test func aRewriteSendsOnlyWhatIsNew() {
        let fresh = finding("F2", line: 2, quote: "let a = 2")
        let plan = PostingPlanner.plan(input([item, fresh], sent: [fingerprint], hasPosted: true))
        #expect(plan.findings.map(\.placement) == [.skipped(.alreadyPosted), .inline])
        #expect(plan.review?.comments.count == 1)
        #expect(PostingPlanner.plan(input([item], sent: [fingerprint], hasPosted: true)).review == nil)
        #expect(PostingPlanner.plan(input([], hasPosted: true)).review == nil)
        #expect(PostingPlanner.plan(input([])).review?.body.hasPrefix("Summary.") == true)
    }

    @Test func triageDropsUncheckedAndAppliesEdits() {
        var edited = item
        edited.finding = "Reworded"
        let plan = PostingPlanner.plan(input(
            [item, finding("F2", line: 2, quote: "let a = 2")],
            triage: Triage(excludedFindings: ["F2"], edits: ["F1": edited])
        ))
        #expect(plan.findings.map(\.placement) == [.inline, .skipped(.triagedOut)])
        #expect(plan.review?.comments[0].body.contains("Reworded") == true)
    }

    @Test func resolvesOnlyItsOwnThreadsFromTheRunsContext() {
        let resolutions = [
            ThreadResolution(threadId: "T", status: .fixed, evidence: "done"),
            ThreadResolution(threadId: "stranger", status: .fixed, evidence: "done"),
            ThreadResolution(threadId: "U", status: .fixed, evidence: "done"),
            ThreadResolution(threadId: "V", status: .stillPresent, evidence: "no"),
        ]
        let threads = [
            thread(),
            ExistingThread(threadID: "U", commentID: 6, fingerprint: "u"),
            ExistingThread(threadID: "V", commentID: 7, fingerprint: "v"),
        ]
        let plan = PostingPlanner.plan(input([], resolutions: resolutions, threads: threads, contextThreads: ["T", "V", "stranger"], hasPosted: true))
        #expect(plan.replies.map(\.threadID) == ["T"])
        #expect(plan.replies[0].body?.hasPrefix("✅ Fixed in aaaaaaa: done") == true)
        #expect(Set(plan.ignored.map(\.id)) == ["stranger", "U", "V"])
        var off = ReviewConfig()
        off.resolveFixed = false
        #expect(PostingPlanner.plan(input([], resolutions: resolutions, threads: threads, contextThreads: ["T"], review: off)).replies.isEmpty)
    }
}

/// Runs the fake agent against a fake remote, then posts to the mock.
@Suite(.serialized) struct PostingServiceTests {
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

        func review(_ mode: PostMode = .comment) async throws -> FindingsSnapshot {
            let id = try await run.coordinator.start(RunRequest(
                prKey: run.key(), overrides: SettingsOverride(mode: .headless, postMode: mode), attended: false
            )).runID
            _ = try await run.wait(id)
            try await run.idle()
            return try #require(await run.coordinator.findings(runID: id))
        }

        func artifacts(_ runID: String) async throws -> RunArtifacts {
            let pr = try #require(try await run.state.pr(run.key()))
            return RunArtifacts(run.remote.paths.runDirectory(for: pr.ref, runID: runID))
        }

        func push(_ text: String) async throws {
            try await run.remote.run("checkout", "--quiet", "pr-1")
            try await run.remote.write(["a.txt": text])
            let head = try await run.remote.commit("more")
            try await run.remote.publish(1)
            try await run.remote.run("checkout", "--quiet", "main")
            try await run.state.modifyPR(run.key()) { $0.headSha = head }
        }
    }

    @Test func postsOnceAndRecordsWhereItLanded() async throws {
        let world = try await World()
        let snapshot = try await world.review()
        guard case .posted(let result) = await world.posting.automatic(snapshot) else {
            Issue.record("not posted")
            return
        }
        #expect(result.inline == 1, "\(result)")
        #expect(result.warnings.isEmpty, "\(result.warnings)")
        let review = try #require(await world.run.github.reviews.first)
        #expect(review.event == "COMMENT")
        #expect(review.comments.map(\.path) == ["a.txt"])
        #expect(review.commitID.count == 40)
        let record = try #require(try await world.run.state.findings(runID: snapshot.runID).first)
        #expect(record.status == .posted)
        #expect(record.threadId == "T1001-0")
        #expect(try await world.run.state.run(snapshot.runID)?.status == .posted)
        #expect(try await world.run.state.threads(prKey: world.run.key()).map(\.origin) == [.prpatrol])

        let again = try await world.posting.post(runID: snapshot.runID)
        #expect(again.reviewID == nil)
        #expect(await world.run.github.reviews.count == 1)

        // The run folder keeps what was sent and what came back, even after a later look.
        _ = try await world.posting.preview(runID: snapshot.runID)
        let artifacts = try await world.artifacts(snapshot.runID)
        let payload = try String(contentsOf: artifacts.directory.appending(path: "payload.json"), encoding: .utf8)
        #expect(payload.contains("\"event\" : \"COMMENT\""))
        let posted = try #require(try artifacts.read([PostedEntry].self, from: "posted.json"))
        #expect(posted.map(\.reviewID) == [result.reviewID])
    }

    @Test func postingMarksThePRReviewedAsTheRunSawIt() async throws {
        let world = try await World()
        let snapshot = try await world.review(.triage)
        let run = try #require(try await world.run.state.run(snapshot.runID))
        #expect(try await world.run.state.pr(world.run.key())?.lastReviewedSha == nil)
        // The head moves before anything is posted; what was reviewed is still the run's head.
        try await world.push("changed 1\nand more\n")
        _ = try await world.posting.post(runID: snapshot.runID, options: PostingOptions(allowMovedHead: true))
        let pr = try #require(try await world.run.state.pr(world.run.key()))
        #expect(pr.lastReviewedSha == run.headSha)
        #expect(pr.headSha != run.headSha)
        #expect(pr.lastReviewedFingerprint == run.fingerprint)
        #expect(try await world.run.state.run(snapshot.runID)?.closedAs == .posted)
        let overview = try #require(try await world.run.state.overviews().first)
        #expect(overview.pendingRun == nil)
    }

    @Test func closingWithNothingToPostCountsAsReviewedAndSendsNothing() async throws {
        let world = try await World()
        let snapshot = try await world.review(.triage)
        try await world.posting.closeWithoutPosting(runID: snapshot.runID)
        let run = try #require(try await world.run.state.run(snapshot.runID))
        #expect(run.status == .finished)
        #expect(run.closedAs == .nothingToPost)
        #expect(try await world.run.state.pr(world.run.key())?.lastReviewedSha == run.headSha)
        #expect(await world.run.github.reviews.isEmpty)
        #expect(try await world.run.state.overviews().first?.pendingRun == nil)
        // It was dealt with once; a second close, or a close of a run with nothing waiting, is refused.
        await #expect(throws: PostingError.self) { try await world.posting.closeWithoutPosting(runID: snapshot.runID) }
    }

    @Test func aDismissedFindingIsNotRaisedAgainOnTheNextReviewAndNothingGoesToGitHub() async throws {
        let world = try await World()
        let first = try await world.review(.triage)
        let before = await world.run.github.reviews.count
        let saved = try await world.posting.dismissAll(runID: first.runID, reason: "intentional")
        #expect(saved == first.document?.findings.count)
        #expect(await world.run.github.reviews.count == before)

        let preview = try await world.posting.preview(runID: first.runID)
        #expect(preview.plan.findings.map(\.placement) == [.skipped(.dismissedByYou)])
        // Only the brief's claim not found would go.
        #expect(preview.plan.inlineCount == 0 && preview.plan.bodyCount == 0 && preview.plan.briefCount == 1)

        // The next review is told, and what it is told matches what was dismissed.
        let prKey = try await world.run.key()
        let told = try await world.run.state.activeDismissals(prKey: prKey).map(DismissedContext.init)
        #expect(told.count == 1)
        #expect(told.first?.reason == "intentional")
        #expect(told.first?.fingerprint == preview.plan.findings.first?.fingerprint)

        // Undoing it brings the finding back.
        let id = try #require(try await world.run.state.activeDismissals(prKey: prKey).first?.id)
        try await world.posting.undoDismissal(id: id)
        let again = try await world.posting.preview(runID: first.runID)
        #expect(again.plan.findings.map(\.placement) == [.inline])
    }

    private func withThread(_ world: World) async throws -> String {
        let key = try await world.run.key()
        try await world.run.state.modifyPR(key) {
            $0.detail = PullRequestDetail(number: 1, threads: [
                ReviewThread(id: "T1", comments: [ThreadComment(id: "c1", databaseId: 77, author: "someone", body: "please look")]),
            ])
        }
        return key
    }

    @Test func aReplyIsPreparedFirstAndNothingIsSentUntilThatPreparedReplyIsSent() async throws {
        let world = try await World()
        let key = try await withThread(world)
        let preview = try await world.posting.replyPreview(prKey: key, threadID: "T1", text: "  Thanks, fixed in the next push.  \n")
        #expect(preview.text == "Thanks, fixed in the next push.")
        #expect(preview.commentID == 77)
        #expect(await world.run.github.replies.isEmpty)

        _ = try await world.posting.send(preview)
        let replies = await world.run.github.replies
        #expect(replies.map(\.comment) == [77])
        #expect(replies.map(\.body) == ["Thanks, fixed in the next push."])
    }

    @Test func aReplyNeverCarriesATokenAndAnEmptyOrUnknownOneIsRefused() async throws {
        let world = try await World()
        let key = try await withThread(world)
        let token = "ghp_" + String(repeating: "a", count: 36)
        let preview = try await world.posting.replyPreview(prKey: key, threadID: "T1", text: "it was \(token)")
        #expect(!preview.text.contains(token))
        await #expect(throws: PostingError.self) { try await world.posting.replyPreview(prKey: key, threadID: "T1", text: "   ") }
        await #expect(throws: PostingError.self) { try await world.posting.replyPreview(prKey: key, threadID: "nope", text: "hi") }
        await #expect(throws: PostingError.self) { try await world.posting.replyPreview(prKey: "github.com/x/y#1", threadID: "T1", text: "hi") }
        #expect(await world.run.github.replies.isEmpty)
    }

    @Test func resolvingIsOneExplicitCallAndIsRememberedLocally() async throws {
        let world = try await World()
        let key = try await withThread(world)
        try await world.run.state.save(ThreadRecord(threadId: "T1", prKey: key, origin: .mine, isResolved: false))
        try await world.posting.resolve(prKey: key, threadID: "T1")
        #expect(await world.run.github.resolved == ["T1"])
        #expect(try await world.run.state.threads(prKey: key).first?.isResolved == true)
        // The thread shows as resolved before the next poll reads it back.
        #expect(try await world.run.state.pr(key)?.detail?.threads.first { $0.id == "T1" }?.isResolved == true)
        await #expect(throws: PostingError.self) { try await world.posting.resolve(prKey: key, threadID: "other") }
    }

    @Test func nothingIsSentToAPullRequestThatIsNoLongerOpen() async throws {
        let world = try await World()
        let key = try await withThread(world)
        let preview = try await world.posting.replyPreview(prKey: key, threadID: "T1", text: "hi")
        try await world.run.state.modifyPR(key) { $0.state = .closed }
        await #expect(throws: PostingError.self) { try await world.posting.send(preview) }
        await #expect(throws: PostingError.self) { try await world.posting.resolve(prKey: key, threadID: "T1") }
        #expect(await world.run.github.replies.isEmpty)
        #expect(await world.run.github.resolved.isEmpty)
    }

    @Test func aReReviewSkipsTheDuplicateAndResolvesTheFixedThread() async throws {
        let world = try await World()
        _ = await world.posting.automatic(try await world.review())
        try await world.push("changed 1\nand more\n")
        let second = try await world.review()
        let preview = try await world.posting.preview(runID: second.runID)
        #expect(preview.plan.findings.map(\.placement) == [.skipped(.duplicate)])
        #expect(preview.plan.replies.map(\.threadID) == ["T1001-0"])
        #expect(preview.payload.contains("Fixed in"))

        let result = try await world.posting.post(runID: second.runID, options: PostingOptions(expected: preview.plan))
        #expect(result.replied == 1)
        #expect(result.resolved == 1)
        let artifacts = try await world.artifacts(second.runID)
        let posted = try #require(try artifacts.read([PostedEntry].self, from: "posted.json"))
        #expect(posted.flatMap(\.replies).map(\.thread) == ["T1001-0"])
        #expect(posted.flatMap(\.resolved) == ["T1001-0"])
        #expect(await world.run.github.reviews.count == 1)
        #expect(await world.run.github.resolved == ["T1001-0"])
        #expect(try await world.run.state.threads(prKey: world.run.key()).first?.resolvedByPRPatrol == true)
    }

    @Test func heldRepliesSettleTheRunOnceTheyAreSentWithNoReviewLeftToGo() async throws {
        let world = try await World()
        _ = await world.posting.automatic(try await world.review())
        try await world.push("changed 1\nand more\n")
        let second = try await world.review(.pending)
        let held = try await world.posting.post(runID: second.runID, options: PostingOptions(sendReplies: false))
        #expect(held.reviewID == nil)
        #expect(held.heldReplies == 1)
        #expect(try await world.run.state.run(second.runID)?.status == .findingsReady)

        let sent = try await world.posting.post(runID: second.runID, options: PostingOptions(sendReview: false))
        #expect(sent.replied == 1)
        let run = try #require(try await world.run.state.run(second.runID))
        #expect(run.status == .posted)
        #expect(run.closedAs == .posted)
        #expect(try await world.run.state.pr(world.run.key())?.lastReviewedSha == run.headSha)
    }

    @Test func aThreadSomeoneElseResolvedStaysDismissedWhileTheCodeStands() async throws {
        let world = try await World()
        _ = await world.posting.automatic(try await world.review())
        await world.run.github.setThread("T1001-0", on: 1, resolvedBy: "author")
        try await world.push("changed 1\nunrelated\n")
        let second = try await world.review()
        #expect(try await world.posting.preview(runID: second.runID).plan.findings[0].placement == .skipped(.dismissed))
    }

    @Test func anOlderRunCannotSayThatDismissedCodeChanged() async throws {
        let world = try await World()
        let older = try await world.review(.triage)
        try await world.push("different line\n")
        _ = await world.posting.automatic(try await world.review())
        await world.run.github.setThread("T1001-0", on: 1, resolvedBy: "author")
        _ = try await world.posting.preview(runID: older.runID)
        #expect(try await world.run.state.threads(prKey: world.run.key()).map(\.quoteChanged) == [false])
    }

    @Test func aSummaryWhoseAnswerWasLostIsNotPostedTwice() async throws {
        let world = try await World()
        try await world.run.fake("clean")
        let snapshot = try await world.review(.triage)
        await world.run.github.loseNextAnswer()
        await #expect(throws: GitHubError.self) { try await world.posting.post(runID: snapshot.runID) }
        let again = try await world.posting.post(runID: snapshot.runID)
        #expect(again.reviewID == nil)
        #expect(await world.run.github.reviews.count == 1)
    }

    @Test func findingsThatArriveDuringAPostWaitForIt() async throws {
        let world = try await World()
        let snapshot = try await world.review()
        await world.run.github.set(reviewDelay: .milliseconds(600))
        let first = Task { await world.posting.automatic(snapshot) }
        try await Task.sleep(for: .milliseconds(200))
        let second = await world.posting.automatic(snapshot)
        guard case .posted = await first.value, case .posted = second else {
            Issue.record("held instead of waiting: \(second)")
            return
        }
        #expect(await world.run.github.reviews.count == 1)
    }

    @Test func aFailedResolveKeepsTheReply() async throws {
        let world = try await World()
        _ = await world.posting.automatic(try await world.review())
        await world.run.github.set(resolveError: .forbidden("no"))
        try await world.push("changed 1\nmore\n")
        let second = try await world.review()
        let result = try await world.posting.post(runID: second.runID)
        #expect(result.replied == 1)
        #expect(result.resolved == 0)
        #expect(result.warnings.first?.contains("couldn't resolve") == true)
        // The reply isn't repeated; only resolving is tried again.
        await world.run.github.set(resolveError: nil)
        let retry = try await world.posting.post(runID: second.runID)
        #expect(retry.replied == 0)
        #expect(retry.resolved == 1)
    }

    @Test func stopsForAMovedHeadOrAPendingReview() async throws {
        let world = try await World()
        let snapshot = try await world.review()
        try await world.push("moved on\n")
        guard case .held(let reason) = await world.posting.automatic(snapshot) else {
            Issue.record("posted despite the move")
            return
        }
        #expect(reason.contains("moved"))
        await world.run.github.set(pendingReview: 7)
        await #expect(throws: PostingError.pendingReview) {
            try await world.posting.post(runID: snapshot.runID, options: PostingOptions(allowMovedHead: true))
        }
        #expect(await world.run.github.reviews.isEmpty)
        await world.run.github.set(pendingReview: nil)
        let result = try await world.posting.post(runID: snapshot.runID, options: PostingOptions(allowMovedHead: true))
        #expect(result.reviewID != nil)
        #expect(await world.run.github.reviews[0].commitID != (try await world.run.state.pr(world.run.key())?.headSha))
    }

    @Test func aRejectedReviewIsRetriedWithEverythingInTheBody() async throws {
        let world = try await World()
        let snapshot = try await world.review()
        await world.run.github.set(reviewErrors: [.validationFailed("line must be part of the diff")])
        let result = try await world.posting.post(runID: snapshot.runID)
        #expect(result.inline == 0)
        #expect(result.inBody == 1)
        #expect(await world.run.github.reviews.map(\.comments.count) == [1, 0])
        #expect(try await world.run.state.findings(runID: snapshot.runID).map(\.status) == [.overflow])
    }

    @Test func pendingAndTriageModesHoldBack() async throws {
        let world = try await World()
        guard case .held = await world.posting.automatic(try await world.review(.triage)) else {
            Issue.record("triage posted")
            return
        }
        #expect(await world.run.github.reviews.isEmpty)
        guard case .posted(let result) = await world.posting.automatic(try await world.review(.pending)) else {
            Issue.record("pending not created")
            return
        }
        #expect(result.isPending)
        #expect(await world.run.github.reviews.last?.event == nil)
    }

    @Test func findingsFromAContinuedRunWaitToBeConfirmed() async throws {
        let world = try await World()
        let snapshot = try await world.review()
        _ = try await world.run.coordinator.resume(runID: snapshot.runID)
        guard case .held = await world.posting.automatic(snapshot) else {
            Issue.record("posted without being confirmed")
            return
        }
        // Still so once the session is over, for findings that were on their way.
        await world.run.coordinator.terminalEnded(runID: snapshot.runID, exitStatus: 0)
        guard case .held = await world.posting.automatic(snapshot) else {
            Issue.record("posted without being confirmed")
            return
        }
        #expect(await world.run.github.reviews.isEmpty)
    }

    @Test func aStalePreviewIsNotSent() async throws {
        let world = try await World()
        let snapshot = try await world.review()
        let preview = try await world.posting.preview(runID: snapshot.runID)
        _ = try await world.posting.post(runID: snapshot.runID)
        await #expect(throws: PostingError.changed) {
            try await world.posting.post(runID: snapshot.runID, options: PostingOptions(expected: preview.plan))
        }
    }
}


@Suite struct DismissalTests {
    private let stored = finding(line: 2, quote: "let a = 2")

    private func fingerprint(_ finding: ReviewFinding) -> String {
        QuoteText.fingerprint(path: finding.path, category: finding.category, quote: finding.quote)
    }

    @Test func aDismissedFindingIsSkippedAndSaysWhy() {
        let plan = PostingPlanner.plan(input([stored], dismissals: [fingerprint(stored)]))
        #expect(plan.findings[0].placement == .skipped(.dismissedByYou))
        // Skipping it everywhere means there is nothing to post.
        #expect(plan.review == nil)
    }

    @Test func aDismissalLapsesOnceTheQuotedCodeChanges() {
        let dismissed: Set = [fingerprint(stored)]
        let rewritten = finding(line: 2, quote: "let a = 3")
        #expect(fingerprint(rewritten) != fingerprint(stored))
        #expect(PostingPlanner.plan(input([rewritten], dismissals: dismissed)).findings[0].placement != .skipped(.dismissedByYou))
    }

    @Test func aDismissalIgnoresHowTheAgentWordedItsFinding() {
        var reworded = stored
        reworded.finding = "Different headline"
        reworded.id = "F9"
        #expect(PostingPlanner.plan(input([reworded], dismissals: [fingerprint(stored)])).findings[0].placement == .skipped(.dismissedByYou))
    }

    @Test func otherFindingsStillGoOut() {
        let other = finding("F2", line: 22, quote: "three()")
        let plan = PostingPlanner.plan(input([stored, other], dismissals: [fingerprint(stored)]))
        #expect(plan.findings.map(\.placement) == [.skipped(.dismissedByYou), .inline])
        #expect(plan.review != nil)
    }

    @Test func anEditedFindingKeepsTheFingerprintOfItsQuote() {
        var triage = Triage()
        var edited = stored
        edited.finding = "Edited"
        triage.choose(about: stored) { $0.edits["F1"] = edited }
        #expect(PostingPlanner.plan(input([stored], triage: triage, dismissals: [fingerprint(stored)])).findings[0].placement == .skipped(.dismissedByYou))
    }
}

@Suite struct BriefPostingTests {
    private let brief = BriefDocument(
        overview: "o",
        claims: [
            BriefClaim(id: "C1", claim: "Adds a cache", status: .implemented),
            BriefClaim(id: "C2", claim: "Rejects negative\nquantities", source: "description", status: .notFound, evidence: "Nothing checks the sign."),
            BriefClaim(id: "C3", claim: "One transaction", source: "commit abcdef1234567890", status: .partial, evidence: "Only the rows."),
        ],
        questions: [BriefQuestion(id: "Q1", question: "Why not stream the file?")]
    )

    private func planned(
        _ findings: [ReviewFinding] = [], triage: Triage = Triage(), posted: Set<String> = [], sent: Set<String> = [], hasPosted: Bool = false
    ) -> PostingPlan {
        var input = input(findings, sent: sent, hasPosted: hasPosted, triage: triage)
        input.brief = brief
        input.postedBrief = posted
        return PostingPlanner.plan(input)
    }

    @Test func claimsNotBorneOutAndQuestionsFollowTheFindingsInTheBody() throws {
        let plan = planned([finding(line: 22, quote: "three()")])
        #expect(plan.brief.map(\.id) == ["C2", "C3", "Q1"])
        let body = try #require(plan.review?.body)
        let mismatches = try #require(body.range(of: "### Description vs. code"))
        let questions = try #require(body.range(of: "### Questions for the author"))
        #expect(mismatches.lowerBound < questions.lowerBound)
        #expect(body.contains("**Not found in the code:** Rejects negative quantities\n\n*Claimed in the description.* Nothing checks the sign."))
        #expect(body.contains("**Partly found in the code:** One transaction\n\n*Claimed in commit `abcdef123456`.* Only the rows."))
        #expect(body.contains("Why not stream the file?"))
        #expect(!body.contains("Adds a cache"))
        #expect(Marker.all(body).contains { $0.findingID == "brief-C2" && $0.fingerprint == plan.brief[0].fingerprint })
        #expect(plan.briefCount == 3)
    }

    @Test func leftOutAndRepeatedEntriesStayOut() throws {
        let first = planned()
        let triage = Triage(excludedBrief: [first.brief[0].fingerprint])
        let plan = planned(triage: triage, posted: [first.brief[2].fingerprint])
        #expect(plan.brief.map(\.skipped) == [.triagedOut, nil, .repeated])
        let body = try #require(plan.review?.body)
        #expect(!body.contains("Rejects negative") && !body.contains("stream the file") && body.contains("One transaction"))
    }

    @Test func newBriefEntriesAloneMakeAReviewButRepeatsDoNot() throws {
        let stored = finding(line: 22, quote: "three()")
        let fingerprint = QuoteText.fingerprint(path: stored.path, category: stored.category, quote: stored.quote)
        let plan = planned([stored], sent: [fingerprint], hasPosted: true)
        let review = try #require(plan.review)
        #expect(review.comments.isEmpty && review.body.contains("### Description vs. code"))

        let all = Set(planned().brief.map(\.fingerprint))
        #expect(planned([stored], posted: all, sent: [fingerprint], hasPosted: true).review == nil)
    }

    @Test func aRepeatIsTheSameTextInAnyCaseOrWrappingFromTheSameSource() {
        #expect(BriefPosting.fingerprint("Rejects  negative\nquantities", source: "description")
            == BriefPosting.fingerprint("rejects negative quantities", source: "Description"))
        #expect(BriefPosting.fingerprint("Rejects negative quantities", source: "description")
            != BriefPosting.fingerprint("Rejects negative quantities", source: "commit abc123"))
        #expect(BriefPosting.fingerprint("x", source: nil) != BriefPosting.fingerprint("x", source: "description"))
    }

    @Test func choicesSavedBeforeBriefEntriesAreStillRead() throws {
        let old = #"{"excludedFindings":["F1"],"excludedResolutions":[],"edits":{},"basis":{}}"#
        let triage = try JSONDecoder().decode(Triage.self, from: Data(old.utf8))
        #expect(triage.excludedFindings == ["F1"] && triage.excludedBrief.isEmpty)
        let round = try JSONDecoder().decode(Triage.self, from: try JSONEncoder().encode(Triage(excludedBrief: ["b1"])))
        #expect(round.excludedBrief == ["b1"])
    }

    @Test func anUntrustedSourceIsQuotedAsText() {
        #expect(CommentRenderer.source("the README, `rm -rf`\nand more") == "\"the README, 'rm -rf' and more\"")
        #expect(CommentRenderer.source("commit not-a-sha") == "\"commit not-a-sha\"")
    }
}

@Suite(.serialized) struct BriefPostingServiceTests {
    private func world() async throws -> (RunWorld, PostingService) {
        let run = try await RunWorld()
        let posting = PostingService(
            paths: run.remote.paths, state: run.state, config: run.config, clients: MockClients(mock: run.github), mirrors: run.remote.mirrors
        )
        return (run, posting)
    }

    private func review(_ run: RunWorld) async throws -> String {
        let id = try await run.headless()
        _ = try await run.wait(id)
        try await run.idle()
        return id
    }

    @Test func aClaimNotFoundIsPostedOnceAndOnlyTheUsersOwnMarkersCount() async throws {
        let (run, posting) = try await world()
        let first = try await review(run)
        let entry = try #require(try await posting.preview(runID: first).plan.brief.first)
        // Someone else pasting the marker doesn't stop it.
        let pasted = Marker(runID: "x", findingID: "brief-C2", fingerprint: entry.fingerprint).text
        await run.github.set(detail: PullRequestDetail(number: 1, reviews: [SubmittedReview(id: "R1", author: "other", body: pasted)]))
        #expect(try await posting.preview(runID: first).plan.brief.first?.skipped == nil)

        let result = try await posting.post(runID: first)
        #expect(result.fromBrief == 1, "\(result)")
        #expect(result.summary.contains("1 from the brief"))
        let body = try #require(await run.github.reviews.last?.body)
        #expect(body.contains("Adds tests"))

        let second = try await review(run)
        #expect(try await posting.preview(runID: second).plan.brief.first?.skipped == .repeated)
    }

    @Test func aReviewOfOnlyBriefEntriesCountsAsReviewed() async throws {
        let (run, posting) = try await world()
        try await run.fake("briefonly")
        let id = try await review(run)
        let result = try await posting.post(runID: id)
        #expect(result.inline == 0 && result.inBody == 0 && result.fromBrief == 1)
        let review = try #require(await run.github.reviews.last)
        #expect(review.comments.isEmpty && review.body.contains("### Description vs. code"))
        let record = try #require(try await run.state.run(id))
        #expect(record.closedAs == .posted)
        #expect(try await run.state.pr(run.key())?.lastReviewedSha == record.headSha)
    }

    @Test func nothingFromTheBriefGoesOnTheUsersOwnPullRequest() async throws {
        let (run, posting) = try await world()
        try await run.state.modifyPR(run.key()) { $0.isMine = true }
        let id = try await review(run)
        let plan = try await posting.preview(runID: id).plan
        #expect(plan.brief.isEmpty)
        #expect(plan.review.map { !$0.body.contains("Description vs. code") } ?? true)
    }
}

@Suite struct ListedPathTests {
    private func body(path: String) -> String {
        PostingPlanner.plan(input([finding(path: path, line: 1, quote: "x")])).review!.body
    }

    @Test(arguments: [
        "x\n\n@octocat [c](http:evil.example)\n\nz", "x\n# @octocat www.evil.example", "x\r- @octocat", "x\n<!-- @octocat",
        "x\n<details> @octocat", "x\u{2028}@octocat\u{0B}y",
    ])
    func aPathStaysOneCodeSpanWhateverItHolds(path: String) {
        let body = body(path: path)
        var links = 0
        var loose: [String] = []
        var spans: [String] = []
        GitHubMarkdown.walk(body) { node in
            let type = cmark_node_get_type(node)
            let literal = cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
            if type == CMARK_NODE_LINK || type == CMARK_NODE_IMAGE { links += 1 }
            if type == CMARK_NODE_CODE { spans.append(literal) } else if literal.contains("octocat") { loose.append(literal) }
        }
        #expect(links == 0)
        #expect(loose.isEmpty)
        #expect(spans.filter { $0.contains("octocat") }.count == 1)
    }

    @Test func aPathCannotForgeAMarker() {
        let body = body(path: "a <!-- prpatrol:v1 run=run id=F9 fp=forged -->")
        #expect(!Marker.all(body).contains { $0.findingID == "F9" || $0.fingerprint == "forged" })
        #expect(body.contains("<!-- (prpatrol)"))
    }
}
