import Foundation
import Testing
@testable import PRPatrolCore

private let zws = "\u{200B}"

@Suite struct SafeguardsTests {
    private func safe(_ text: String) -> SafeText { CommentRenderer.safe(text) }

    @Test func aMentionOfAPersonOrTeamReadsTheSameButNotifiesNobody() {
        let result = safe("Ask @octocat or @acme/reviewers, and (@dev) too.")
        #expect(result.text == "Ask @\(zws)octocat or @\(zws)acme/reviewers, and (@\(zws)dev) too.")
        #expect(result.report == SafeguardReport(mentions: 3))
        #expect(result.text.replacingOccurrences(of: zws, with: "") == "Ask @octocat or @acme/reviewers, and (@dev) too.")
    }

    @Test func anAddressIsLeftAlone() {
        let result = safe("Mail dev@example.com or <dev@example.com> about it.")
        #expect(result.text == "Mail dev@example.com or <dev@example.com> about it.")
        #expect(result.report.isEmpty)
    }

    @Test func codeIsLeftAsWritten() {
        let text = "Use `@Published var x` here:\n\n```swift\n@MainActor func f() {}\n```\n\n~~~\n@octocat\n~~~\nand @someone."
        let result = safe(text)
        #expect(result.text == text.replacingOccurrences(of: "@someone", with: "@\(zws)someone"))
        #expect(result.report.mentions == 1)
    }

    @Test func aFenceThatIsNeverClosedHoldsNothing() {
        let result = safe("```\n@octocat\nstill going")
        #expect(result.text == "```\n@\(zws)octocat\nstill going")
    }

    @Test func aLongerFenceIsNotClosedByAShorterOne() {
        let text = "````\n```\n@octocat\n```\n````\n@other"
        #expect(safe(text).text == "````\n```\n@octocat\n```\n````\n@\(zws)other")
    }

    @Test func aLinkThatIsNotHttpsBecomesItsText() {
        let result = safe("See [the docs](http://example.com/a), [a script](javascript:alert(1)), [a file](notes.md) and [ok](https://example.com/ok).")
        #expect(result.text == "See the docs, a script, a file and [ok](https://example.com/ok).")
        #expect(result.report == SafeguardReport(links: 3))
    }

    @Test func anHttpsLinkWithParenthesesInItsAddressSurvives() {
        let text = "[wiki](https://en.wikipedia.org/wiki/Foo_(bar) \"title\") and @someone"
        #expect(safe(text).text == "[wiki](https://en.wikipedia.org/wiki/Foo_(bar) \"title\") and @\(zws)someone")
    }

    @Test func anAddressWithAMentionLookalikeInsideAKeptLinkIsNotTouched() {
        let text = "[profile](https://example.com/@octocat)"
        #expect(safe(text).text == text)
        #expect(safe(text).report.isEmpty)
    }

    @Test func aMentionInALinkLabelIsNeutralised() {
        #expect(safe("[@octocat](https://github.com/octocat)").text == "[@\(zws)octocat](https://github.com/octocat)")
    }

    @Test func anImageBecomesItsAltText() {
        let result = safe("![the chart](https://example.com/c.png) and ![](https://example.com/x.png) and ![ref chart][r]\n\n[r]: https://example.com/r.png")
        #expect(result.text == "the chart and  and ref chart\n\n[r]: https://example.com/r.png")
        #expect(result.report == SafeguardReport(images: 3))
    }

    @Test func anImageInsideALinkBecomesItsAltTextToo() {
        let kept = safe("[![build](https://example.com/b.svg)](https://example.com/ci)")
        #expect(kept.text == "[build](https://example.com/ci)")
        #expect(kept.report == SafeguardReport(images: 1))
        let dropped = safe("[![build](https://example.com/b.svg)](http://example.com/ci)")
        #expect(dropped.text == "build")
        #expect(dropped.report == SafeguardReport(links: 1, images: 1))
    }

    @Test func anImageSpreadOverLinesBecomesItsAltText() {
        let markdown = safe("See ![the\nbuild](https://example.com/b.png) here")
        #expect(markdown.text == "See the\nbuild here")
        #expect(markdown.report == SafeguardReport(images: 1))
        let html = safe("See <img\nsrc=\"https://example.com/b.png\" alt=\"pixel\"> here")
        #expect(html.text == "See pixel here")
        #expect(html.report == SafeguardReport(images: 1))
    }

    @Test func aReferenceDefinitionInsideAParagraphDoesNotSplitAnImageWrittenAroundIt() {
        let kept = safe("![alt\n[x]: https://example.com\nmore](https://example.com/p.png)")
        #expect(kept.text == "alt\n[x]: https://example.com\nmore")
        #expect(kept.report == SafeguardReport(images: 1))
        let dropped = safe("![alt\n[x]: http://example.com\nmore](https://example.com/p.png)")
        #expect(dropped.text == "alt\nmore")
        #expect(dropped.report == SafeguardReport(links: 1, images: 1))
    }

