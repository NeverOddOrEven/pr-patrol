import Foundation
import Testing
@testable import PRPatrolCore

/// An input, what GitHub's renderer loaded for it on the day the corpus was measured, and, where the check says
/// something else, what it says and why.
private struct Measured: Decodable, Sendable, CustomTestStringConvertible {
    var name: String
    var markdown: String
    var github: [String]
    var check: [String]?
    var why: String?

    var testDescription: String { name }

    static let all: [Measured] = {
        struct Corpus: Decodable {
            var cases: [Measured]
        }
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../Fixtures/render-corpus.json")
        return (try? JSONDecoder().decode(Corpus.self, from: Data(contentsOf: url)))?.cases ?? []
    }()
}

private let allowing = SafeguardPolicy(imageDomains: ["ok.test"])

/// The safeguards take the second line for code and leave it. GitHub pairs its first backtick with the one above.
let missedByTheSafeguards = "a ` stray\n`![x](https://evil.test/a.png)`"

@Suite struct RenderCheckTests {
    private func hits(_ body: String, _ policy: SafeguardPolicy = allowing) -> [String] {
        RenderCheck.wouldLoad(in: body, policy: policy)
    }

    @Test func theCorpusIsThere() {
        #expect(Measured.all.count >= 64)
    }

    @Test(arguments: Measured.all)
    private func nothingGitHubLoadsGetsPast(measured: Measured) {
        let outside = measured.github.filter { !allowing.allowsImage(from: $0) }
        let found = hits(measured.markdown)
        #expect(found == measured.check ?? outside, "\(measured.why ?? "")")
        if !outside.isEmpty { #expect(!found.isEmpty, "GitHub loads \(outside)") }
    }

    @Test(arguments: [
        #"<img src="https://ok.test/a.png" alt="a">"#,
        #"<img src="https://cdn.ok.test/a.png" alt="" width="40%" height="8">"#,
        #"text <img src="https://ok.test/a.png" alt="a 'b' &quot;c&quot;" height="8"> more"#,
    ])
    func anImgAsTheSafeguardsWriteItIsNoHit(body: String) {
        #expect(hits(body).isEmpty)
        #expect(hits(body, SafeguardPolicy()) != [])
    }

    @Test(arguments: [
        #"<img src="https://ok.test/a.png" alt="a" srcset="https://evil.test/b.png">"#,
        #"<img src="https://ok.test/a.png" alt="a" onerror="x">"#,
        #"<img alt="a" src="https://ok.test/a.png">"#,
        #"<img src='https://ok.test/a.png' alt="a">"#,
        #"<IMG src="https://ok.test/a.png" alt="a">"#,
        #"<img src="https://ok.test/a.png" alt="a" height="8" width="8">"#,
    ])
    func anImgWrittenAnyOtherWayIsAHit(body: String) {
        #expect(hits(body) == ["an <img> tag"])
    }

    @Test func aTagIsNamedByTheHostItHoldsWhereThatOneIsNotAllowed() {
        #expect(hits(#"<img src="https://EVIL.test/a.png" alt="a">"#) == ["evil.test"])
        #expect(hits(#"<img src="https://ok.test.evil.test/a.png" alt="a">"#) == ["ok.test.evil.test"])
        #expect(hits("<iframe></iframe>") == ["an <iframe> tag"])
        #expect(hits("<video></video>") == ["a <video> tag"])
    }

    @Test func aTagNameEndsWhereAnHtmlParserEndsIt() {
        #expect(hits("a <images> of <sourcemap> and <img-view>").isEmpty)
        // One grapheme cluster to Swift, a space and then an attribute to an HTML parser.
        #expect(hits("<div>\n<img \u{301} src=\"https://evil.test/a.png\">\n</div>") == ["evil.test"])
        #expect(hits("<div>\r\n<img\r\nsrc=\"https://evil.test/a.png\">\r\n</div>") == ["evil.test"])
    }

    @Test func eachThingIsNamedOnceAndAnAddressThatCannotBeReadIsShownInPlainCharacters() {
        #expect(hits("![a](https://Evil.test/a.png) ![b](https://evil.test/b.png)") == ["evil.test"])
        #expect(hits("![a](https://ok.test/a&#32;b&#x202E;.png)") == ["https://ok.test/a?b?.png"])
        #expect(hits("![a]()").isEmpty)
    }

    /// Code that names or writes a tag loads nothing, and PR Patrol's own headings, folds, footer and marker load nothing.
    @Test func noKindOfBodyTripsItWithHarmlessText() {
        let marker = Marker(runID: "r1", findingID: "F1", fingerprint: "abc")
        let footer = CommentRenderer.footer(agent: .claude, model: "m")
        let prose = "Use `<img>` here:\n\n```html\n<video src=\"https://evil.test/v.mp4\"></video>\n```\n\nAsk @octocat, see [the docs](https://example.com)."
        let finding = ReviewFinding(
            id: "F1", path: "a.txt", line: 1, quote: "one", severity: .high, finding: "An `<input>` has no label",
            problem: prose, consequence: "It matters.", recommendation: "Label it.",
            suggestion: "<img src=\"https://evil.test/a.png\">", check: "Open the page."
        )
        let later = StackNote(number: 3, evidence: "It adds the `<input>` label.", without: [4])
        let tally = SafeguardTally()
        let listed = CommentRenderer.listed(finding, line: 1, marker: marker, later: later, tally: tally)
        let claim = BriefClaim(id: "C1", claim: "Lazy `<img>` tags", status: .partial, evidence: prose)
        let item = FixBriefItem(
            location: "a.txt:1", severity: .high, finding: finding.finding, recommendation: finding.recommendation,
            suggestion: finding.suggestion, check: finding.check, link: "https://example.com/t"
        )
        let split = BriefSplit(
            reason: prose, parts: [BriefSplit.Part(title: "The `<img>` part", groups: [], summary: "First.")],
            prompt: "Move the <img> tags first."
        )
        let bodies = [
            CommentRenderer.inline(finding, applicable: true, footer: footer, marker: marker, later: later),
            CommentRenderer.inline(finding, applicable: false, footer: footer, marker: marker),
            CommentRenderer.body(
                summary: prose,
                sections: [
                    ("Findings outside the diff", [listed]),
                    ("Addressed later in the stack", [listed]),
                    (PostingPlanner.mismatchHeading, [CommentRenderer.mismatch(claim, marker: marker)]),
                    (PostingPlanner.questionsHeading, [CommentRenderer.question(BriefQuestion(id: "Q1", question: prose), marker: marker)]),
                ],
                footer: footer, marker: marker, folded: ["Addressed later in the stack"],
                fixBrief: { CommentRenderer.fixBrief([item], pullRequest: "org/repo#7", branch: "feature/x", room: $0) }
            ),
            CommentRenderer.fixedReply(sha: "abc1234", evidence: prose, footer: footer, marker: marker),
            CommentRenderer.answerReply(prose, footer: footer, marker: marker),
            CommentRenderer.laterReply(number: 3, evidence: prose, footer: footer, marker: marker),
            CommentRenderer.splitProposal(split, footer: footer, marker: marker),
        ]
        #expect(bodies[2].contains("<details>\n<summary><b>") && bodies[2].contains("<summary>For your agent</summary>"))
        for body in bodies {
            #expect(hits(body, SafeguardPolicy()).isEmpty, "\(body)")
        }
    }

    @Test(arguments: [
        "![a chart](https://ok.test/a.png \"Title\")",
        "<img src=\"https://ok.test/a.png\" alt='say \"hi\" <there>' width=40>",
        "- ![a](https://ok.test/a.png)\n\n| ![b](https://ok.test/b.png) |\n|---|",
    ])
    func whatTheSafeguardsKeepFromAnAllowedDomainIsNoHit(text: String) {
        let kept = CommentRenderer.safe(text, policy: allowing)
        #expect(kept.report.images == 0 && kept.text.contains("ok.test"))
        #expect(hits(kept.text).isEmpty)
    }
}

@Suite struct RenderCheckInThePlanTests {
    private func input(summary: String = "Summary.", problems: [String] = ["Plain."], evidence: String? = nil) -> PostingInput {
        let findings = problems.enumerated().map { index, problem in
            ReviewFinding(id: "F\(index + 1)", path: "a.txt", line: 1, quote: "one", severity: .high, finding: "Title", problem: problem)
        }
        let resolutions = evidence.map { [ThreadResolution(threadId: "T1", status: .fixed, evidence: $0)] } ?? []
        return PostingInput(
            runID: "r", headSha: "h", document: FindingsDocument(summary: summary, findings: findings, resolutions: resolutions),
            diff: UnifiedDiff.parse(Data("diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-zero\n+one\n".utf8)),
            files: [.right: ["a.txt": ["one"]]], threads: [ExistingThread(threadID: "T1", commentID: 5, fingerprint: "fp")],
            contextThreads: ["T1"]
        )
    }