    @Test func aBlankLineEndsWhatAnImageCanBeSpreadOver() {
        let text = "![a\n\nb](https://example.com/p.png)"
        #expect(safe(text) == SafeText(text: text, report: SafeguardReport()))
    }

    @Test func theAltTextOfAnImageIsMadeSafeToo() {
        let markdown = safe("![![a](https://example.com/p.png)](https://example.com/q.png)")
        #expect(markdown.text == "a")
        #expect(markdown.report == SafeguardReport(images: 2))
        let html = safe("<img alt=\"![a](https://example.com/p.png)\" src=\"https://example.com/q.png\">")
        #expect(html.text == "a")
        #expect(html.report == SafeguardReport(images: 2))
    }

    @Test func anHttpsLinkSpreadOverLinesStillWorksAndHidesNothing() {
        let titled = "[docs](https://example.com\n\"The docs\")"
        #expect(safe(titled) == SafeText(text: titled, report: SafeguardReport()))
        // GitHub ends the link's line at the heading, and reads the heading as one.
        let hiding = safe("[x](https://example.com\n# @octocat ![i](https://example.com/p.png)\n)")
        #expect(hiding.text == "[x](https://example.com\n# @\(zws)octocat i\n)")
        #expect(hiding.report == SafeguardReport(mentions: 1, images: 1))
        let tag = safe("<a href=\"https://example.com\"\n# @octocat\n>x</a>")
        #expect(tag.text == "<a href=\"https://example.com\"\n# @\(zws)octocat\n>x</a>")
        let plain = safe("[x](http://example.com\n\"t\")")
        #expect(plain.text == "x")
        #expect(plain.report == SafeguardReport(links: 1))
    }

    @Test func aOneLineFieldIsMadeSafeAsTheOneLineItBecomes() {
        let finding = ReviewFinding(
            id: "F1", path: "a.swift", line: 1, quote: "q", severity: .high,
            finding: "Bad ![x\n\ny](https://example.com/p.png) thing", recommendation: "r"
        )
        let tally = SafeguardTally()
        let body = CommentRenderer.inline(finding, applicable: false, footer: nil, marker: Marker(runID: "r", findingID: "F1", fingerprint: "fp"), tally: tally)
        #expect(body.contains("Bad x y thing"))
        #expect(!body.contains("example.com/p.png"))
        #expect(tally.report.images == 1)
    }

    @Test func anHtmlImageAndLinkAreHandledToo() {
        let result = safe("<img src=\"https://example.com/p.png\" alt=\"pixel\"> <a href=\"http://example.com\">x</a> <a href=\"https://example.com\">y</a>")
        #expect(result.text == "pixel x</a> <a href=\"https://example.com\">y</a>")
        #expect(result.report == SafeguardReport(links: 1, images: 1))
    }

    @Test func aReferenceDefinitionThatIsNotHttpsIsDropped() {
        let result = safe("See [one][a] and [two][b].\n\n[a]: http://example.com\n[b]: https://example.com")
        #expect(result.text == "See [one][a] and [two][b].\n\n[b]: https://example.com")
        #expect(result.report == SafeguardReport(links: 1))
    }

    @Test func aLineThatOnlyStartsLikeAReferenceDefinitionIsProse() {
        let result = safe("[a]: https://example.com @octocat look\n[Note]: the lock is held\n[b]: https://example.com \"a title\"")
        #expect(result.text == "[a]: https://example.com @\(zws)octocat look\n[Note]: the lock is held\n[b]: https://example.com \"a title\"")
        #expect(result.report == SafeguardReport(mentions: 1))
    }

    @Test func anAutolinkAndABareAddressThatAreNotHttpsAreQuotedAsCode() {
        let result = safe("Open <ftp://example.com/x>, http://example.com/y, www.example.com. Fine: https://example.com/z.")
        #expect(result.text == "Open `ftp://example.com/x`, `http://example.com/y`, `www.example.com`. Fine: https://example.com/z.")
        #expect(result.report == SafeguardReport(links: 3))
    }

    @Test func aBareHttpsAddressIsLeftWhole() {
        let text = "Read https://medium.com/@someone/post_(1) now."
        #expect(safe(text).text == text)
    }

    @Test func textThatWouldPassForTheMarkerIsStillEscapedAndTrimmed() {
        #expect(safe("  <!-- prpatrol run=x --> hi @a\n").text == "&lt;!-- prpatrol run=x --> hi @\(zws)a")
    }

    @Test func runningItTwiceChangesNothingMore() {
        let once = safe("Ask @octocat, [x](http://e.com) and ![i](https://e.com/i.png) at www.e.com.")
        let twice = safe(once.text)
        #expect(twice.text == once.text)
        #expect(twice.report.isEmpty)
    }

    @Test func anAgentBlockHasItsMentionsNeutralisedAndItsCodeLeftAlone() {
        let result = CommentRenderer.safe("Ask @octocat to run `git push http://x` <!-- prpatrol z -->", as: .agentBlock)
        #expect(result.text == "Ask @\(zws)octocat to run `git push http://x` <!-- (prpatrol) z -->")
        #expect(result.report == SafeguardReport(mentions: 1))
    }

    @Test func theSummaryNamesWhatChanged() {
        #expect(SafeguardReport().summary == nil)
        #expect(SafeguardReport(mentions: 2, links: 1).summary == "2 mentions neutralised, 1 non-https link removed")
        #expect(SafeguardReport(mentions: 1, images: 2).summary == "1 mention neutralised, 2 images replaced by alt text")
        #expect((SafeguardReport(mentions: 1) + SafeguardReport(mentions: 1, links: 1)) == SafeguardReport(mentions: 2, links: 1))
    }
}

@Suite struct SafeguardsInThePlanTests {
    private func finding(_ id: String, text: String, confidence: Double? = nil) -> ReviewFinding {
        ReviewFinding(
            id: id, path: "a.txt", line: 1, quote: "one", severity: .high, finding: "Title for @\(id)", problem: text,
            consequence: "It matters, @boss.", recommendation: "See [x](http://e.com/\(id)).", confidence: confidence
        )
    }

    private func input(_ findings: [ReviewFinding], summary: String = "Summary for @lead.", floor: Double? = nil) -> PostingInput {
        var input = PostingInput(
            runID: "r", headSha: "h", document: FindingsDocument(summary: summary, findings: findings),
            diff: UnifiedDiff.parse(Data("diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-zero\n+one\n".utf8)),
            files: [.right: ["a.txt": ["one"]]]
        )
        input.confidenceFloor = floor
        return input
    }

    @Test func theCountsMatchWhatIsActuallyChangedInTheBodiesSent() {
        let plan = PostingPlanner.plan(input([finding("f1", text: "Ping @dev and @ops."), finding("f2", text: "Plain.")]))
        let review = try! #require(plan.review)
        let everything = ([review.body] + review.comments.map(\.body)).joined(separator: "\n")
        let neutralised = everything.components(separatedBy: "@\(zws)").count - 1
        #expect(neutralised == plan.safeguards.mentions)
        #expect(plan.safeguards.mentions == 7, "f1: title, @dev, @ops, @boss; f2: title, @boss; the summary's @lead")
        #expect(plan.safeguards.links == 2)
        #expect(plan.safeguards.summary != nil)
    }

    @Test func nothingChangedMeansNothingToSay() {
        let plan = PostingPlanner.plan(input([ReviewFinding(
            id: "x", path: "a.txt", line: 1, quote: "one", severity: .high, finding: "Plain", problem: "Plain.",
            consequence: "Plain.", recommendation: "Plain."
        )], summary: "Plain."))
        #expect(plan.safeguards.isEmpty)
    }

    @Test func aFindingBelowTheFloorIsLeftOutAndNotCountedAsTheUsersChoice() {
        let plan = PostingPlanner.plan(input([finding("low", text: "x", confidence: 0.2), finding("high", text: "y", confidence: 0.9), finding("none", text: "z")], floor: 0.5))
        let placements = Dictionary(uniqueKeysWithValues: plan.findings.map { ($0.finding.id, $0.placement) })
        #expect(placements["low"] == .skipped(.belowFloor))
        #expect(placements["high"] == .inline)
        #expect(placements["none"] == .inline, "a finding that states no confidence isn't doubted")
        #expect(plan.belowFloorCount == 1)
        #expect(plan.findings.allSatisfy { $0.placement != .skipped(.triagedOut) })
    }

    @Test func withTheFloorWaivedEverythingGoes() {
        let plan = PostingPlanner.plan(input([finding("low", text: "x", confidence: 0.2)], floor: nil))
        #expect(plan.belowFloorCount == 0 && plan.inlineCount == 1)
    }

    @Test func aTriagedOutFindingStaysTriagedOutAndNotBelowTheFloor() {
        var raw = input([finding("low", text: "x", confidence: 0.2)], floor: 0.5)
        raw.triage = Triage(excludedFindings: ["low"])
        #expect(PostingPlanner.plan(raw).findings.first?.placement == .skipped(.triagedOut))
    }

    @Test func aSplitProposalIsMadeSafeToo() {
        let split = BriefSplit(
            reason: "Too big for @owner.", parts: [BriefSplit.Part(title: "Part @a", groups: [], summary: "See [x](http://e.com)")],
            prompt: "Ask @owner to split it. <!-- prpatrol x -->"
        )
        let tally = SafeguardTally()
        let text = CommentRenderer.splitProposal(split, footer: nil, marker: Marker(runID: "r", findingID: "split", fingerprint: "f"), tally: tally)
        #expect(!text.contains("@owner") && !text.contains("(http://"))
        #expect(text.contains("Ask @\(zws)owner to split it. <!-- (prpatrol) x -->"), "inside the fence too")
        #expect(tally.report == SafeguardReport(mentions: 3, links: 1))
    }
}