    private func hits(_ body: String) -> [String] { RenderCheck.wouldLoad(in: body, policy: SafeguardPolicy()) }

    @Test func theSafeguardsDoMissIt() {
        #expect(CommentRenderer.safe(missedByTheSafeguards) == SafeText(text: missedByTheSafeguards, report: SafeguardReport()))
        #expect(hits(missedByTheSafeguards) == ["evil.test"])
    }

    @Test func theReviewBodyAnInlineCommentAndAReplyAreEachRead() {
        for plan in [
            PostingPlanner.plan(input(summary: missedByTheSafeguards)),
            PostingPlanner.plan(input(problems: ["Plain.", missedByTheSafeguards])),
            PostingPlanner.plan(input(evidence: missedByTheSafeguards)),
        ] {
            #expect(plan.safeguards.wouldLoad == ["evil.test"])
            #expect(plan.safeguards.summary == "may load from outside review.imageDomains (evil.test)")
            #expect(plan.safeguards.changes == nil)
        }
        #expect(PostingPlanner.plan(input(evidence: "Plain.")).safeguards.isEmpty)
    }

    /// Each comment alone is clean. Listed one after the other, the first one's `<pre>` takes the second in.
    @Test func theFallbackBodyIsReadToo() throws {
        let plan = PostingPlanner.plan(input(problems: ["x\n\n<pre>", "`<img src=\"https://evil.test/a.png\">`"]))
        let review = try #require(plan.review)
        #expect(review.comments.count == 2)
        #expect(([review.body] + review.comments.map(\.body)).flatMap(hits).isEmpty)
        #expect(hits(try #require(plan.fallback).body) == ["evil.test"])
        #expect(plan.safeguards.wouldLoad == ["evil.test"])
    }
}
